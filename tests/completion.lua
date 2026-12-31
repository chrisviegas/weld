-- Typing end to end: completion, snippets, pairs, tags, comments, `jj` and Copilot's keys, driven through a child Neovim.
-- nvim --headless -u nvim-config/init.lua "+luafile tests/completion.lua" +qa!
local clipboard = [[
  local kept = {}
  local function copy(lines, kind) kept = { lines, kind } end
  local function paste() return kept end
  vim.g.clipboard = { name = "test", copy = { ["+"] = copy, ["*"] = copy }, paste = { ["+"] = paste, ["*"] = paste } }
]]
load(clipboard)()

local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local child = vim.fn.jobstart({
  vim.v.progpath, "--embed", "--headless", "-i", "NONE", "-n",
  "--cmd", "lua " .. clipboard:gsub("\n%s*", " "), "-u", vim.fn.fnamemodify("nvim-config/init.lua", ":p"),
}, { rpc = true, cwd = dir, env = { XDG_STATE_HOME = dir } })

local function lua(code, ...) return vim.rpcrequest(child, "nvim_exec_lua", code, { ... }) end
--- Returns once the child handled the keys, not just queued them: it serves the second request only after its input.
local function press(keys)
  vim.rpcrequest(child, "nvim_input", keys)
  lua("return true")
end
local function wait(what, code)
  assert(vim.wait(5000, function() return lua("return " .. code) end, 20), "timed out: " .. what)
end
local function lines() return table.concat(lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), "\n") end

--- Fresh buffer with `text`, then keys; "{menu}", "{closed}", "{wait}" synchronize with what is asynchronous.
local function typing(ft, text, keys)
  press("<Esc><Esc>")
  wait("normal mode", "vim.api.nvim_get_mode().mode == 'n'")
  lua([[
    local ft, text = ...
    vim.cmd("enew!")
    vim.bo.filetype = ft
    vim.bo.shiftwidth, vim.bo.expandtab = 2, true
    vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.split(text, "\n"))
    if ft == "lua" then
      vim.lsp.start({ name = "fake", cmd = _G.fake_server, root_dir = vim.fn.getcwd() })
      vim.wait(1000, function() return #vim.lsp.get_clients({ bufnr = 0, name = "fake" }) > 0 end)
    end
    vim.cmd("normal! G$")
  ]], ft, text)
  for part, sync in (keys .. "{end}"):gmatch("(.-){(%l+)}") do
    if part ~= "" then press((part:gsub("\\{", "{"))) end
    if sync == "menu" then wait("menu for " .. keys, "require('weld.completion').is_open()") end
    if sync == "closed" then wait("closed menu for " .. keys, "not require('weld.completion').is_open()") end
    vim.wait(sync == "wait" and 400 or 60)
  end
  return lines()
end

local function eq(got, want, what)
  assert(got == want, ("%s:\n--- want\n%s\n--- got\n%s"):format(what, want, got))
end

local function run()
  -- The menu waits for every server of the buffer, two seconds at most, and then opens without the late ones. Only the
  -- fake server may be asked: how soon lua_ls answers depends on how busy the machine is.
  lua([[vim.lsp.enable("lua_ls", false)]])
  lua([[
    local function edit(line, from, to, text)
      return { newText = text, range = { start = { line = line, character = from }, ["end"] = { line = line, character = to } } }
    end
    _G.fake_server = function()
      local closing = false
      local function answer(method, params)
        if method == "initialize" then
          return { capabilities = { positionEncoding = "utf-8", completionProvider = { triggerCharacters = { "." }, resolveProvider = true } } }
        elseif method == "textDocument/completion" then
          return { isIncomplete = false, items = {
            { label = "compute", kind = 3, sortText = "a" },
            { label = "computed", kind = 6, sortText = "b" },
            { label = "commit", kind = 6, sortText = "c" },
            { label = "comsnip", kind = 3, sortText = "d", insertTextFormat = 2, insertText = "comsnip(${1:one}, ${2:two})" },
          } }
        elseif method == "completionItem/resolve" then
          if params.label == "commit" then params.additionalTextEdits = { edit(0, 0, 0, "local commit = 1\n") } end
          params.documentation = "docs of " .. params.label
          if params.label:match("^compute") then
            params.documentation = { kind = "markdown", value = "docs of compute\n\n\n\nmore\n---\n```lua\nlocal a\n\n\n```" }
          end
          return params
        end
      end
      local id = 0
      return {
        request = function(method, params, callback)
          id = id + 1
          vim.schedule(function() callback(nil, answer(method, params)) end)
          return true, id
        end,
        notify = function(method) if method == "exit" then closing = true end return true end,
        is_closing = function() return closing end,
        terminate = function() closing = true end,
      }
    end
  ]])

  -- First item preselected without touching the text; accepting adds the call brackets.
  eq(typing("lua", "", "icomp{menu}"), "comp", "typing only")
  eq(typing("lua", "", "icomp{menu}<CR>{closed}1"), "compute(1)", "<CR> accepts the preselected function")
  eq(typing("lua", "", "icomp{menu}<C-n>{wait}"), "computed", "<C-n> previews")
  eq(typing("lua", "", "icomp{menu}<C-n>{wait}<C-e>{closed}"), "comp", "<C-e> restores")
  eq(typing("lua", "", "icomp{menu}<C-n>{wait}<C-y>{closed}"), "computed", "<C-y> accepts the selected item")
  eq(typing("lua", "x = 1", "ocommi{menu}<CR>{wait}"), "local commit = 1\nx = 1\ncommit", "edits added by resolve")
  eq(typing("lua", "", "icomsn{menu}<CR>{wait}1<Tab>{wait}2<S-Tab>{wait}3"), "comsnip(3, 2)", "snippet stops")
  eq(typing("lua", "", "icomputed{menu}<CR>{closed}<Esc>o<Esc>u{wait}"), "computed", "one undo step")
  eq(typing("text", "", "icomputed_name<CR>compu{menu}<CR>{wait}"), "computed_name\ncomputed_name", "buffer words")

  -- One-line scratch inputs (including those with a winbar title) stay out of completion.
  press("<Esc><Esc>")
  wait("normal mode", "vim.api.nvim_get_mode().mode == 'n'")
  lua([[
    local buf = vim.api.nvim_create_buf(false, true)
    local win = vim.api.nvim_open_win(buf, true, { relative = "editor", row = 2, col = 2, width = 30, height = 2, style = "minimal" })
    vim.wo[win].winbar = "Are you sure?"
    _G.prompt_win = win
    vim.cmd("startinsert!")
  ]])
  press("y")
  vim.wait(400)
  assert(not lua("return require('weld.completion').is_open()"), "no completion in one-line scratch popup with winbar")
  eq(lines(), "y", "prompt text untouched")
  press("<Esc>")
  wait("normal mode", "vim.api.nvim_get_mode().mode == 'n'")
  lua("vim.api.nvim_win_close(_G.prompt_win, true)")

  typing("lua", "", "icomp{menu}")
  wait("documentation", [[vim.iter(vim.api.nvim_list_wins()):any(function(win)
    local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, -1, false)
    return vim.iter(lines):any(function(line) return line:match("^docs of") ~= nil end)
  end)]])
  -- Blank lines one at a time, a line for a rule (as text it makes a heading of the line above), no row for a fence.
  eq(lua([[
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local buf = vim.api.nvim_win_get_buf(win)
      local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      if (lines[1] or ""):match("^docs of") then
        local ruled, hidden = {}, {}
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
          if mark[4].virt_text then table.insert(ruled, mark[2]) end
          if mark[4].conceal_lines then table.insert(hidden, mark[2]) end
        end
        return vim.inspect({ lines, ruled, hidden, vim.api.nvim_win_get_height(win) }, { newline = "", indent = "" })
      end
    end
  ]]), vim.inspect({
    { "docs of compute", "", "more", "", "```lua", "local a", "", "", "```" }, { 3 }, { 4, 8 }, 7,
  }, { newline = "", indent = "" }), "documentation")

  -- Command line: nothing preselected, <Tab> inserts, options and Lua fields keep their prefix.
  typing("text", "", ":set numberw{menu}")
  eq(lua("return vim.fn.getcmdline()"), "set numberw", "command line is left alone")
  press("<Tab>")
  wait("command line completion", "vim.fn.getcmdline() == 'set numberwidth'")
  typing("text", "", ":lua vim.api.nvim_buf_set_l{menu}<Tab>")
  wait("Lua completion", "vim.fn.getcmdline() == 'lua vim.api.nvim_buf_set_lines'")

  -- Pairs, tags, comments.
  eq(typing("lua", "", "if(\\{<CR>a"), "f({\n  a\n})", "pairs and newline")
  eq(typing("lua", "", "i(<BS>x"), "x", "pair deleted together")
  eq(typing("html", "", "i<lt>div class=\"a\">{wait}x"), '<div class="a">x</div>', "closing tag")
  eq(typing("html", "<div>x</div>", "0lciwmain<Esc>{wait}"), "<main>x</main>", "renamed tag")
  eq(typing("typescriptreact", "const a = <b>\n  x\n</b>", "ggjgcc{wait}"), "const a = <b>\n  {/* x */}\n</b>", "comment inside JSX")

  -- jj: insert mode only, takes the first `j` back along with 'modified'; a pause or another key breaks it.
  lua("vim.o.timeoutlen = 300")
  typing("text", "ab", "")
  lua("vim.bo.modified = false")
  press("Ajj")
  wait("jj leaves insert mode", "vim.api.nvim_get_mode().mode == 'n'")
  eq(lines(), "ab", "jj leaves no text")
  assert(not lua("return vim.bo.modified"), "jj restores 'modified'")
  eq(typing("text", "", "ij{wait}j"), "jj", "slow jj is text")
  eq(typing("text", "", "ijkj"), "jkj", "j k j is text")

  -- Copilot stays off and leaves <Tab> alone; its panel key is always there.
  eq(typing("text", "", "i<Tab>x"), "  x", "<Tab> without Copilot")
  assert(lua("return vim.fn.maparg('<C-CR>', 'i') ~= ''"), "panel key")
  assert(lua("return #vim.lsp.get_clients({ name = 'copilot' })") == 0, "Copilot must stay off")
  eq(lua("return vim.v.errmsg"), "", "no errors")
end

local ok, err = pcall(run)
pcall(vim.fn.jobstop, child)
vim.fn.delete(dir, "rf")
if not ok then
  io.stderr:write("COMPLETION_TEST_FAILED: " .. tostring(err) .. "\n")
  vim.cmd("cquit 1")
end
print("COMPLETION_TEST_PASSED")
