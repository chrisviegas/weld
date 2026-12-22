-- Regression checks for git signs, staging, neogit and diffview.
-- nvim --headless -u nvim-config/init.lua --cmd 'set columns=120 lines=40' "+luafile tests/git.lua" +qa!
local api = vim.api
local git = require("weld.git")
local failures = 0

local function check(name, fn)
  local ok, err = xpcall(fn, debug.traceback)
  if not ok then
    failures = failures + 1
    print("FAIL " .. name .. ": " .. tostring(err))
  end
end

local function eq(expected, actual, what)
  if not vim.deep_equal(expected, actual) then
    error(("%s\n  expected %s\n  actual   %s"):format(what or "", vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local dir
local function sh(...)
  local r = vim.system({ "git", ... }, { cwd = dir }):wait()
  assert(r.code == 0, table.concat({ ... }, " ") .. ": " .. r.stderr)
  return r.stdout
end
local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(dir .. "/" .. path), "p")
  local f = assert(io.open(dir .. "/" .. path, "wb"))
  f:write(text)
  f:close()
end
local function repo()
  dir = vim.uv.fs_realpath(vim.fn.tempname():match("^(.*)/")) .. "/repo" .. vim.uv.hrtime()
  vim.fn.mkdir(dir, "p")
  sh("init", "-q", "-b", "main")
  sh("config", "user.name", "T")
  sh("config", "user.email", "t@example.com")
  sh("config", "commit.gpgsign", "false")
end
local function wait(fn, what)
  assert(vim.wait(5000, fn, 10), "timeout: " .. (what or ""))
end
local function settled()
  local s = git.attached()
  return s and s.hunks and not s.running and s.tick == api.nvim_buf_get_changedtick(0)
end

--- Open f.txt with these HEAD, index and worktree contents.
local function open(head, index, work, name)
  vim.cmd("silent! %bwipeout!")
  repo()
  name = name or "f.txt"
  write(name, head)
  sh("add", "-A")
  sh("commit", "-qm", "base")
  write(name, index)
  sh("add", "-A")
  write(name, work)
  vim.cmd.edit(dir .. "/" .. name)
  wait(settled, "attach")
end
local function index(name)
  return sh("show", ":" .. (name or "f.txt"))
end
local function act(cmd)
  local before = index()
  vim.cmd("silent " .. cmd)
  wait(function() return index() ~= before end, cmd)
  wait(settled, "settle after " .. cmd)
end
local function lines(n, edits, no_eol)
  local ret = {}
  for i = 1, n do
    local e = (edits or {})[i]
    if e ~= false then
      ret[#ret + 1] = e or ("l" .. i)
    end
  end
  return table.concat(ret, "\n") .. (no_eol and "" or "\n")
end

-- Staging a hunk under the cursor: {name, base, work, lnum, expected index} --------------------
for _, c in ipairs({
  { "first line", lines(5), lines(5, { "A" }), 1, lines(5, { "A" }) },
  { "last line", lines(5), lines(5, { [5] = "E" }), 5, lines(5, { [5] = "E" }) },
  { "one of two hunks", lines(9), lines(9, { [2] = "B", [8] = "H" }), 8, lines(9, { [8] = "H" }) },
  { "hunk after an insertion", lines(9), lines(9, { [2] = "l2\nx\ny", [8] = "H" }), 10, lines(9, { [8] = "H" }) },
  { "adjacent hunks", lines(6), lines(6, { [2] = "B", [4] = "D" }), 4, lines(6, { [4] = "D" }) },
  { "top insertion", lines(3), "x\n" .. lines(3), 1, "x\n" .. lines(3) },
  { "bottom insertion", lines(3), lines(3) .. "x\n", 4, lines(3) .. "x\n" },
  { "top deletion", lines(4), lines(4, { false }), 1, lines(4, { false }) },
  { "middle deletion", lines(5), lines(5, { [3] = false }), 2, lines(5, { [3] = false }) },
  { "last line deletion", lines(5), lines(5, { [5] = false }), 4, lines(5, { [5] = false }) },
  { "remove final newline", lines(3), lines(3, nil, true), 3, lines(3, nil, true) },
  { "add final newline", lines(3, nil, true), lines(3), 3, lines(3) },
  { "edit without final newline", lines(3, nil, true), lines(3, { [3] = "C" }, true), 3, lines(3, { [3] = "C" }, true) },
  { "edit away from missing newline", lines(3, nil, true), lines(3, { "A" }, true), 1, lines(3, { "A" }, true) },
  { "delete everything", lines(3), "", 1, "" },
  { "crlf content", "a\r\nb\r\nc\r\n", "a\r\nB\r\nc\r\n", 2, "a\r\nB\r\nc\r\n" },
}) do
  check("stage " .. c[1], function()
    open(c[2], c[2], c[3])
    api.nvim_win_set_cursor(0, { c[4], 0 })
    act("Gitsigns stage_hunk")
    eq(c[5], index(), "index after staging")
    -- Undo restores the index byte for byte.
    act("Gitsigns undo_stage_hunk")
    eq(c[2], index(), "index after undo")
    -- Staging the same hunk again and then toggling it on the staged sign unstages it.
    act("Gitsigns stage_hunk")
    act("Gitsigns stage_hunk")
    eq(c[2], index(), "index after unstaging")
  end)
end

-- Staging a range: {name, base, work, first, last, expected} ---------------------------------
for _, c in ipairs({
  { "part of an addition", lines(3), lines(3, { [2] = "l2\na\nb\nc" }), 4, 4, lines(3, { [2] = "l2\nb" }) },
  { "two hunks", lines(9), lines(9, { [2] = "B", [5] = "E", [8] = "H" }), 1, 6, lines(9, { [2] = "B", [5] = "E" }) },
  { "part of a change", lines(5), lines(5, { [2] = "B", [3] = "C", [4] = "D" }), 3, 3, lines(5, { [3] = "C" }) },
}) do
  check("stage range: " .. c[1], function()
    open(c[2], c[2], c[3])
    act(("%d,%dGitsigns stage_hunk"):format(c[4], c[5]))
    eq(c[6], index())
  end)
end

check("undo only touches the last staged hunk", function()
  open(lines(9), lines(9, { [5] = "E" }), lines(9, { [2] = "B", [5] = "E", [8] = "H" }))
  eq(3, #git.attached().hunks + #git.attached().staged)
  api.nvim_win_set_cursor(0, { 8, 0 })
  act("Gitsigns stage_hunk")
  api.nvim_win_set_cursor(0, { 2, 0 })
  act("Gitsigns stage_hunk")
  act("Gitsigns undo_stage_hunk")
  eq(lines(9, { [5] = "E", [8] = "H" }), index())
  act("Gitsigns undo_stage_hunk")
  eq(lines(9, { [5] = "E" }), index())
  eq(lines(9, { [2] = "B", [5] = "E", [8] = "H" }), table.concat(api.nvim_buf_get_lines(0, 0, -1, true), "\n") .. "\n")
end)

check("unstage next to an unstaged edit", function()
  open(lines(6), lines(6, { [3] = "C" }), lines(6, { "x\nl1", [3] = "C", [4] = "D" }))
  api.nvim_win_set_cursor(0, { 4, 0 })
  act("Gitsigns stage_hunk")
  eq(lines(6), index())
end)

check("unstage part of a staged hunk", function()
  open(lines(6), lines(6, { [2] = "B", [3] = "C" }), lines(6, { "x\nl1", [2] = "B", [3] = "C" }))
  act("4,4Gitsigns stage_hunk")
  eq(lines(6, { [2] = "B" }), index())
end)

check("stage buffer uses unsaved text", function()
  open(lines(5), lines(5), lines(5))
  api.nvim_buf_set_lines(0, 1, 2, true, { "B" })
  api.nvim_buf_set_lines(0, 4, 5, true, { "E" })
  act("Gitsigns stage_buffer")
  eq(lines(5, { [2] = "B", [5] = "E" }), index())
  assert(vim.bo.modified, "buffer is still unsaved")
  eq(lines(5), table.concat(vim.fn.readfile(dir .. "/f.txt"), "\n") .. "\n", "file untouched")
end)

check("reset", function()
  open(lines(9), lines(9), lines(9, { [2] = "B", [5] = false, [9] = "I" }, true))
  api.nvim_win_set_cursor(0, { 2, 0 })
  vim.cmd("Gitsigns reset_hunk")
  wait(function() return vim.fn.getline(2) == "l2" end, "reset hunk")
  wait(settled)
  git.reset_buffer()
  wait(function() return api.nvim_buf_line_count(0) == 9 end, "reset buffer")
  vim.cmd("silent write")
  eq(lines(9), sh("cat-file", "blob", vim.trim(sh("hash-object", "-w", "f.txt"))))
end)

check("intent to add and unborn branch", function()
  vim.cmd("silent! %bwipeout!")
  repo()
  write("f.txt", lines(3))
  vim.cmd.edit(dir .. "/f.txt")
  vim.wait(300)
  assert(not git.attached(), "untracked files are not attached")
  sh("add", "-N", "f.txt")
  vim.cmd("silent edit")
  wait(settled)
  act("2,2Gitsigns stage_hunk")
  eq("l2\n", index())
end)

check("autocrlf", function()
  vim.cmd("silent! %bwipeout!")
  repo()
  sh("config", "core.autocrlf", "input")
  sh("config", "core.safecrlf", "false")
  write("f.txt", "a\nb\nc\n")
  sh("add", "-A")
  sh("commit", "-qm", "base")
  write("f.txt", "a\r\nB\r\nc\r\n")
  vim.cmd.edit(dir .. "/f.txt")
  wait(settled)
  eq(1, #git.attached().hunks, "only the edited line differs")
  api.nvim_win_set_cursor(0, { 2, 0 })
  act("Gitsigns stage_hunk")
  eq("a\nB\nc\n", index())
end)

check("latin1 file", function()
  open("caf\233\nx\n", "caf\233\nx\n", "caf\233\nth\233\n")
  eq("latin1", vim.bo.fileencoding)
  eq(1, #git.attached().hunks)
  api.nvim_win_set_cursor(0, { 2, 0 })
  act("Gitsigns stage_hunk")
  eq("caf\233\nth\233\n", index())
end)

check("filtered file", function()
  open("x\n", "x\n", "x\n")
  sh("config", "filter.up.clean", "tr a-z A-Z")
  sh("config", "filter.up.smudge", "tr A-Z a-z")
  write(".gitattributes", "g.txt filter=up\n")
  write("g.txt", "one\ntwo\n")
  sh("add", "-A")
  sh("commit", "-qm", "filter")
  write("g.txt", "one\n2 two\n")
  vim.cmd.edit(dir .. "/g.txt")
  wait(settled)
  eq(1, #git.attached().hunks)
  api.nvim_win_set_cursor(0, { 2, 0 })
  git.stage_hunk()
  wait(function() return index("g.txt") == "ONE\n2 TWO\n" end, "clean filter applied")
end)

check("worktree, status dict, external index changes and renames", function()
  open(lines(5), lines(5), lines(5))
  sh("worktree", "add", "-q", "-b", "feat/x", dir .. "-wt")
  dir = dir .. "-wt"
  write("f.txt", lines(5, { [2] = "B", [4] = false }))
  vim.cmd.edit(dir .. "/f.txt")
  wait(settled)
  local events = 0
  local id = api.nvim_create_autocmd("User", { pattern = "GitSignsUpdate", callback = function() events = events + 1 end })
  local status = vim.b.gitsigns_status_dict
  eq({ 0, 1, 1, "feat/x", dir }, { status.added, status.changed, status.removed, status.head, status.root })
  eq("feat/x", vim.b.gitsigns_head)
  sh("add", "f.txt")
  wait(function() return #git.attached().hunks == 0 and #git.attached().staged == 2 end, "external stage")
  assert(events > 0, "GitSignsUpdate")
  sh("commit", "-qm", "wt")
  wait(function() return #git.attached().staged == 0 end, "external commit")
  sh("mv", "f.txt", "g.txt")
  wait(function() return api.nvim_buf_get_name(0) == dir .. "/g.txt" end, "follow rename")
  api.nvim_del_autocmd(id)
end)

check("signs", function()
  open(lines(8), lines(8, { [2] = "B" }), lines(8, { [2] = "B", [4] = "D", [6] = false, [8] = "l8\nnew" }))
  local ns = api.nvim_get_namespaces()
  local got = {}
  for _, name in ipairs({ "gitsigns_signs_", "gitsigns_signs_staged" }) do
    for _, m in ipairs(api.nvim_buf_get_extmarks(0, ns[name], 0, -1, { details = true })) do
      got[m[2] + 1] = m[4].sign_hl_group
    end
  end
  eq({ [2] = "GitSignsStagedChange", [4] = "GitSignsChange", [5] = "GitSignsDelete", [8] = "GitSignsAdd" }, got)
  git.toggle_signs(false)
  eq({}, api.nvim_buf_get_extmarks(0, ns.gitsigns_signs_, 0, -1, {}))
  git.toggle_signs(true)
end)

check("navigation", function()
  open(lines(20), lines(20), lines(20, { [3] = "C", [10] = "J", [18] = "R" }))
  local function goes(direction, lnum, count)
    vim.cmd(("normal %s%s"):format(count or "", direction))
    wait(function() return api.nvim_win_get_cursor(0)[1] == lnum end, direction .. " to " .. lnum)
  end
  goes("]h", 3)
  goes("]h", 18, 2)
  goes("]h", 3)
  goes("[h", 18)
  goes("[H", 3)
  goes("]H", 18)
  vim.cmd("normal vih\27")
  eq({ 18, 18 }, { vim.fn.line("'<"), vim.fn.line("'>") })
end)

check("diffthis writes the index", function()
  open(lines(3), lines(3), lines(3, { [2] = "B" }))
  git.diffthis()
  wait(function() return #api.nvim_tabpage_list_wins(0) == 2 end)
  vim.cmd.wincmd("h")
  eq(lines(3), table.concat(api.nvim_buf_get_lines(0, 0, -1, true), "\n") .. "\n")
  api.nvim_buf_set_lines(0, 0, 1, true, { "INDEX" })
  vim.cmd("silent write")
  wait(function() return index() == lines(3, { "INDEX" }) end, "index write")
  vim.cmd("silent only")
end)

check("blame", function()
  open(lines(3), lines(3), lines(3, { [2] = "B" }))
  git.blame()
  wait(function() return vim.bo.filetype == "gitsigns-blame" end)
  local text = api.nvim_buf_get_lines(0, 0, -1, true)
  eq(3, #text)
  assert(text[1]:match("^╺ %x+ T +%d+%-%d+%-%d+$"), text[1])
  assert(text[2]:find("Not Committed Yet"), text[2])
  vim.cmd.quit()
end)

if failures > 0 then
  print("WELD_GIT_FAILED " .. failures)
  vim.cmd.cquit()
end
print("WELD_GIT_PASSED")
