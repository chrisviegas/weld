-- Toggles, terminal, buffer deletion, scratch, zoom and core key maps, driven through the real keys.
-- Run: nvim --headless -u nvim-config/init.lua "+luafile tests/core.lua"
local api = vim.api
dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/clipboard.lua")
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
vim.cmd.cd(vim.fn.fnameescape(dir))
vim.env.SHELL, vim.o.shell = "/bin/sh", "/bin/sh"

local function feed(keys)
  api.nvim_feedkeys(vim.keycode(keys), "mx", false)
end
local function edit(name, lines)
  vim.fn.writefile(lines, name)
  vim.cmd.edit(name)
  return api.nvim_get_current_buf()
end
local function eq(want, got, what)
  assert(vim.deep_equal(want, got), ("%s: expected %s, got %s"):format(what, vim.inspect(want), vim.inspect(got)))
end

local tests = {}
local startup_error = vim.v.errmsg

function tests.startup()
  eq("", startup_error, "error while starting")
end

function tests.toggles()
  edit("a.txt", { "one", "two" })
  vim.wo.number, vim.wo.relativenumber = true, true
  feed("<leader>ul")
  eq({ false, false }, { vim.wo.number, vim.wo.relativenumber }, "<leader>ul off")
  feed("<leader>ul")
  eq({ true, true }, { vim.wo.number, vim.wo.relativenumber }, "<leader>ul restores both")
  local wrap = vim.wo.wrap
  feed("<leader>uw")
  eq(not wrap, vim.wo.wrap, "<leader>uw")
  feed("<leader>uw")
  for lhs, toggle in pairs(require("weld.toggles").by_lhs) do
    eq("boolean", type(toggle.get()), lhs .. " state")
  end
end

function tests.comment_lines_keep_the_clipboard()
  edit("b.lua", { "local a = 1" })
  vim.fn.setreg('"', "keep")
  feed("gcohi<esc>")
  feed("gggcOtop<esc>")
  eq({ "-- top", "local a = 1", "-- hi" }, api.nvim_buf_get_lines(0, 0, -1, false), "gco/gcO")
  eq("keep", vim.fn.getreg('"'), "unnamed register")
  vim.cmd("silent! write")
end

function tests.buffer_delete_keeps_the_layout()
  local first = edit("c.txt", { "c" })
  local second = edit("d.txt", { "d" })
  vim.cmd.vsplit()
  local wins = #api.nvim_tabpage_list_wins(0)
  feed("<leader>bd")
  eq(wins, #api.nvim_tabpage_list_wins(0), "windows after <leader>bd")
  eq(false, vim.bo[second].buflisted, "deleted buffer")
  eq(first, api.nvim_get_current_buf(), "alternate buffer shown")
  vim.cmd.only()
  edit("e.txt", { "e" })
  feed("<leader>bo")
  eq(1, #vim.fn.getbufinfo({ buflisted = 1 }), "buffers after <leader>bo")
end

function tests.terminal()
  local terminal = require("weld.terminal")
  local origin = api.nvim_get_current_win()
  terminal.toggle({ cwd = dir })
  local term_win = api.nvim_get_current_win()
  local term_buf = api.nvim_get_current_buf()
  eq("terminal", vim.bo.buftype, "terminal buffer")
  terminal.toggle({ cwd = dir })
  eq(false, api.nvim_win_is_valid(term_win), "toggle hides")
  eq(origin, api.nvim_get_current_win(), "focus returns")
  terminal.toggle({ cwd = dir })
  eq(term_buf, api.nvim_get_current_buf(), "same session comes back")
  vim.fn.chansend(vim.bo[term_buf].channel, "exit 0\n")
  assert(vim.wait(5000, function() return not api.nvim_buf_is_valid(term_buf) end), "terminal closes on exit 0")
end

function tests.scratch()
  local scratch = require("weld.scratch")
  scratch.open({ ft = "lua", name = "Test" .. vim.uv.hrtime() })
  local buf, file = api.nvim_get_current_buf(), api.nvim_buf_get_name(0)
  eq("editor", api.nvim_win_get_config(0).relative, "scratch floats")
  api.nvim_buf_set_lines(buf, 0, -1, false, { "vim.g.weld_scratch_ran = 1", "print('x')" })
  feed("<cr>")
  eq(1, vim.g.weld_scratch_ran, "<cr> runs the Lua buffer")
  feed("q")
  eq(1, vim.fn.filereadable(file), "scratch is saved on close")
  assert(vim.iter(scratch.list()):any(function(s) return s.file == file end), "scratch is listed")
  os.remove(file)
  os.remove(file .. ".meta")
end

function tests.zoom()
  local zen = require("weld.zen")
  vim.cmd.vsplit()
  feed("<leader>wm")
  eq(true, zen.is_open(), "zoom opens")
  feed("<leader>wm")
  eq(false, zen.is_open(), "zoom closes")
  feed("<leader>uz")
  eq({ true, true }, { zen.is_open(), require("weld.dim").is_enabled() }, "zen opens and dims")
  feed("<leader>uz")
  eq({ false, false }, { zen.is_open(), require("weld.dim").is_enabled() }, "zen restores")
  vim.cmd.only()
end

function tests.lists()
  feed("<leader>xq")
  eq("qf", vim.bo.filetype, "<leader>xq opens the quickfix window")
  feed("<leader>xq")
  eq(0, vim.fn.getqflist({ winid = 0 }).winid, "<leader>xq closes it")
end

local failed = 0
for name, fn in vim.spairs(tests) do
  vim.cmd("silent! only")
  local ok, err = xpcall(fn, debug.traceback)
  if not ok then
    failed = failed + 1
    io.stderr:write(("FAIL %s: %s\n"):format(name, err))
  end
end
vim.fn.delete(dir, "rf")
if failed > 0 then
  vim.cmd("cq 1")
end
print("WELD_CORE_PASSED")
vim.cmd("qa!")
