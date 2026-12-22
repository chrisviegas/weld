-- Motions, text objects, scopes, indent guides, treesitter and bigfile.
-- Every expected value in `cases` was recorded from the real LazyVim setup on the same text and keys.
-- Run: nvim --headless -u nvim-config/init.lua --cmd 'set columns=120 lines=40' "+luafile tests/motions.lua"
local api = vim.api
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
dofile(root .. "/tests/clipboard.lua")
vim.g.snacks_animate = false

local txt = [==[
foo(bar, baz(1, 2), "str one") and (second, "two") end
local myHTTPServer = some_func(alpha, { x = 1, y = 2 }, 'single')
abc-def_ghi camelCaseWord 123 4567 snake_case_name HTTPRequest
call(a)(b)[c]{d} obj.method:other(arg1, arg2) `back` *star* _und_

nested(one(two(three), four), five) "a 'b' c" <div class="x">text <b>bold</b></div>
the quick brown fox jumps over the lazy dog, the end. foo foo foo
second line with the same words the fox (paren
multi line) and more
    indented line

last line with a|b|c and x=y=z
]==]
local lua = [==[
local M = {}

--- comment
function M.first(a, b)
  if a then
    for i = 1, 10 do
      print(i, b)
    end
  end
  return a
end

local function second(x)
  local t = { one = 1, two = { 3, 4 }, three = "s" }

  while x do
    x = x - 1
  end

  return t.one(x, t), second(1)
end

M.third = function(p1, p2)
  return p1
end

return M
]==]

-- text, line, column, keys, "mode cursor [v<visual start>] [#<sha256 of the changed text>] [yanked or deleted text]"
local cases = {
  { txt, 2, 14, "fo", "n 2:22" },
  { txt, 2, 14, "Fo", "n 2:1" },
  { txt, 2, 14, "te", "n 2:15" },
  { txt, 2, 14, "Te", "n 2:14" },
  { txt, 2, 14, "fo;;,", "n 3:22" },
  { txt, 2, 14, "fof2f", "n 4:25" },
  { txt, 2, 14, "3fo", "n 4:17" },
  { txt, 2, 14, "2te,", "n 2:15" },
  { txt, 2, 14, "dfo.", "n 2:14 #18073b58 me_func(alpha, { x = 1, y = 2 }, 'single" },
  { txt, 2, 14, "d2fe", "n 2:14 #f9809f1e rver = some" },
  { txt, 2, 14, "vte;d", "n 2:14 #2698c8d6 rver = som" },
  { txt, 2, 14, "t(;;", "n 4:6" },
  { txt, 2, 14, "cfeX<Esc>", "n 2:14 #8d0fece2 rve" },
  { txt, 2, 14, "fo$;", "n 3:22" },
  { txt, 2, 14, "fz", "n 7:37" },
  { txt, 2, 14, "qqfexq@q@q", "n 2:60 #656b1b46 e" },
  { txt, 2, 14, "stha", "n 8:14" },
  { txt, 2, 14, "dstha", "n 2:14 #ead2b52e rver = some_func(alpha, { x = 1, y = 2 }" },
  { txt, 2, 14, "sth<CR>", "n 4:23" },
  { txt, 2, 14, "s thd", "n 8:16" },
  { txt, 2, 14, "sthe quick", "n 2:14" },
  { txt, 2, 14, "yrfoxs$", "n 2:64" },
  { lua, 7, 10, "Sb", "v 7:16 v7:6" },
  { lua, 7, 10, "dSa", "n 7:6 #9615c47d print" },
  { lua, 7, 10, "S;;<CR>", "v 8:6 v6:4" },
  { lua, 7, 10, "yRrea", "n 1:0 local M = {}||--- comment|function M.fir" },
  { lua, 7, 10, "<C-Space><C-Space><C-Space><BS>", "v 7:16 v7:6" },
  { lua, 7, 10, "d<C-Space><C-Space><CR>", "n 7:5 #beebe1aa print(i, b)" },
  { txt, 3, 3, "/the<C-s>a", "n 4:29" },
  { txt, 3, 3, "/th<C-s><C-s><CR>", "n 4:23" },
  { txt, 1, 6, "via", "v 1:6 v1:4" },
  { txt, 1, 6, "vaa", "v 1:7 v1:4" },
  { txt, 1, 6, "viaia", "v 1:17 v1:9" },
  { txt, 1, 6, "dina", "n 1:9 #10617401 baz(1, 2)" },
  { txt, 1, 6, "d2ia", "n 1:9 #10617401 baz(1, 2)" },
  { txt, 1, 6, "vib", "v 1:28 v1:4" },
  { txt, 1, 6, "vab", "v 1:29 v1:3" },
  { txt, 1, 6, "vaq", "v 1:28 v1:20" },
  { txt, 1, 6, "vi\"", "v 1:27 v1:21" },
  { txt, 1, 6, "va)", "v 1:29 v1:3" },
  { txt, 1, 6, "vig", "v 12:29 v1:0" },
  { txt, 1, 6, "vie", "v 1:6 v1:4" },
  { txt, 1, 6, "cinbX<Esc>j0.", "n 2:31 #51f85c69 alpha, { x = 1, y = 2 }, 'single'" },
  { txt, 1, 6, "g]b", "n 1:29" },
  { txt, 1, 6, "2g]b", "n 1:49" },
  { txt, 1, 6, "va?bar<CR>two<CR>", "v 1:47 v1:4" },
  { txt, 1, 6, "vin_", "v 3:6 v2:26" },
  { txt, 2, 9, "die", "n 2:12 #711c9daf Server" },
  { txt, 2, 9, "dae", "n 2:12 #711c9daf Server" },
  { txt, 2, 9, "vid", "v 2:44 v2:44" },
  { txt, 2, 9, "viu", "v 2:63 v2:31" },
  { txt, 2, 9, "vaU", "v 2:64 v2:21" },
  { txt, 2, 9, "val(", "v 1:49 v1:35" },
  { txt, 2, 9, "g[q", "n 2:56" },
  { txt, 7, 30, "vit", "n 7:30" },
  { txt, 6, 60, "vit", "v 6:76 v6:61" },
  { txt, 6, 60, "vat", "v 6:82 v6:46" },
  { lua, 7, 10, "vif", "v 10:9 v5:2" },
  { lua, 7, 10, "vafaf", "v 21:2 v13:0" },
  { lua, 7, 10, "vio", "v 7:16 v7:6" },
  { lua, 7, 10, "vanf", "v 21:2 v13:0" },
  { lua, 7, 10, "vic", "n 7:10" },
  { lua, 7, 10, "dif..", "n 13:1 #f37a0e7a return p1" },
  { lua, 7, 10, "dVaf", "n 4:0 #7a6050e1 function M.first(a, b)|  if a then|    f" },
  { lua, 5, 6, "]f", "n 13:0" },
  { lua, 5, 6, "[f", "n 4:0" },
  { lua, 5, 6, "]F", "n 11:2" },
  { lua, 5, 6, "[F", "n 5:6" },
  { lua, 5, 6, "2]f", "n 23:10" },
  { lua, 5, 6, "]a", "n 7:12" },
  { lua, 5, 6, "[A", "n 4:20" },
  { lua, 5, 6, "v]f", "v 13:0 v5:6" },
  { lua, 5, 6, "d]a", "n 5:6 #fd32369e  then|    for i = 1, 10 do|      print(i" },
  { lua, 7, 10, "vii", "v 7:16 v7:6" },
  { lua, 7, 10, "vaiai", "v 8:6 v6:4" },
  { lua, 7, 10, "dai", "n 6:3 #af6835cf for i = 1, 10 do|      print(i, b)|    e" },
  { lua, 7, 10, "dii.", "n 6:3 #af6835cf for i = 1, 10 do|      |    end" },
  { lua, 7, 10, "[i", "n 7:6" },
  { lua, 7, 10, "]i]i", "n 8:4" },
  { lua, 7, 10, "y[i", "n 7:6 prin" },
  { lua, 7, 10, "Vai", "V 8:0 v6:0" },
  { txt, 9, 6, "vii", "v 10:16 v10:4" },
  { txt, 9, 6, "dai", "n 9:0 #9c5038ca multi line) and more|    indented line||" },
}

local function eq(want, got, what)
  assert(vim.deep_equal(want, got), ("%s: expected %s, got %s"):format(what, vim.inspect(want), vim.inspect(got)))
end

local function buffer(text, ft)
  vim.cmd("silent! %bwipeout! | enew!")
  api.nvim_buf_set_lines(0, 0, -1, false, vim.split(vim.trim(text), "\n"))
  vim.bo.filetype = ft or (text == lua and "lua" or "text")
  vim.bo.shiftwidth = 2
end

local function feed(keys)
  api.nvim_feedkeys(vim.keycode(keys), "xt", false)
end

local tests = {}

-- Runs in a child, because motions that read keys need real input
function tests.recorded()
  local child = vim.fn.jobstart({
    vim.v.progpath, "--embed", "--headless", "-n", "-i", "NONE", "--cmd", "set columns=120 lines=40",
    "--cmd", "luafile " .. root .. "/tests/clipboard.lua", "-u", root .. "/nvim-config/init.lua",
  }, { rpc = true })
  local function lua_in_child(code, ...)
    return vim.rpcrequest(child, "nvim_exec_lua", code, { ... })
  end
  local problems = {}
  for _, case in ipairs(cases) do
    local text, line, col, keys, want = unpack(case)
    local lines = vim.split(vim.trim(text), "\n")
    lua_in_child([[
      local lines, ft, line, col = ...
      vim.cmd("silent! %bwipeout! | enew!")
      vim.api.nvim_buf_set_lines(0, 0, -1, false, lines)
      vim.bo.filetype = ft
      vim.fn.setreg('"', "")
      vim.fn.setreg("/", "")
      vim.api.nvim_win_set_cursor(0, { line, col })
    ]], lines, text == lua and "lua" or "text", line, col)
    vim.rpcrequest(child, "nvim_input", keys)
    local got
    vim.wait(2000, function()
      if vim.rpcrequest(child, "nvim_get_mode").blocking then
        return false
      end
      local mode, pos, v, after, reg = unpack(lua_in_child([[
        return { vim.fn.mode(), vim.api.nvim_win_get_cursor(0), vim.fn.getpos("v"),
          vim.api.nvim_buf_get_lines(0, 0, -1, false), vim.fn.getreg('"') }
      ]]))
      got = ("%s %d:%d"):format(mode, pos[1], pos[2])
      if mode:lower() == "v" then
        got = got .. (" v%d:%d"):format(v[2], v[3] - 1)
      end
      if not vim.deep_equal(lines, after) then
        got = got .. " #" .. vim.fn.sha256(table.concat(after, "\n")):sub(1, 8)
      end
      reg = reg:gsub("\n", "|"):sub(1, 40)
      got = reg ~= "" and got .. " " .. reg or got
      return got == want
    end, 10)
    if got ~= want then
      problems[#problems + 1] = ("%d:%d %s\n  want %s\n  got  %s"):format(line, col, keys, want, got)
    end
    vim.rpcrequest(child, "nvim_input", "<Esc><Esc>")
    vim.wait(10)
  end
  vim.fn.jobstop(child)
  assert(#problems == 0, table.concat(problems, "\n"))
end

-- What the picker's `s` and <a-s> call
function tests.flash_jump()
  buffer(txt)
  local got
  api.nvim_feedkeys("j", "t", false)
  require("weld.flash").jump({
    pattern = "^",
    label = { after = { 0, 0 } },
    search = { mode = "search", exclude = { function(win) return win ~= api.nvim_get_current_win() end } },
    action = function(match)
      got = { match.label, type(match.pos[1]) }
    end,
  })
  eq({ "j", "number" }, got, "picker style jump")
end

function tests.missing_parser()
  buffer(txt)
  feed("dif")
  eq(vim.trim(txt), table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n"), "dif without a parser changes nothing")
end

function tests.wk_spec()
  local seen = {}
  for _, entry in ipairs(require("weld.textobjects").wk_spec()) do
    seen[entry.lhs] = entry
  end
  eq({ "function", { "o", "x" } }, { seen["if"].desc, seen["if"].mode }, "wk_spec")
end

function tests.scope_get()
  buffer(lua)
  api.nvim_win_set_cursor(0, { 7, 6 })
  local got
  require("weld.scope").get(function(scope)
    got = { scope.from, scope.to }
  end, { min_size = 5, max_size = 20, siblings = true })
  assert(vim.wait(1000, function() return got end), "scope.get did not call back")
  eq({ 4, 11 }, got, "scope for dim")
end

function tests.indent_guides()
  local indent = require("weld.indent")
  local function cell(line, col)
    vim.cmd("redraw")
    local pos = vim.fn.screenpos(0, line, 1)
    return vim.fn.screenstring(pos.row, pos.col + col), vim.fn.screenattr(pos.row, pos.col + col)
  end
  buffer(lua)
  api.nvim_win_set_cursor(0, { 7, 6 })
  api.nvim_exec_autocmds("CursorMoved", {})
  vim.wait(100)
  local guide, attr = cell(7, 0)
  local scope, scope_attr = cell(7, 4)
  eq({ "│", "│", true }, { guide, scope, attr ~= scope_attr }, "guide and highlighted scope")
  indent.set_enabled(false)
  eq({ " ", false }, { (cell(7, 0)), indent.is_enabled() }, "disabled")
  indent.set_enabled(true)
  eq("│", (cell(7, 0)), "enabled again")
end

function tests.indentexpr()
  buffer(lua)
  vim.cmd([[silent %s/^\s\+//]])
  feed("gg=G")
  eq(vim.trim(lua), table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n"), "gg=G")
end

function tests.folds()
  buffer(lua)
  eq({ "expr", "v:lua.vim.treesitter.foldexpr()" }, { vim.wo.foldmethod, vim.wo.foldexpr }, "treesitter folds")
  vim.lsp.start({
    name = "folds",
    cmd = function(dispatchers)
      return {
        request = function(method, _, cb)
          cb(nil, method == "initialize" and { capabilities = { foldingRangeProvider = true } } or nil)
          return true, 1
        end,
        notify = function() end,
        is_closing = function() return false end,
        terminate = function() dispatchers.on_exit(0, 0) end,
      }
    end,
  })
  assert(vim.wait(1000, function() return #vim.lsp.get_clients({ bufnr = 0, method = "textDocument/foldingRange" }) == 1 end))
  api.nvim_exec_autocmds("FileType", {})
  eq("v:lua.vim.lsp.foldexpr()", vim.wo.foldexpr, "LSP folds survive another FileType")
end

function tests.diff_mode()
  buffer(lua)
  vim.cmd("vnew")
  api.nvim_buf_set_lines(0, 0, -1, false, vim.split(vim.trim(lua):gsub("return a", "return b", 1), "\n"))
  vim.bo.filetype = "lua"
  vim.cmd("windo diffthis")
  api.nvim_win_set_cursor(0, { 1, 0 })
  feed("]c")
  eq(10, api.nvim_win_get_cursor(0)[1], "]c goes to the next change")
end

function tests.injected_alias()
  buffer("```js\nconst a = 1\n```", "markdown")
  local parser = vim.treesitter.get_parser(0)
  parser:parse(true)
  eq("javascript", parser:language_for_range({ 1, 0, 1, 1 }):lang(), "```js")
end

function tests.queries_are_bundled()
  for _, lang in ipairs({ "bash", "css", "go", "html", "json", "lua", "markdown", "python", "sql", "tsx", "typescript", "yaml" }) do
    for _, query in ipairs({ "highlights", "textobjects" }) do
      for _, file in ipairs(vim.treesitter.query.get_files(lang, query)) do
        assert(vim.startswith(file, root) or vim.startswith(file, vim.env.VIMRUNTIME), "query from elsewhere: " .. file)
      end
    end
    assert(#api.nvim_get_runtime_file("queries/" .. lang .. "/textobjects.scm", false) == 1, "no textobjects for " .. lang)
  end
end

function tests.bigfile()
  local file = vim.fn.tempname() .. ".lua"
  vim.fn.writefile({ ("local a = 1 "):rep(200000) }, file)
  vim.cmd("silent! %bwipeout! | edit " .. vim.fn.fnameescape(file))
  local active = vim.treesitter.highlighter.active[api.nvim_get_current_buf()]
  eq({ "bigfile", "manual", false }, { vim.bo.filetype, vim.wo.foldmethod, vim.b.completion }, "bigfile")
  assert(not active, "treesitter is off")
  assert(vim.wait(1000, function() return vim.bo.syntax == "lua" end), "plain syntax highlighting is on")
  vim.fn.delete(file)
end

local failed = 0
for name, fn in vim.spairs(tests) do
  local ok, err = xpcall(fn, debug.traceback)
  if not ok then
    failed = failed + 1
    io.stderr:write(("FAIL %s: %s\n"):format(name, err))
  end
end
if failed > 0 then
  vim.cmd("cquit 1")
end
print("WELD_MOTIONS_PASSED")
vim.cmd("qa!")
