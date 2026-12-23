-- `:Copilot` against a server of our own, in a child Neovim: buffers, models, accepting a line, version.
-- nvim --headless -u nvim-config/init.lua "+luafile tests/copilot.lua" +qa!
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local child = vim.fn.jobstart({
  vim.v.progpath, "--embed", "--headless", "-i", "NONE", "-n", "-u", vim.fn.fnamemodify("nvim-config/init.lua", ":p"),
}, { rpc = true, cwd = dir, env = { XDG_STATE_HOME = dir } })

local function lua(code, ...) return vim.rpcrequest(child, "nvim_exec_lua", code, { ... }) end
local function input(keys) vim.rpcrequest(child, "nvim_input", keys) end
local function wait(what, code)
  assert(vim.wait(5000, function() return lua("return " .. code) end, 20), "timed out: " .. what)
end
local function eq(got, want, what)
  assert(vim.deep_equal(got, want), ("%s:\n--- want\n%s\n--- got\n%s"):format(what, vim.inspect(want), vim.inspect(got)))
end
--- Run a command and return what it tells the user.
local function told(command)
  lua("_G.told = nil; vim.cmd(...)", command)
  wait("message of " .. command, "_G.told ~= nil")
  return lua("return _G.told")
end
local attached = "#vim.lsp.get_clients({ name = 'copilot', bufnr = 0 }) > 0"
local shown = "#vim.api.nvim_buf_get_extmarks(0, vim.api.nvim_create_namespace('nvim.lsp.inline_completion'), 0, -1, {}) > 0"
local function island_hl()
  local hl = lua([[
    local rendered = require("weld.statusline").render()
    return rendered:match("%%#WeldIsland(%a+)#\u{f4b8}") or ""
  ]])
  return hl ~= "" and hl or nil
end

local function run()
  lua([[
    _G.sent, _G.started = {}, 0
    vim.notify = function(message) _G.told = message end
    vim.ui.select = function(items, opts, done)
      _G.offered = vim.tbl_map(opts.format_item, items)
      done(items[2])
    end
    vim.lsp.config("copilot", { cmd = function(dispatchers)
      _G.started = _G.started + 1
      _G.dispatchers = dispatchers
      local closing, id = false, 0
      local answers = {
        initialize = { capabilities = { inlineCompletionProvider = true, textDocumentSync = 1 } },
        checkStatus = { status = "OK", user = "tester" },
        ["copilot/models"] = {
          { id = "z", modelName = "Zeta", scopes = { "completion" }, preview = true },
          { id = "a", modelName = "Alpha", scopes = { "completion" } },
          { id = "chat", modelName = "Chat", scopes = { "chat-panel" } },
          { id = "m", modelName = "Main", scopes = { "completion" }, default = true },
        },
      }
      return {
        request = function(method, params, callback)
          id = id + 1
          local answer = answers[method]
          if method == "textDocument/inlineCompletion" then
            local start = { line = params.position.line, character = 0 }
            answer = { items = { { insertText = "one()\n  two()\nthree()", range = { start = start, ["end"] = params.position } } } }
          end
          if method == "getPanelCompletions" then
            answer = { solutionCountTarget = 2 }
            for i, text in ipairs({ "one()", "  two()\n  three()" }) do
              vim.schedule(function()
                dispatchers.notification("PanelSolution", {
                  panelId = params.panelId, solutionId = "s" .. i, score = i, displayText = text, completionText = text,
                  range = { start = { line = params.position.line, character = 0 }, ["end"] = params.position },
                })
                if i == 2 then dispatchers.notification("PanelSolutionsDone", { panelId = params.panelId, status = "OK" }) end
              end)
            end
          end
          vim.schedule(function() callback(nil, answer) end)
          return true, id
        end,
        notify = function(method, params)
          table.insert(_G.sent, { method, params })
          if method == "exit" then
            closing = true
            vim.schedule(function() dispatchers.on_exit(0, 0) end)
          end
          return true
        end,
        is_closing = function() return closing end,
        terminate = function() closing = true end,
      }
    end })
    require("weld.copilot").installed = function() return true end
    vim.cmd.edit("a.txt")
  ]])

  -- Off: only a forced attach starts it, and for this buffer alone.
  eq(island_hl(), nil, "island hides icon while off")
  eq(told("Copilot"), "Status:\nOffline", "status while off")
  eq(told("Copilot attach"), "should_attach config\nto force attach, run ':Copilot! attach'", "attach while off")
  eq(lua("return _G.started"), 0, "not started")
  lua("vim.cmd('Copilot! attach')")
  wait("forced attach", attached)
  eq(island_hl(), "Special", "island shows icon on force-attached buffer")
  eq(told("Copilot status"), "Status:\nOnline\nBuffer status: force attached", "status of a forced buffer")
  lua("vim.cmd.edit('b.txt')")
  vim.wait(200)
  assert(not lua("return " .. attached), "other buffers stay detached")
  eq(island_hl(), nil, "island hides icon on unattached buffer")
  lua("vim.cmd('Copilot enable')")
  wait("attached when on", attached)
  eq(island_hl(), "Special", "island shows icon when enabled")
  eq(told("Copilot status"), "Status:\nOnline\nBuffer status: attached", "status while on")

  -- Server status notifications drive the icon's tone in the island.
  lua("_G.dispatchers.notification('statusNotification', { status = 'InProgress', busy = true, kind = 'Normal', message = '' })")
  wait("pending status", "require('weld.copilot').status(0) == 'pending'")
  eq(island_hl(), "Warn", "island warns while busy")
  lua("_G.dispatchers.notification('didChangeStatus', { busy = false, kind = 'Warning' })")
  wait("error status", "require('weld.copilot').status(0) == 'error'")
  eq(island_hl(), "Error", "island flags errors")
  lua("_G.dispatchers.notification('didChangeStatus', { busy = false, kind = 'Normal' })")
  wait("ok status", "require('weld.copilot').status(0) == 'ok'")
  eq(island_hl(), "Special", "island returns to ok")

  -- A buffer detached by hand stays so when it is loaded again.
  lua("vim.cmd('Copilot detach')")
  assert(not lua("return " .. attached), "detached")
  eq(island_hl(), nil, "island hides icon on detached buffer")
  lua("vim.cmd('silent edit')")
  vim.wait(200)
  assert(not lua("return " .. attached), "still detached")
  eq(told("Copilot status"), "Status:\nOnline\nBuffer status: manually detached", "status of a detached buffer")
  lua("vim.cmd('Copilot toggle')")
  wait("attached again", attached)
  eq(island_hl(), "Special", "island shows icon after re-attach")

  -- Models, kept for the next start.
  eq(told("Copilot model"), "No model configured (using server default)", "model at first")
  eq(told("Copilot model list"), "Available completion models:\n  Zeta [z] (preview)\n  Alpha [a]\n  Main [m] (default)", "models")
  eq(told("Copilot model select"), "Copilot model set to: Alpha", "chosen model")
  eq(lua("return _G.offered"), { "Main (default)", "Alpha", "Zeta (preview)" }, "order of the models")
  eq(told("Copilot model set z"), "Copilot model set to: z", "model by id")
  eq(told("Copilot model get"), "Current model: z", "current model")
  local last = [[vim.iter(_G.sent):filter(function(s) return s[1] == "workspace/didChangeConfiguration" end):last()[2].settings]]
  eq(lua("return " .. last .. ".github.copilot.selectedCompletionModel"), "z", "the server knows")
  eq(lua("return " .. last .. ".telemetry.telemetryLevel"), "off", "other settings stay")
  lua("_G.sent = {}; vim.cmd('Copilot disable')")
  wait("stopped", "#vim.lsp.get_clients({ name = 'copilot' }) == 0")
  eq(island_hl(), nil, "island hides icon after disable")
  lua("vim.cmd('Copilot enable')")
  wait("attached after a restart", attached)
  eq(lua("return " .. last .. ".github.copilot.selectedCompletionModel"), "z", "model after a restart")

  -- Suggestions.
  input("ion")
  wait("suggestion", shown)
  input("<Cmd>Copilot suggestion accept_line<CR>")
  wait("first line", "vim.api.nvim_buf_line_count(0) == 2")
  eq(lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "one()", "  " }, "up to the next line's text")
  input("<Cmd>Copilot suggestion accept_line<CR>")
  wait("second line", "vim.api.nvim_buf_line_count(0) == 3")
  input("<Cmd>Copilot suggestion accept_line<CR>")
  wait("last line", "vim.api.nvim_get_current_line() == 'three()'")
  eq(lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "one()", "  two()", "three()" }, "whole suggestion")
  input("<CR>x")
  wait("another suggestion", shown)
  input("<Cmd>Copilot suggestion<CR>")
  wait("none by itself", "not (" .. shown .. ")")
  input("y")
  vim.wait(300)
  assert(not lua("return " .. shown), "none after typing")
  input("<Cmd>Copilot suggestion next<CR>")
  wait("asked for", shown)
  input("<Esc>")

  -- Suggestions still show while the completion menu is open, and <Tab> accepts them and closes the menu.
  lua("vim.b.copilot_suggestion_auto_trigger = true; vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'alpha_word', '' }); vim.api.nvim_win_set_cursor(0, { 2, 0 })")
  input("ialp")
  wait("completion menu open", "require('weld.completion').is_open()")
  wait("suggestion alongside completion menu", shown)
  input("<Tab>")
  wait("accepted copilot via Tab", "vim.api.nvim_buf_line_count(0) == 4")
  wait("completion menu closed after Tab", "not require('weld.completion').is_open()")
  input("<Esc>")

  eq(told("Copilot workspace add " .. dir), "added workspace folder: " .. dir .. "/", "workspace")
  eq(lua("return _G.sent[#_G.sent][1]"), "workspace/didChangeWorkspaceFolders", "workspace sent")
  eq(told("Copilot auth info"), "Authenticated as GitHub user: tester (status: OK)", "account")
  local version = told("Copilot version")
  assert(version:find("^Neovim %d") and version:find("\nweld %x+\n") and not version:find("not running"), version)
  eq(lua("return vim.fn.getcompletion('Copilot ', 'cmdline')"), {
    "attach", "auth", "detach", "disable", "enable", "model", "panel", "status", "suggestion", "toggle", "version", "workspace",
  }, "names")
  -- The panel: a header, then the solutions; <CR> takes the one at the cursor.
  input("<Esc>")
  lua("vim.cmd('silent %delete _'); require('weld.copilot.panel').open()")
  wait("solutions", "vim.api.nvim_buf_line_count(0) == 11")
  eq(lua([[return vim.api.nvim_buf_get_lines(0, 8, -1, false)]]), { "two()", "three()", "" }, "second solution, without its indent")
  input("]]]]<CR>")
  wait("solution taken", "#vim.api.nvim_list_wins() == 1")
  eq(lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "  two()", "  three()" }, "the second solution")
  eq(lua("return vim.v.errmsg"), "", "no errors")
end

local ok, err = pcall(run)
pcall(vim.fn.jobstop, child)
vim.fn.delete(dir, "rf")
if not ok then
  io.stderr:write("COPILOT_TEST_FAILED: " .. tostring(err) .. "\n")
  vim.cmd("cquit 1")
end
print("COPILOT_TEST_PASSED")
