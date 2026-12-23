-- Regression checks for git signs, staging, neogit and diffview.
-- nvim --headless -u nvim-config/init.lua --cmd 'set columns=120 lines=40' "+luafile tests/git.lua" +qa!
local clip = { { "" }, "v" }
local function copy(lines, regtype)
  clip = { lines, regtype }
end
local function paste()
  return clip
end
-- Yanks stay in memory: never in the clipboard of whoever runs this.
vim.g.clipboard = { name = "test", copy = { ["+"] = copy, ["*"] = copy }, paste = { ["+"] = paste, ["*"] = paste } }
vim.g.loaded_clipboard_provider = nil
vim.cmd("runtime autoload/provider/clipboard.vim")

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

check("rows of a panel", function()
  local look = require("weld.git.look")
  local function text(row, room)
    local chunks, from, to = look.layout(row, room)
    local line = table.concat(vim.tbl_map(function(c) return c[1] end, chunks))
    eq(room, api.nvim_strwidth(line), line)
    return line, line:sub((from or 0) + 1, to)
  end
  local row = { { "* " }, { "new_name.lua", cut = "tail" }, { "  " }, { "lua/some/old", cut = "head" }, right = { { "+1 M" } } }
  eq({ "* new_name.lua  lua/some/old    +1 M", "new_name.lua" }, { text(row, 36) })
  eq({ "* new_name.lua  …e/old  +1 M", "new_name.lua" }, { text(row, 28) }) -- the last one gives way first
  eq({ "* new_na…  …e/old  +1 M", "new_na…" }, { text(row, 23) })
  text(row, 9)
  eq("", look.fit("long", 0))
end)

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
  assert(text[1]:match("^ %x+ T +%d+%-%d+%-%d+$"), text[1])
  assert(text[2]:find("Not Committed Yet"), text[2])
  vim.cmd.quit()
end)

check("toggles", function()
  open(lines(6), lines(6), lines(6, { [2] = "l2x", [4] = false }))
  local function marks(name)
    return vim.tbl_map(function(m) return m[4] end, api.nvim_buf_get_extmarks(0, api.nvim_create_namespace(name), 0, -1, { details = true }))
  end
  vim.cmd("Gitsigns toggle_numhl true")
  vim.cmd("Gitsigns toggle_linehl")
  wait(function() return #marks("gitsigns_signs_") == 2 end)
  eq({ "GitSignsChangeNr", "GitSignsChangeLn" }, { marks("gitsigns_signs_")[1].number_hl_group, marks("gitsigns_signs_")[1].line_hl_group })
  vim.cmd("Gitsigns toggle_numhl")
  vim.cmd("Gitsigns toggle_linehl false")
  eq(nil, marks("gitsigns_signs_")[1].number_hl_group)
  eq({ false, false }, { git.config.numhl, git.config.linehl })

  vim.cmd("Gitsigns toggle_current_line_blame")
  wait(function() return vim.b.gitsigns_blame_line ~= nil end, "line blame")
  assert(vim.b.gitsigns_blame_line:match("^ You, .* %- base $"), vim.b.gitsigns_blame_line)
  eq(1, #marks("gitsigns_blame"))
  vim.cmd("Gitsigns toggle_current_line_blame")
  eq(0, #marks("gitsigns_blame"))

  local removed, added = require("weld.git.hunks").word_diff({ "one two" }, { "one six" })
  eq({ { 1, "change", 4, 7 } }, removed)
  eq({ { 1, "change", 4, 7 } }, added)
end)

check("hunks in the quickfix and location lists", function()
  open(lines(6), lines(6), lines(6, { [2] = "B", [4] = false }))
  local function texts(list) return vim.tbl_map(function(i) return i.lnum .. " " .. i.text end, list) end
  local expected = { "2 Changed (-2 +2): B", "3 Removed (-4 +3,0): l4" }
  local cwd = vim.uv.cwd()
  vim.cmd.cd(dir)
  git.setqflist("all", { open = false })
  wait(function() return #vim.fn.getqflist() == 2 end, "quickfix")
  eq(expected, texts(vim.fn.getqflist()))
  vim.cmd.cd(cwd)
  git.setqflist(0, { open = false, use_location_list = true })
  wait(function() return #vim.fn.getloclist(0) == 2 end, "location list")
  eq(expected, texts(vim.fn.getloclist(0)))
end)

check("show and diff", function()
  open(lines(3), lines(3, { "A" }), lines(3, { "A", "B" }))
  vim.cmd("Gitsigns show :%")
  wait(function() return api.nvim_buf_get_name(0):find("^gitsigns://") end, "show")
  eq(lines(3, { "A" }), table.concat(api.nvim_buf_get_lines(0, 0, -1, true), "\n") .. "\n")
  vim.cmd.edit(dir .. "/f.txt")
  wait(settled)
  vim.cmd("Gitsigns diff")
  wait(function() return #api.nvim_list_tabpages() == 2 and #api.nvim_tabpage_list_wins(0) == 3 end, "diff panel")
  vim.cmd("silent tabclose")
  vim.cmd("Gitsigns diff --patch")
  wait(function() return vim.bo.filetype == "gitsigns-patch" end, "patch")
  vim.cmd("silent! tabonly!")
end)

check("conflicts and submodules", function()
  open(lines(5), lines(5), lines(5))
  sh("checkout", "-qb", "other")
  write("f.txt", lines(5, { [3] = "THEIRS" }))
  sh("commit", "-qam", "theirs")
  sh("checkout", "-q", "main")
  write("f.txt", lines(5, { [3] = "OURS" }))
  sh("commit", "-qam", "ours")
  vim.system({ "git", "merge", "other" }, { cwd = dir }):wait()
  vim.cmd("silent edit!")
  wait(function() return git.attached() and git.attached().hunks and #git.attached().hunks > 0 end, "attach to a conflict")
  local parent = dir
  repo()
  local child = dir
  write("s.txt", "s\n")
  sh("add", "-A")
  sh("commit", "-qm", "sub")
  dir = parent
  sh("merge", "--abort")
  sh("-c", "protocol.file.allow=always", "submodule", "add", "-q", child, "sub")
  dir = parent .. "/sub"
  write("s.txt", "changed\n")
  vim.cmd.edit(dir .. "/s.txt")
  wait(settled, "attach in a submodule")
  eq({ 0, 1, 0, dir }, { vim.b.gitsigns_status_dict.added, vim.b.gitsigns_status_dict.changed, vim.b.gitsigns_status_dict.removed, vim.b.gitsigns_status_dict.root })
end)

-- Neogit --------------------------------------------------------------------------------------
local refreshes, questions, answer = 0, {}, 1
api.nvim_create_autocmd("User", { pattern = "NeogitStatusRefreshed", callback = function()
  refreshes = refreshes + 1
end })
vim.fn.confirm = function(msg)
  questions[#questions + 1] = msg
  return answer
end

local function text()
  return table.concat(api.nvim_buf_get_lines(0, 0, -1, true), "\n")
end
local function press(keys)
  api.nvim_feedkeys(vim.keycode(keys), "mx", false)
end
--- Put the cursor on the nth line with this text.
local function on(what, nth)
  for i, l in ipairs(api.nvim_buf_get_lines(0, 0, -1, true)) do
    if l:find(what, 1, true) then
      nth = (nth or 1) - 1
      if nth == 0 then
        vim.cmd("normal! zv")
        return api.nvim_win_set_cursor(0, { i, 0 })
      end
    end
  end
  error("no line with " .. what .. " in\n" .. text())
end
--- Press keys and wait until the status buffer was drawn again.
local function change(keys)
  local before = refreshes
  press(keys)
  wait(function() return refreshes > before end, "refresh after " .. keys)
  -- The watcher may ask for one more.
  vim.wait(300)
end
local function read(name)
  local f = assert(io.open(dir .. "/" .. name, "rb"))
  local s = f:read("a")
  f:close()
  return s
end

--- A repository with `files` ({name, head, index, work}; false means no file) in a status buffer.
local function status(files)
  vim.cmd("silent! %bwipeout!")
  repo()
  write("base", "base\n")
  for _, stage in ipairs({ 2, 3, 4 }) do
    for _, f in ipairs(files) do
      if f[stage] then
        write(f[1], f[stage])
      elseif f[stage] == false then
        vim.fn.delete(dir .. "/" .. f[1])
      end
    end
    if stage < 4 then
      sh("add", "-A")
    end
    if stage == 2 then
      sh("commit", "-qm", "first")
    end
  end
  questions, answer = {}, 1
  local before = refreshes
  require("weld.neogit").open({ cwd = dir })
  wait(function() return refreshes > before and vim.bo.filetype == "NeogitStatus" end, "status")
end
local function porcelain()
  return sh("status", "--porcelain")
end

local two = lines(20, { [2] = "TWO", [18] = "X" })
check("neogit stages and unstages", function()
  status({ { "f.txt", lines(20), lines(20), two }, { "g.txt", nil, nil, "new\n" } })
  on("f.txt")
  press("<tab>")
  wait(function() return text():find("+TWO", 1, true) end, "diff")
  on("+X")
  change("s")
  eq(lines(20, { [18] = "X" }), index(), "one hunk")
  on("+TWO")
  press("V")
  change("s")
  eq(lines(20, { [2] = "l2\nTWO", [18] = "X" }), index(), "one line")
  on("Staged changes")
  change("u")
  eq(" M f.txt\n?? g.txt\n", porcelain())
  on("g.txt")
  change("s")
  eq(" M f.txt\nA  g.txt\n", porcelain())
  change("S")
  eq("M  f.txt\nA  g.txt\n", porcelain())
  change("U")
  eq(" M f.txt\n?? g.txt\n", porcelain())
  change("<c-s>")
  eq("M  f.txt\nA  g.txt\n", porcelain())
  eq({}, questions, "nothing to confirm")
end)

check("neogit discards", function()
  status({
    { "a.txt", lines(20), lines(20), two },
    { "both.txt", lines(20), lines(20, { [2] = "INDEX" }), lines(20, { [2] = "INDEX", [18] = "WORK" }) },
    { "gone.txt", "gone\n", false, false },
    { "new.txt", nil, "new\n" },
    { "d/untracked.txt", nil, nil, "u\n" },
  })
  answer = 2
  on("a.txt")
  press("x")
  wait(function() return #questions == 1 end)
  eq('Discard "a.txt"?', questions[1])
  eq(two, read("a.txt"), "refused")
  answer = 1
  press("<tab>")
  wait(function() return text():find("+TWO", 1, true) end, "diff")
  on("+TWO")
  change("x")
  eq("Discard hunk?", questions[2])
  eq(lines(20, { [18] = "X" }), read("a.txt"))
  on("a.txt")
  change("x")
  eq(lines(20), read("a.txt"))
  on("both.txt", 2)
  change("x")
  eq(lines(20), index("both.txt"))
  eq(lines(20, { [18] = "WORK" }), read("both.txt"), "the unstaged change stays")
  on("gone.txt")
  change("x")
  eq("gone\n", read("gone.txt"))
  on("new.txt")
  change("x")
  eq(nil, vim.uv.fs_stat(dir .. "/new.txt"))
  on("d/")
  change("x")
  eq('Recursively discard "d/"?', questions[#questions])
  eq(nil, vim.uv.fs_stat(dir .. "/d"))
  eq(" M both.txt\n", porcelain())
end)

check("neogit commits with the message written here", function()
  status({ { "f.txt", "a\n", "b\n" } })
  press("c")
  wait(function() return vim.bo.filetype == "NeogitPopup" end, "commit popup")
  press("c")
  wait(function() return vim.bo.filetype == "gitcommit" or vim.api.nvim_buf_get_name(0):find("COMMIT_EDITMSG") end, "editor")
  vim.cmd.stopinsert()
  api.nvim_buf_set_lines(0, 0, 1, false, { "written in nvim" })
  local before = refreshes
  press("<c-c><c-c>")
  wait(function() return refreshes > before end, "commit")
  eq("written in nvim\n", sh("log", "-1", "--format=%s"))
  eq("", porcelain())
end)

--- A repository with a commit for each name (a file of that name), oldest first.
local function commits(...)
  repo()
  for i, name in ipairs({ "base", ... }) do
    write(name, name .. "\n")
    sh("add", "-A")
    -- Without a time of its own a commit may be shown in any order.
    local env = { GIT_COMMITTER_DATE = ("2025-01-01T00:%02d:00"):format(i) }
    assert(vim.system({ "git", "commit", "-qm", name }, { cwd = dir, env = env }):wait().code == 0)
  end
end
local function log(ref)
  return (vim.trim(sh("log", "--format=%s", ref or "HEAD")):gsub("\n", " "))
end
--- Open a popup of the status buffer, press a key of it and answer its questions.
local function act(on_line, popup, key, ...)
  vim.cmd("silent! %bwipeout!")
  local before = refreshes
  require("weld.neogit").open({ cwd = dir })
  wait(function() return refreshes > before and vim.bo.filetype == "NeogitStatus" end, "status")
  if on_line then
    on(on_line)
  end
  local answers, ask = { ... }, require("weld.neogit.ask")
  local pick, input = ask.pick, ask.input
  ask.pick = function() return table.remove(answers, 1) end
  ask.input = ask.pick
  press(popup)
  wait(function() return vim.bo.filetype == "NeogitPopup" end, "popup " .. popup)
  change(key)
  ask.pick, ask.input = pick, input
  eq({}, answers, "answers not asked for")
end

check("neogit moves branches and commits", function()
  commits("a1", "a2")
  local origin = dir .. ".git"
  sh("init", "-q", "--bare", origin)
  sh("remote", "add", "origin", origin)
  sh("push", "-q", "origin", "HEAD~2:refs/heads/main")
  sh("fetch", "-q")
  sh("branch", "-q", "--set-upstream-to=origin/main")
  act(nil, "P", "e", "origin/other")
  eq("a2 a1 base", log("origin/other"), "push elsewhere")
  act(nil, "b", "s", "spun")
  eq("a2 a1 base", log("spun"), "spin-off")
  eq("base", log("main"), "spin-off resets the branch it left")
end)

check("neogit rewrites history without losing changes", function()
  questions, answer = {}, 1
  commits("a", "b", "c")
  write("a", "fixed\n")
  sh("add", "a")
  act(sh("rev-parse", "--short=7", "HEAD~2"):sub(1, 7), "c", "F")
  eq("c b a base", log(), "instant fixup")
  eq("fixed\n", sh("show", "HEAD~2:a"))

  write("a", "precious\n")
  act(nil, "X", "h", sh("rev-parse", "HEAD~1"):sub(1, 7))
  eq("b a base", log(), "hard reset")
  eq("", porcelain())
  local backup = vim.trim(sh("for-each-ref", "refs/backups", "--format=%(refname)"))
  eq("precious\n", sh("show", backup .. ":a"), "what a hard reset removes is kept")
end)

check("neogit tells about failures as neogit does", function()
  commits("a")
  sh("tag", "v1")
  sh("branch", "taken")
  write("a", "dirty\n")
  sh("stash", "push", "-q")
  local told, notify = {}, vim.notify
  vim.notify = function(msg, level) told[#told + 1] = { msg, level } end
  local function tells(expected, fn)
    told = {}
    fn()
    vim.wait(200, function() return #told >= #expected end)
    eq(expected, told)
  end
  local levels = vim.log.levels
  tells({ { "Branch taken already exists.", levels.WARN } }, function()
    local before = #require("weld.neogit.git").history
    vim.cmd("silent! %bwipeout!")
    require("weld.neogit").open({ cwd = dir })
    wait(function() return vim.bo.filetype == "NeogitStatus" and vim.bo.readonly end, "read-only status")
    local ask = require("weld.neogit.ask")
    local pick, input = ask.pick, ask.input
    ask.pick, ask.input = function() return "main" end, function() return "taken" end
    press("b")
    wait(function() return vim.bo.filetype == "NeogitPopup" end)
    press("n")
    wait(function() return #told > 0 end)
    ask.pick, ask.input = pick, input
    assert(#require("weld.neogit.git").history > before, "history")
  end)
  -- git says why in the history only.
  sh("remote", "add", "there", dir)
  tells({}, function() act(nil, "M", "a", "there", dir) end)
  vim.notify = notify
  press("$")
  wait(function() return vim.bo.filetype == "NeogitGitCommandHistory" end, "history")
  assert(text():find("  3 git remote add -f there", 1, true), text())
  press("q")

  -- A stash is always picked from the list, and a new repository opens in place of this one.
  local ask = require("weld.neogit.ask")
  act(nil, "Z", "d", "stash@{0}: WIP")
  eq("", sh("stash", "list"))
  local input = ask.input
  local new = dir .. "-new"
  vim.fn.mkdir(new)
  ask.input = function() return new end
  change("I")
  eq({ new, "NeogitStatus" }, { require("weld.neogit.git").state.root, vim.bo.filetype }, "init")
  ask.input = input
end)

-- Diffview ------------------------------------------------------------------------------------
local function fresh()
  vim.cmd("silent! DiffviewClose")
  vim.cmd("silent! tabonly! | silent! %bwipeout!")
  repo()
end
--- Run a command and wait for the view to show its first file.
local function view(cmd, ready)
  vim.cmd(cmd)
  local ui = require("weld.diffview.view")
  wait(function() return ui.current() and ui.current().opened and (not ready or ready(ui.current())) end, cmd)
  return ui.current()
end
local function diff_text(v, side)
  return table.concat(api.nvim_buf_get_lines(api.nvim_win_get_buf(v.wins[side]), 0, -1, true), "\n") .. "\n"
end
local function shows(path)
  return function(v)
    local win = v.wins.b
    return vim.wo[win].diff and api.nvim_buf_get_name(api.nvim_win_get_buf(win)):sub(-#path) == path
  end
end

check("diffview shows and stages files", function()
  fresh()
  write("a.txt", "a\n")
  write("d/b.txt", "b\n")
  sh("add", "-A")
  sh("commit", "-qm", "first")
  write("a.txt", "A\n")
  write("d/b.txt", "B\n")
  write("new.txt", "n\n")
  vim.cmd.edit(dir .. "/a.txt")
  local tabs, list = #api.nvim_list_tabpages(), vim.wo.list
  local v = view("DiffviewOpen", shows("a.txt"))
  eq(tabs + 1, #api.nvim_list_tabpages())
  eq({ "a\n", "A\n" }, { diff_text(v, "a"), diff_text(v, "b") })
  press("<tab>")
  wait(function() return shows("new.txt")(v) or shows("d/b.txt")(v) end, "next file")
  on("a.txt")
  press("s")
  wait(function() return porcelain():find("M  a.txt", 1, true) end, "staged")
  wait(function() return text():find("Staged changes", 1, true) end, "section")
  press("S")
  wait(function() return porcelain() == "M  a.txt\nM  d/b.txt\nA  new.txt\n" end, "all staged")
  press("U")
  wait(function() return porcelain() == " M a.txt\n M d/b.txt\n?? new.txt\n" end, "all unstaged")

  -- The index can be written from its window.
  wait(function() return text():find("a.txt", 1, true) end)
  on("a.txt")
  press("<cr>")
  wait(function() return shows("a.txt")(v) and api.nvim_buf_get_name(api.nvim_win_get_buf(v.wins.a)):find("/:0:/", 1, true) end)
  api.nvim_set_current_win(v.wins.a)
  api.nvim_buf_set_lines(0, 0, -1, true, { "in the index" })
  vim.cmd("silent write")
  wait(function() return index("a.txt") == "in the index\n" end, "index written")

  -- A file of the working tree gets its keys and window options back.
  local key = function() return vim.fn.maparg("<leader>e", "n", false, true).desc end
  api.nvim_set_current_win(v.wins.b)
  eq("Bring focus to the file panel", key())
  vim.cmd.tabprevious()
  eq(dir .. "/a.txt", api.nvim_buf_get_name(0))
  assert(key() ~= "Bring focus to the file panel", "key left behind")
  eq({ false, list }, { vim.wo.diff, vim.wo.list })
  vim.cmd.tabnext()
  wait(function() return vim.wo[v.wins.b].diff end, "back in the view")
  vim.cmd("DiffviewClose")
  eq(tabs, #api.nvim_list_tabpages())
end)

check("diffview restores a file", function()
  fresh()
  write("a.txt", "a\n")
  sh("add", "-A")
  sh("commit", "-qm", "first")
  write("a.txt", "A\n")
  vim.cmd.edit(dir .. "/a.txt")
  view("DiffviewOpen", shows("a.txt"))
  on("a.txt")
  press("X")
  wait(function() return vim.uv.fs_stat(dir .. "/a.txt") and read("a.txt") == "a\n" end, "restored")
  vim.cmd("silent! DiffviewClose")
end)

check("diffview resolves conflicts", function()
  fresh()
  sh("config", "merge.conflictstyle", "diff3")
  write("c.txt", lines(20))
  sh("add", "-A")
  sh("commit", "-qm", "first")
  sh("checkout", "-qb", "theirs")
  write("c.txt", lines(20, { [3] = "T3", [15] = "T15" }))
  sh("commit", "-qam", "theirs")
  sh("checkout", "-q", "main")
  write("c.txt", lines(20, { [3] = "O3", [15] = "O15" }))
  sh("commit", "-qam", "ours")
  vim.system({ "git", "merge", "theirs" }, { cwd = dir }):wait()
  vim.cmd.edit(dir .. "/c.txt")
  local v = view("DiffviewOpen", shows("c.txt"))
  eq({ lines(20, { [3] = "O3", [15] = "O15" }), lines(20, { [3] = "T3", [15] = "T15" }) }, { diff_text(v, "a"), diff_text(v, "c") })
  api.nvim_set_current_win(v.wins.b)
  press("gg]x<leader>ct")
  press("]x<leader>ca")
  eq(lines(20, { [3] = "T3", [15] = "O15\nl15\nT15" }), diff_text(v, "b"))
  vim.cmd("silent write")
  vim.cmd("DiffviewFocusFiles")
  on("c.txt")
  press("s")
  wait(function() return porcelain() == "M  c.txt\n" end, "resolved")
  vim.cmd("silent! DiffviewClose")
end)

check("diffview shows the history of files and lines", function()
  fresh()
  for i, change_ in ipairs({ {}, { [2] = "two" }, { [15] = "x" } }) do
    write("f.txt", lines(20, change_))
    write("other.txt", i .. "\n")
    sh("add", "-A")
    sh("commit", "-qm", "c" .. i)
  end
  vim.cmd.edit(dir .. "/f.txt")
  local v = view("DiffviewFileHistory", function(v) return #v.commits == 3 and v.entry and v.entry.path end)
  eq({ "c3", "c2", "c1" }, vim.tbl_map(function(c) return c.subject end, v.commits))
  eq(2, #v.commits[1].files)
  vim.cmd("DiffviewClose")
  v = view("DiffviewFileHistory %", shows("f.txt"))
  eq({ lines(20, { [2] = "two" }), lines(20, { [15] = "x" }) }, { diff_text(v, "a"), diff_text(v, "b") })
  vim.cmd("DiffviewClose")
  v = view("2,3DiffviewFileHistory", shows("f.txt"))
  eq({ "c3", "c2", "c1" }, vim.tbl_map(function(c) return c.subject end, v.commits))
  vim.cmd("DiffviewClose")
  v = view("15,15DiffviewFileHistory", shows("f.txt"))
  eq({ "c3", "c1" }, vim.tbl_map(function(c) return c.subject end, v.commits))
  vim.cmd("DiffviewClose")
end)

check("diffview lists the history while git is still reading it", function()
  fresh()
  for i = 1, 60 do
    write("f.txt", i .. "\n")
    sh("add", "-A")
    sh("commit", "-qm", "c" .. i)
  end
  vim.cmd.edit(dir .. "/f.txt")
  -- A git whose log stops halfway, in the middle of a commit, until it is told to go on.
  local path, bin, go = vim.env.PATH, vim.fn.tempname(), vim.fn.tempname()
  vim.fn.mkdir(bin)
  vim.fn.writefile({
    "#!/bin/sh",
    'case "$*" in *--numstat*) ;; *) exec ' .. vim.fn.exepath("git") .. ' "$@" ;; esac',
    vim.fn.exepath("git") .. ' "$@" > ' .. go .. ".log",
    "head -c 9000 " .. go .. ".log",
    "echo $$ > " .. go .. ".pid",
    "while [ ! -e " .. go .. " ]; do sleep 0.02; done",
    "tail -c +9001 " .. go .. ".log",
  }, bin .. "/git")
  vim.fn.setfperm(bin .. "/git", "rwxr-xr-x")
  vim.env.PATH = bin .. ":" .. path
  local ok, err = pcall(function()
    local v = view("DiffviewFileHistory", function(v) return v.updating and v.opened end)
    local known = #v.commits
    assert(known > 20 and known < 60, "commits so far: " .. known)
    eq({ "59\n", "60\n" }, { diff_text(v, "a"), diff_text(v, "b") })
    assert(table.concat(api.nvim_buf_get_lines(v.panel.buf, 0, -1, false), "\n"):find("File history  " .. known .. "  updating…", 1, true))
    -- What the user does meanwhile stays: the open file, the cursor and what the panel shows.
    press("<tab>")
    wait(function() return v.entry == v.commits[2].files[1] end, "second commit")
    api.nvim_set_current_win(v.panel.win)
    press("15Gzt")
    local seen = vim.fn.winsaveview()
    vim.fn.writefile({}, go)
    wait(function() return not v.updating end, "all commits")
    eq(60, #v.commits)
    eq({ "c60", "c1" }, { v.commits[1].subject, v.commits[60].subject })
    eq(v.commits[2].files[1], v.entry)
    eq({ seen.lnum, seen.topline }, { vim.fn.line("."), vim.fn.line("w0") })
    vim.cmd("DiffviewClose")

    vim.fn.delete(go)
    vim.fn.delete(go .. ".pid")
    vim.cmd.edit(dir .. "/f.txt")
    v = view("DiffviewFileHistory", function(v) return v.updating and v.opened end)
    local pid = tonumber(vim.fn.readfile(go .. ".pid")[1])
    vim.cmd("DiffviewClose")
    wait(function() return not vim.uv.kill(pid, 0) end, "git stopped with the view")
  end)
  vim.env.PATH = path
  vim.fn.writefile({}, go)
  assert(ok, err)
end)

check("diffview tells autocommands, places the cursor and keeps a log", function()
  fresh()
  write("a.txt", lines(60))
  write("b.txt", lines(60))
  sh("add", "-A")
  sh("commit", "-qm", "first")
  write("a.txt", lines(60, { [30] = "x" }))
  write("b.txt", lines(60, { [30] = "x" }))
  vim.cmd.edit(dir .. "/a.txt")
  vim.wait(20) -- the view closed before still tells so
  local events, scrolloff = {}, vim.o.scrolloff
  vim.o.scrolloff = 4
  local id = api.nvim_create_autocmd("User", {
    pattern = "Diffview*",
    callback = function(e)
      events[#events + 1] = e.match:sub(9) .. (e.match:find("DiffBuf") and (vim.wo.diff and "+" or "-") or "")
    end,
  })
  local function took(expected, what)
    wait(function() return #events >= #expected end, what)
    eq(expected, events)
    events = {}
  end
  local first = { "DiffBufWinEnter+", "DiffBufRead+", "DiffBufWinEnter+", "DiffBufRead+" }
  local v = view("DiffviewOpen", shows("a.txt"))
  took(vim.list_extend({ "ViewPostLayout", "ViewOpened", "ViewEnter" }, first), "opened")
  -- One line down and up again: 'scrolloff' pushes the cursor below the fold.
  eq({ 1, 28 }, { api.nvim_win_get_cursor(v.wins.a)[1], api.nvim_win_get_cursor(v.wins.b)[1] })
  press("<tab>")
  took(first, "next file")
  press("<tab>")
  took({ "DiffBufWinEnter+", "DiffBufWinEnter+" }, "shown before")
  eq({ 28, 28 }, { api.nvim_win_get_cursor(v.wins.a)[1], api.nvim_win_get_cursor(v.wins.b)[1] })
  vim.cmd("DiffviewClose")
  took({ "ViewLeave", "ViewClosed" }, "closed")
  api.nvim_del_autocmd(id)
  vim.o.scrolloff = scrolloff

  vim.cmd("DiffviewLog")
  assert(vim.wait(1000, function() return text():find(":DiffviewOpen", 1, true) end), "command in the log")
  eq(vim.fn.line("$"), vim.fn.line("."))
  vim.cmd("bwipeout!")
end)

check("diffview changes the options of a history", function()
  fresh()
  for i = 1, 3 do
    write("f.txt", i .. "\n")
    sh("add", "-A")
    sh("commit", "-qm", "c" .. i)
  end
  vim.cmd.edit(dir .. "/f.txt")
  local v = view("DiffviewFileHistory", function(v) return #v.commits == 3 and v.entry and v.entry.path end)
  press("g!")
  press("-r")
  press("q")
  wait(function() return v.commits[1].subject == "c1" and v.entry == v.commits[1].files[1] end, "reversed")
  eq(v.panel.win, api.nvim_get_current_win())
  vim.cmd("DiffviewClose")
end)

check("commands complete", function()
  fresh()
  write("a.txt", "a\n")
  sh("add", "-A")
  sh("commit", "-qm", "first")
  sh("branch", "topic")
  vim.cmd.edit(dir .. "/a.txt")
  local function complete(line) return vim.fn.getcompletion(line, "cmdline") end
  assert(vim.tbl_contains(complete("DiffviewOpen top"), "topic"))
  assert(vim.tbl_contains(complete("DiffviewOpen --unt"), "--untracked-files"))
  eq({ "--untracked-files=normal", "--untracked-files=no" }, complete("DiffviewOpen --untracked-files=n"))
  assert(vim.tbl_contains(complete("DiffviewFileHistory --max"), "--max-count"))
  assert(vim.tbl_contains(complete("Gitsigns toggle_"), "toggle_word_diff"))
end)

if failures > 0 then
  print("WELD_GIT_FAILED " .. failures)
  vim.cmd.cquit()
end
print("WELD_GIT_PASSED")
