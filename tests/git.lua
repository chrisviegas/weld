-- Regression checks for git signs, staging, the git page and diffview.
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
    local line = table.concat(vim.tbl_map(function(c) return c[1] end, look.layout(row, room)))
    eq(room, api.nvim_strwidth(line), line)
    return line
  end
  local row = { { "* " }, { "new_name.lua", cut = "tail" }, { "  " }, { "lua/some/old", cut = "head" }, right = { { "+1 M" } } }
  eq("* new_name.lua  lua/some/old    +1 M", text(row, 36))
  eq("* new_name.lua  …e/old  +1 M", text(row, 28)) -- the last one gives way first
  eq("* new_na…  …e/old  +1 M", text(row, 23))
  text(row, 9)
  eq("", look.fit("long", 0))
end)

check("prose fits the pane", function()
  local fold = require("weld.git.show").fold
  eq({ { { "  " }, { "one two three four" } }, { { "  five six" } } }, fold({ { { "  " }, { "one two three four five six" } } }, 24))
  eq({ { { "x", "Title" } }, {}, { { ("y"):rep(40) } } }, fold({ { { "x", "Title" } }, {}, { { ("y"):rep(40) } } }, 24))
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
  -- One write instead of a process per setting, and no upkeep process after every commit.
  local f = assert(io.open(dir .. "/.git/config", "a"))
  f:write("[user]\n\tname = T\n\temail = t@example.com\n[commit]\n\tgpgsign = false\n[maintenance]\n\tauto = false\n")
  f:close()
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
local function index_stamp()
  local s = vim.uv.fs_stat(dir .. "/.git/index")
  return s and { s.ino, s.size, s.mtime.sec, s.mtime.nsec }
end
local function act(cmd)
  local before, stamp = index(), index_stamp()
  vim.cmd("silent " .. cmd)
  wait(function()
    -- Ask git only after the index file was replaced: a process for every look costs more than the action.
    local now = index_stamp()
    if vim.deep_equal(now, stamp) then
      return false
    end
    stamp = now
    return index() ~= before
  end, cmd)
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

-- The git page ---------------------------------------------------------------------------------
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
        api.nvim_win_set_cursor(0, { i, 0 })
        return api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
      end
    end
  end
  error("no line with " .. what .. " in\n" .. text())
end
--- Press keys and wait until the page was read again.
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
local function porcelain()
  return sh("--no-optional-locks", "status", "--porcelain") -- it must not hold the index while the editor writes it
end

--- Open the page on the repository.
local function page(room)
  vim.cmd("silent! tabonly! | silent! %bwipeout!")
  wait(function() return not require("weld.git.home").is_open() end, "the page before")
  questions, answer = {}, 1
  local before = refreshes
  require("weld.neogit").open({ cwd = dir, room = room or "Changes" })
  wait(function() return refreshes > before and vim.bo.filetype == "WeldGit" end, "page")
  vim.wait(300)
end
--- Go to the diff of the row under the cursor, and to the line with this text.
local function in_diff(what)
  if vim.bo.filetype == "WeldGit" then
    press("<tab>")
  end
  eq("WeldGitDiff", vim.bo.filetype)
  wait(function() return text():find(what, 1, true) end, "diff with " .. what)
  on(what)
end

--- The page of a repository with `files` ({name, head, index, work}; false means no file).
local function status(files)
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
  page()
end

local two = lines(20, { [2] = "TWO", [18] = "X" })
check("the page stages and unstages files, hunks and lines", function()
  status({ { "f.txt", lines(20), lines(20), two }, { "g.txt", nil, nil, "new\n" }, { "h.txt", nil, nil, "1\n2\n3\n" } })
  on("f.txt")
  in_diff("X")
  change("s")
  eq(lines(20, { [18] = "X" }), index(), "one hunk")
  in_diff("TWO")
  press("V")
  change("s")
  eq(lines(20, { [2] = "l2\nTWO", [18] = "X" }), index(), "one line")
  require("weld.git.home").focus()
  on("Staged")
  change("u")
  eq(" M f.txt\n?? g.txt\n?? h.txt\n", porcelain(), "a whole section")
  on("h.txt")
  in_diff("2")
  press("V")
  change("s")
  eq("2\n", index("h.txt"), "a line of a new file")
  eq("1\n2\n3\n", read("h.txt"))
  require("weld.git.home").focus()
  on("Staged")
  change("u")
  on("g.txt")
  change("s")
  eq(" M f.txt\nA  g.txt\n?? h.txt\n", porcelain())
  change("S")
  eq("M  f.txt\nA  g.txt\nA  h.txt\n", porcelain())
  change("U")
  eq(" M f.txt\n?? g.txt\n?? h.txt\n", porcelain())
  on("f.txt")
  change("2s")
  eq("M  f.txt\nA  g.txt\n?? h.txt\n", porcelain(), "a count")
  change(".")
  eq("M  f.txt\nA  g.txt\nA  h.txt\n", porcelain(), "again")
  on("f.txt")
  press("Vj")
  change("u")
  eq(" M f.txt\nA  h.txt\n?? g.txt\n", porcelain(), "a selection")
  eq({}, questions, "nothing to confirm")
end)

check("the page is read once after an action here, and again after a change from outside", function()
  status({ { "f.txt", lines(20), lines(20), two }, { "g.txt", "g\n", "g\n", "G\n" } })
  local before = refreshes
  on("f.txt")
  change("s")
  vim.wait(300)
  eq(1, refreshes - before, "reads after staging")
  before = refreshes
  sh("add", "g.txt")
  wait(function() return refreshes > before end, "refresh after git add outside")
  wait(function() return text():find("Staged (2)", 1, true) end, "g.txt is staged here too")
  eq("M  f.txt\nM  g.txt\n", porcelain())
end)

check("the page discards, and asks first", function()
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
  wait(function() return #questions == 1 end, "question")
  eq("Discard a.txt? This cannot be undone.", questions[1])
  eq(two, read("a.txt"), "refused")
  answer = 1
  in_diff("TWO")
  change("x")
  eq("Discard this hunk? This cannot be undone.", questions[2])
  eq(lines(20, { [18] = "X" }), read("a.txt"))
  require("weld.git.home").focus()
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
  on("untracked.txt")
  change("x")
  eq(nil, vim.uv.fs_stat(dir .. "/d"))
  eq(" M both.txt\n", porcelain())
end)

check("the page commits with the message written here, and undoes it", function()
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
  wait(function() return vim.bo.filetype == "WeldGit" end, "back in the list")
  vim.wait(300)
  change("u")
  eq({ 'Undo commit "written in nvim"? Its changes stay staged.' }, questions)
  eq("first\n", sh("log", "-1", "--format=%s"))
  eq("M  f.txt\n", porcelain())
  change("<c-r>")
  eq("written in nvim\n", sh("log", "-1", "--format=%s"))
  eq("", porcelain())
end)

check("what undo and redo find in the reflog", function()
  local find = require("weld.git.undo").find
  local function entries(...)
    local out = {}
    for i, what in ipairs({ ... }) do
      out[i] = { oid = tostring(i), text = what }
    end
    return out
  end
  eq("move", find(entries("rebase (finish): returning to refs/heads/x", "rebase (pick): b", "rebase (start): checkout y", "commit: b", "commit: a")).kind)
  eq("4", find(entries("rebase (finish): returning to refs/heads/x", "rebase (pick): b", "rebase (start): checkout y", "commit: b")).from)
  eq({ "main", "x" }, (function(a) return { a.from, a.to } end)(find(entries("checkout: moving from main to x", "commit: a"))))
  -- One undone: undo goes one further back, redo brings it again.
  local undone = entries("weld undo: moving to 1", "commit: b", "commit: a", "commit (initial): base")
  eq('commit "a"', find(undone).label)
  eq('commit "b"', find(undone, true).label)
  -- After something new there is nothing to redo.
  eq(nil, find(entries("commit: c", "weld undo: moving to 1", "commit: b", "commit: a"), true))
  eq('commit "b"', find(entries("weld redo: moving", "weld undo: moving", "commit: b", "commit: a")).label)
  eq(nil, find(entries("commit (initial): base")))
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
--- Answer the questions that keys ask.
local function answering(answers, run)
  local ask = require("weld.neogit.ask")
  local pick, input = ask.pick, ask.input
  ask.pick = function() return table.remove(answers, 1) end
  ask.input = ask.pick
  local ok, err = pcall(run)
  ask.pick, ask.input = pick, input
  assert(ok, err)
  eq({}, answers, "answers not asked for")
end
--- Open a menu of the page, press a key of it and answer its questions.
local function act(on_line, popup, key, ...)
  page("Commits")
  if on_line then
    on(on_line)
  end
  answering({ ... }, function()
    press(popup)
    wait(function() return vim.bo.filetype == "NeogitPopup" end, "popup " .. popup)
    change(key)
  end)
end

check("the message of a commit is folded until asked for", function()
  commits("a")
  write("a", "two\n")
  sh("commit", "-qam", "subject", "-m", "the long story")
  page("Commits")
  on("subject")
  press("<tab>")
  wait(function() return text():find("Message", 1, true) end, "the folded message")
  assert(not text():find("the long story", 1, true), "it starts folded")
  press("za")
  assert(text():find("the long story", 1, true), "za opens it")
  on("Message")
  press("<cr>")
  assert(not text():find("the long story", 1, true), "<cr> on its row closes it")
end)

check("the page rewrites commits with one key", function()
  commits("a", "b", "c", "d")
  write("a", "not committed\n")
  page("Commits")
  on(" c ")
  change("<a-j>")
  eq("d b c a base", log(), "moved down")
  change("<a-k>")
  eq("d c b a base", log(), "moved up, still on it")
  on(" c ")
  change("J")
  eq("d b a base", log(), "joined with the one below")
  eq("b\n\nc\n\n", sh("log", "-1", "--format=%B", "HEAD~1"), "both messages")
  change("u")
  eq("d c b a base", log(), "undone")
  on(" d ")
  press("Vj")
  change("J")
  eq("c b a base", log(), "a selection becomes one")
  on(" b ")
  change("x")
  eq('Drop "b"?', questions[#questions])
  eq("c a base", log())
  eq(" M a\n", porcelain(), "what is not committed stays")
  eq("not committed\n", read("a"))
end)

check("a commit that the remote has is not rewritten without asking", function()
  commits("a", "b")
  local origin = dir .. ".git"
  sh("init", "-q", "--bare", origin)
  sh("remote", "add", "origin", origin)
  sh("push", "-q", "-u", "origin", "HEAD:refs/heads/main")
  page("Commits")
  answer = 2
  on(" b ")
  press("J")
  wait(function() return #questions == 1 end, "question")
  eq("It is in origin/main already. Rewrite it anyway?", questions[1])
  eq("b a base", log())
end)

check("the other lists of the page", function()
  commits("a")
  sh("branch", "old")
  sh("branch", "other")
  write("a", "kept\n")
  sh("stash", "push", "-qm", "for later")
  sh("worktree", "add", "-q", dir .. "-tree", "old")
  page("Branches")
  on("other")
  answering({ "renamed" }, function() change("R") end)
  on("renamed")
  change("<cr>")
  eq("renamed\n", sh("branch", "--show-current"))
  change("u")
  eq("main\n", sh("branch", "--show-current"), "a switch is undone too")
  on("renamed")
  change("x")
  eq("main\nold\n", sh("branch", "--format=%(refname:short)"))

  press("gS")
  wait(function() return text():find("for later", 1, true) end, "stashes")
  on("for later")
  answering({ "much later" }, function() change("R") end)
  assert(sh("stash", "list"):find("much later", 1, true), "renamed")
  on("much later")
  press("<cr>")
  wait(function() return text():find("a 1, 1", 1, true) end, "files of the stash")
  press("<c-o>")
  on("much later")
  change("x")
  eq("", sh("stash", "list"))

  press("L")
  wait(function() return text():find("Worktrees", 1, true) end, "worktrees")
  on("-tree")
  press("<cr>")
  wait(function() return require("weld.neogit.git").state.root == dir .. "-tree" and text():find("Changes", 1, true) end, "gone there")
  press("yy")
  press("q")
  wait(function() return not require("weld.git.home").is_open() end, "closed")
end)

check("the page shows its lists, the branch and the keys that matter", function()
  status({ { "f.txt", lines(20), lines(20), two } })
  local home = api.nvim_get_current_win()
  local list = api.nvim_win_get_position(home)
  assert(list[2] > 0 and list[2] + api.nvim_win_get_width(home) == vim.o.columns, "the list is at the right")
  assert(vim.wo[home].winbar:find("TabLineSel# Changes ", 1, true), vim.wo[home].winbar)
  assert(text():find("Head:     " .. sh("rev-parse", "HEAD"):sub(1, 7) .. " main first", 1, true), text())
  on("f.txt")
  press("<tab>")
  local pane = api.nvim_get_current_win()
  assert(pane ~= home)
  wait(function() return vim.wo[pane].winbar:find("stage hunk", 1, true) end, "keys of the diff")
  press("<tab>")
  wait(function() return not vim.wo[pane].winbar:find("stage hunk", 1, true) end, "keys of the list")
  press("L")
  assert(vim.wo[home].winbar:find("TabLineSel# Branches ", 1, true), vim.wo[home].winbar)
  local columns = vim.o.columns
  vim.o.columns = 90
  wait(function() return api.nvim_win_get_position(home)[1] > api.nvim_win_get_position(pane)[1] end, "the list under the diff")
  vim.o.columns = columns
  wait(function() return api.nvim_win_get_position(home)[2] > 0 and api.nvim_win_get_position(pane)[2] == 0 end, "side by side")
end)

check(":Neogit opens the page or a menu", function()
  commits("a")
  vim.cmd("silent! tabonly! | silent! %bwipeout!")
  vim.cmd("Neogit cwd=" .. dir)
  wait(function() return vim.bo.filetype == "WeldGit" end, "page")
  press("q")
  vim.cmd("Neogit commit cwd=" .. dir)
  wait(function() return vim.bo.filetype == "NeogitPopup" end, "menu")
  press("<esc>")
end)

check("the page opens a file where its change is", function()
  status({ { "f.txt", lines(20), lines(20), lines(20, { [18] = "X" }) } })
  on("f.txt")
  vim.wait(200)
  press("<cr>")
  wait(function() return api.nvim_buf_get_name(0) == dir .. "/f.txt" end, "file")
  eq(18, api.nvim_win_get_cursor(0)[1])
  eq(false, require("weld.git.home").is_open())
end)

check("the menus move branches and commits", function()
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

check("the menus rewrite history without losing changes", function()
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

check("the page tells what went wrong", function()
  commits("a")
  sh("branch", "taken")
  local told, notify = {}, vim.notify
  vim.notify = function(msg, level) told[#told + 1] = { msg, level } end
  page()
  answering({ "main", "taken" }, function()
    press("b")
    wait(function() return vim.bo.filetype == "NeogitPopup" end, "popup")
    press("n")
    wait(function() return #told > 0 end, "message")
  end)
  eq({ { "Branch taken already exists.", vim.log.levels.WARN } }, told)
  -- git says why in the history only.
  told = {}
  sh("remote", "add", "there", dir)
  act(nil, "M", "a", "there", dir)
  eq({}, told)
  vim.notify = notify
  press("$")
  wait(function() return vim.bo.filetype == "NeogitGitCommandHistory" end, "history")
  assert(text():find("  3 git remote add -f there", 1, true), text())
  press("q")
end)

check(":Git runs what it is given, quotes and all", function()
  commits("a")
  write("a", "b\n")
  page()
  assert(vim.fn.chdir(dir) ~= "") -- should :Git look elsewhere, it is not in the checkout this runs from
  vim.cmd([[Git commit -am "two words"]])
  wait(function() return log() == "two words a base" end, "commit")
  vim.wait(300)
  -- A folder that is not a repository may become one.
  vim.cmd("silent! tabonly! | silent! %bwipeout!")
  dir = dir .. "-new"
  vim.fn.mkdir(dir)
  page()
  eq({ dir, 1 }, { require("weld.neogit.git").state.root, vim.fn.isdirectory(dir .. "/.git") }, "init")
  vim.cmd("silent! tabonly! | silent! %bwipeout!")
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
  wait(function() -- git takes the file away and writes it again
    local ok, text = pcall(read, "a.txt")
    return ok and text == "a\n"
  end, "restored")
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
    local known
    wait(function()
      known = #v.commits
      return known > 20 and table.concat(api.nvim_buf_get_lines(v.panel.buf, 0, -1, false), "\n"):find("File History (" .. known .. ") (Updating...)", 1, true)
    end, "commits so far")
    assert(known < 60, "commits so far: " .. known)
    eq({ "59\n", "60\n" }, { diff_text(v, "a"), diff_text(v, "b") })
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
