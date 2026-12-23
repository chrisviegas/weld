-- Headless checks of weld.picker against a throwaway git repository.
--   nvim --headless --cmd 'set columns=160 lines=45' -u nvim-config/init.lua -c "luafile tests/picker.lua" +qa!
local api, fn = vim.api, vim.fn
do -- keep the user's clipboard out of the test
  local saved = {}
  local function copy(reg)
    return function(lines, kind)
      saved[reg] = { lines, kind }
    end
  end
  local function paste(reg)
    return function()
      return saved[reg] or { { "" }, "v" }
    end
  end
  vim.g.clipboard = {
    name = "test",
    copy = { ["+"] = copy("+"), ["*"] = copy("*") },
    paste = { ["+"] = paste("+"), ["*"] = paste("*") },
  }
end
local tmp = fn.tempname()
vim.env.XDG_DATA_HOME = tmp .. "/data" -- history and frecency of the test stay out of the real ones
local repo = tmp .. "/repo"
local picker = require("weld.picker")
local errors = {}
local notify = vim.notify
vim.notify = function(msg, level)
  if (level or 0) >= vim.log.levels.WARN then
    errors[#errors + 1] = msg
  end
end

local function sh(...)
  local res = vim.system({ ... }, { cwd = repo, text = true }):wait()
  assert(res.code == 0, table.concat({ ... }, " ") .. ": " .. res.stderr)
  return res.stdout
end

local function git(...)
  return sh("git", "-c", "user.name=t", "-c", "user.email=t@t", ...)
end

local function write(name, text)
  fn.mkdir(fn.fnamemodify(repo .. "/" .. name, ":h"), "p")
  fn.writefile(vim.split(text, "\n"), repo .. "/" .. name)
end

local function wait(what, cond)
  if not vim.wait(20000, cond, 10) then -- language servers start slowly on a busy machine
    error("timeout: " .. what .. "\n" .. table.concat(errors, "\n"), 2)
  end
end

local function ready(s)
  assert(s, "the picker did not open")
  wait("results", function()
    return s.closed or not s.picker:is_active()
  end)
  return s
end

local function names(s)
  local ret = vim.tbl_map(function(item)
    return item.file or item.text
  end, s.filtered)
  table.sort(ret)
  return table.concat(ret, " ")
end

local function type_in(s, text)
  api.nvim_buf_set_lines(s.picker.input.win.buf, 0, -1, false, { text })
  api.nvim_exec_autocmds("TextChangedI", { buffer = s.picker.input.win.buf })
  vim.wait(150)
  return ready(s)
end

local function close(s)
  s:close()
  wait("close", function()
    return s.closed
  end)
  for _, win in ipairs(api.nvim_list_wins()) do
    local buf = api.nvim_win_get_buf(win)
    assert(not vim.bo[buf].filetype:find("^weld_picker"), "leaked window")
  end
end

local function eq(got, want)
  assert(vim.deep_equal(got, want), ("got %s, want %s"):format(vim.inspect(got), vim.inspect(want)))
end

local checks = {
  function() -- every group the windows are mapped to leads to one with a definition
    local s = ready(picker.files())
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      for name in vim.wo[win].winhighlight:gmatch(":(%u[%w_]+)") do
        local hl = vim.api.nvim_get_hl(0, { name = name })
        while hl.link do
          name, hl = hl.link, vim.api.nvim_get_hl(0, { name = hl.link })
        end
        assert(next(hl), name .. " is not defined")
      end
    end
    close(s)
  end,

  function() -- a row: names at the left, the rest against the right edge, both cut when there is no room
    local arrange = require("weld.picker.list").arrange
    local function row(name, place, width)
      local text, marks = arrange("  " .. name .. place, {
        { col = 2 + #name, end_col = 2 + #name + #place, side = "right", hl_group = "WeldMuted" },
      }, width)
      return text, marks[1] and text:sub(marks[1].col + 1, marks[1].end_col)
    end
    eq({ row("a.lua", "lua/weld", 24) }, { "  a.lua       lua/weld", "lua/weld" })
    eq({ row("a.lua", "lua/weld/picker/source", 24) }, { "  a.lua       …/source", "…/source" })
    eq({ row(("n"):rep(30), "lua", 24) }, { "  " .. ("n"):rep(13) .. "…   lua", "lua" })
    eq({ row(("n"):rep(30), "", 24) }, { "  " .. ("n"):rep(19) .. "…" })
  end,

  function() -- the page covers the screen with a blank row between two results; a menu covers only what it needs
    local s = ready(picker.autocmds())
    local list, root = s.picker.list, s.picker.layout.root.win
    local function size(win)
      return { api.nvim_win_get_width(win), api.nvim_win_get_height(win) }
    end
    eq(size(root), { vim.o.columns, vim.o.lines - vim.o.cmdheight })
    list:move(10, true)
    vim.cmd.redraw()
    eq(fn.screenpos(list.win.win, 11, 1).row - fn.screenpos(list.win.win, 1, 1).row, 20 - 2 * (list.top - 1))
    s.picker:action("list_scroll_top")
    eq(list:idx2row(list.cursor), 1 + list.state.scrolloff)
    eq(api.nvim_win_get_cursor(list.win.win)[1], list:idx2row(list.cursor))
    s.picker:action("list_bottom")
    eq(list.cursor, list:count())
    assert(fn.screenpos(list.win.win, list:idx2row(list.cursor), 1).row > 0, "the last result is on screen")
    s.picker:action("layout_right")
    assert(size(s.picker.layout.root.win)[1] < vim.o.columns, "a split at the side")
    s.picker:action("toggle_maximize")
    eq(size(s.picker.layout.root.win)[1], vim.o.columns)
    s.picker:action("toggle_maximize")
    assert(s.picker.layout.split, "back to the split")
    close(s)
    s = ready(picker.select({ "one", "two" }, { prompt = "Pick:" }, function() end))
    eq(s.picker.layout.root.opts.height, 6)
    close(s)
  end,

  function() -- files: hidden and ignored files only when toggled
    local s = ready(picker.files())
    eq(names(s), "a.lua b.lua docs/c.md new.lua")
    s.picker:action("toggle_hidden")
    ready(s)
    assert(names(s):find(".hid.lua", 1, true), names(s))
    s.picker:action("toggle_ignored")
    ready(s)
    assert(names(s):find("out/x.lua", 1, true), names(s))
    close(s)
  end,

  function() -- fzf syntax, then resume with the same prompt
    local s = ready(picker.files())
    type_in(s, "lua$ !new")
    eq(names(s), "a.lua b.lua")
    close(s)
    local again = ready(picker.resume())
    eq(names(again), "a.lua b.lua")
    close(again)
  end,

  function() -- git_files comes from the index
    local s = ready(picker.git_files())
    eq(names(s), ".gitignore .hid.lua a.lua b.lua docs/c.md")
    close(s)
  end,

  function() -- live grep, with rg arguments after `--`
    local s = ready(picker.grep())
    type_in(s, "need.e")
    eq(#s.filtered, 4)
    type_in(s, "needle -- -g *.md")
    eq(names(s), "docs/c.md")
    close(s)
  end,

  function() -- grep_word: fixed string, whole word
    local s = ready(picker.grep_word({ search = "needle" }))
    eq(names(s), "a.lua b.lua docs/c.md")
    close(s)
    s = ready(picker.grep_word({ search = "f(x)" }))
    eq(names(s), "a.lua")
    close(s)
  end,

  function() -- select all, then the quickfix list
    local s = ready(picker.grep_word({ search = "needle" }))
    s.picker:action("select_all")
    s.picker:action("qflist")
    wait("quickfix", function()
      return #fn.getqflist() == 3
    end)
    local first = fn.getqflist()[1]
    assert(first.lnum > 0 and first.col > 0 and first.text:find("needle"), vim.inspect(first))
    vim.cmd.cclose()
  end,

  function() -- confirm jumps to the match
    local s = ready(picker.grep_word({ search = "f(x)" }))
    s.picker:action("confirm")
    wait("jump", function()
      return api.nvim_buf_get_name(0):find("a.lua", 1, true) ~= nil
    end)
    eq(api.nvim_win_get_cursor(0), { 2, 10 })
  end,

  function() -- git_status stages and unstages
    local s = ready(picker.git_status())
    type_in(s, "b.lua")
    s.picker:action("git_stage")
    wait("stage", function()
      return s.filtered[1] and s.filtered[1].status == "M "
    end)
    eq(git("diff", "--cached", "--name-only"), "b.lua\n")
    s.picker:action("git_stage")
    wait("unstage", function()
      return git("diff", "--cached", "--name-only") == ""
    end)
    ready(s)
    close(s)
  end,

  function() -- the log and hunks
    local s = ready(picker.git_log())
    eq(s.filtered[1].msg, "second")
    close(s)
    s = ready(picker.git_diff())
    eq(names(s), "b.lua")
    close(s)
  end,

  function() -- buffers can be deleted from the list
    vim.cmd.edit("a.lua")
    vim.cmd.edit("b.lua")
    local s = ready(picker.buffers())
    type_in(s, "a.lua")
    s.picker:action("bufdelete")
    wait("bufdelete", function()
      return fn.buflisted("a.lua") == 0
    end)
    close(s)
  end,

  function() -- a colorscheme is a preview until it is confirmed
    local before = vim.g.colors_name
    local s = ready(picker.colorschemes())
    type_in(s, "^desert$")
    wait("preview", function()
      return vim.g.colors_name == "desert"
    end)
    close(s)
    wait("revert", function()
      return vim.g.colors_name == before
    end)
  end,

  function() -- select: the choice, and nil when closed
    local choice = {}
    local function open()
      return ready(picker.select({ "one", "two" }, { prompt = "Pick:" }, function(item, idx)
        choice = { item, idx, true }
      end))
    end
    local s = open()
    type_in(s, "two")
    s.picker:action("confirm")
    wait("choice", function()
      return choice[3]
    end)
    eq(choice, { "two", 2, true })
    choice = {}
    s = open()
    close(s)
    wait("cancel", function()
      return choice[3]
    end)
    eq(choice[1], nil)
  end,

  function() -- notifications given by another module, newest first
    local s = ready(picker.notifications({
      { time = 1, level = "info", title = "t", msg = "old" },
      { time = 2, level = "error", title = "t", msg = "new" },
    }))
    eq(#s.filtered, 2)
    assert(s.filtered[1].text:find("new"), s.filtered[1].text)
    close(s)
  end,

  function() -- every other source opens
    local later = { "select", "notifications", "icons" }
    for name in pairs(require("weld.picker.sources")) do
      if not name:find("^gh_") and not vim.tbl_contains(later, name) then
        local ok, s = pcall(picker[name])
        assert(ok, name .. ": " .. tostring(s))
        if s then
          ready(s)
          close(s)
        end
      end
    end
    errors = vim.tbl_filter(function(msg)
      return not msg:find("^No results found") and not msg:find("LSP") and not msg:find("lsp")
    end, errors)
  end,
}

fn.mkdir(repo, "p")
git("init", "-q")
write(".gitignore", "out")
write(".hid.lua", "")
write("a.lua", "-- needle\nlocal y = f(x)")
write("b.lua", "local needle = 1")
write("docs/c.md", "a needle")
write("out/x.lua", "")
git("add", "-A")
git("commit", "-qm", "first")
git("commit", "-q", "--allow-empty", "-m", "second")
write("b.lua", "local needle = 1\n-- needles")
write("new.lua", "")
vim.cmd.cd(repo)

for i, check in ipairs(checks) do
  local ok, err = xpcall(check, debug.traceback)
  if not ok then
    io.stderr:write(("FAIL picker #%d: %s\n"):format(i, err))
    vim.cmd.cquit()
  end
end
vim.notify = notify
if #errors > 0 then
  io.stderr:write("FAIL picker: " .. table.concat(errors, "\n") .. "\n")
  vim.cmd.cquit()
end
vim.cmd.cd("/")
fn.delete(tmp, "rf")
print("WELD_PICKER_PASSED " .. #checks .. "/" .. #checks)
