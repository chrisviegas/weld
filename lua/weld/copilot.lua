-- Derived from copilot.lua (MIT, Zach Birenbaum)
-- GitHub Copilot over Neovim's native `vim.lsp.inline_completion`, configured like
-- `~/.config/nvim/lua/plugins/copilot.lua`: OFF on every start, no request until `<leader>ac`.

local M = {}

function M.binary()
  local cfg = vim.lsp.config["copilot"]
  if cfg and type(cfg.cmd) == "table" and type(cfg.cmd[1]) == "string" then
    return cfg.cmd[1]
  end
  return "copilot-language-server"
end

function M.is_enabled()
  return vim.g.copilot_on == true
end

-- The native engine (`vim.lsp.inline_completion`) shows, requests and applies suggestions; these
-- helpers give it copilot.lua's behaviour where the two differ.
local DEBOUNCE = 75

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "weld" })
end

local function completion_open()
  -- Only hide during Neovim's native pum (like copilot.lua + blink.cmp); weld.completion sits below the line.
  return vim.fn.pumvisible() == 1
end

local statuses = {} ---@type table<integer, "ok" | "pending" | "error">

local function redraw_status()
  vim.schedule(function()
    pcall(vim.api.nvim__redraw, { statusline = true })
  end)
end

--- Update cached status from `didChangeStatus` / `statusNotification` LSP notifications.
function M.on_status(err, res, ctx)
  if err or type(res) ~= "table" or not ctx or not ctx.client_id then return end
  local state
  if (res.kind and res.kind ~= "Normal") or res.status == "Warning" or res.status == "Error" then
    state = "error"
  elseif res.busy or res.status == "InProgress" then
    state = "pending"
  else
    state = "ok"
  end
  if statuses[ctx.client_id] ~= state then
    statuses[ctx.client_id] = state
    redraw_status()
  end
end

--- Status of Copilot for `buf` (default current): "ok", "pending", "error", or nil when off/detached.
function M.status(buf)
  buf = buf or 0
  local clients = vim.lsp.get_clients({ name = "copilot", bufnr = buf })
  if #clients > 0 then
    return statuses[clients[1].id] or "ok"
  end
  if M.is_enabled()
    and vim.api.nvim_buf_is_valid(buf)
    and vim.b[buf].copilot_buffer ~= "detached"
    and vim.bo[buf].buflisted
    and vim.bo[buf].buftype == ""
  then
    return "pending"
  end
  return nil
end

local function completor()
  local ok, capability = pcall(require, "vim.lsp._capability") -- private: `<Tab>` must work without it
  return ok and vim.tbl_get(capability, "all", "inline_completion", "active", vim.api.nvim_get_current_buf()) or nil
end

--- Fit the current suggestion to what was typed since it arrived, dropping it when it no longer
--- continues the line. `tail` is how much text after the suggestion start it does not replace.
local function sync(self)
  local item = self.current
  if not item then return false end
  if type(item.insert_text) ~= "string" or not item.range then return true end
  local srow, scol, erow, ecol = item.range:to_extmark()
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local line = vim.api.nvim_get_current_line()
  local typed = line:sub(scol + 1, col)
  item.typed = item.typed or typed
  item.tail = item.tail or (self.line_len or #line) - ecol
  if srow ~= row - 1 or col < scol
    or (typed ~= item.typed and not vim.startswith(item.insert_text, typed))
  then
    self:hide()
    self.current = nil
    return false
  end
  if erow == srow and #line - item.tail ~= ecol then
    item.range = vim.range.lsp(self.bufnr, {
      start = { line = srow, character = scol },
      ["end"] = { line = srow, character = math.max(col, #line - item.tail) },
    }, "utf-8")
  end
  return true
end

local function patch_engine()
  require("weld.hl").set("Copilot", { Suggestion = "Comment", Annotation = "Comment" })
  require("vim.lsp.inline_completion")
  local engine = require("vim.lsp._capability").all.inline_completion
  local handler, show = engine.handler, engine.show

  -- Inline text pushes what follows (diagnostics, the rest of the line) aside instead of covering it.
  function engine:show(hint)
    show(self, hint)
    local ns = vim.api.nvim_create_namespace("nvim.lsp.inline_completion")
    local id, row, col, mark = unpack(vim.api.nvim_buf_get_extmarks(self.bufnr, ns, 0, -1, { details = true })[1] or {})
    local text = id and mark.virt_text[1][1]
    if not text or text:find("%c") then return end
    if not mark.virt_lines or #mark.virt_lines == 0 then
      -- The end of the suggestion may already be there, like a closing bracket.
      local after = vim.api.nvim_buf_get_lines(self.bufnr, row, row + 1, false)[1]:sub(col + 1)
      while after ~= "" and text:sub(-1) == after:sub(-1) do text, after = text:sub(1, -2), after:sub(1, -2) end
      mark.virt_text[1][1] = text
    end
    for _, line in ipairs({ mark.virt_text, unpack(mark.virt_lines or {}) }) do
      for _, chunk in ipairs(line) do
        chunk[2] = chunk[2] == "ComplHintMore" and "CopilotAnnotation" or "CopilotSuggestion"
      end
    end
    vim.api.nvim_buf_set_extmark(self.bufnr, ns, row, col, {
      id = id, virt_text = mark.virt_text, virt_lines = mark.virt_lines, virt_text_pos = "inline", hl_mode = "combine",
    })
  end

  -- Same as the native one plus the indentation settings, which the server otherwise takes as 4 spaces.
  function engine:request(kind)
    if vim.api.nvim_get_current_buf() ~= self.bufnr then return end
    for client_id in pairs(self.client_state) do
      local client = assert(vim.lsp.get_client_by_id(client_id))
      local params = vim.lsp.util.make_position_params(0, client.offset_encoding)
      params.context = { triggerKind = kind }
      params.formattingOptions = { tabSize = vim.fn.shiftwidth(), insertSpaces = vim.bo.expandtab }
      client:request("textDocument/inlineCompletion", params, function(...) self:handler(...) end, self.bufnr)
    end
  end

  function engine:automatic_request()
    if self.skip_move then
      self.skip_move = nil
      return
    end
    self.cycle = nil
    if completion_open() or vim.b[self.bufnr].copilot_suggestion_auto_trigger == false then return self:abort() end
    if sync(self) then self:show() end
    self:reset_timer()
    self.timer = vim.defer_fn(function()
      self:request(vim.lsp.protocol.InlineCompletionTriggerKind.Automatic)
    end, DEBOUNCE)
  end

  function engine:handler(err, result, ctx)
    local count = self.cycle
    local state = self.client_state[ctx.client_id]
    if not state or vim.api.nvim_get_current_buf() ~= self.bufnr or completion_open()
      or ctx.version ~= vim.lsp.util.buf_versions[self.bufnr]
    then
      return
    end
    self.line_len = #vim.api.nvim_get_current_line()
    if not count or not self.current or not state.items then
      handler(self, err, result, ctx)
      if sync(self) then self:show() end
      return
    end
    -- Answer to a cycling request: add what is new, then move.
    self.cycle = nil
    local seen = {}
    for _, item in ipairs(state.items) do seen[item.insertText] = true end
    for _, item in ipairs(result and (result.items or result) or {}) do
      if not seen[item.insertText] then
        seen[item.insertText] = true
        table.insert(state.items, item)
      end
    end
    state.items.cycled = true
    M.cycle(count)
  end
end

--- Move between suggestions; the first move asks the server for the alternatives.
function M.cycle(count)
  local self = completor()
  if not self then return end
  local item = self.current
  if not item or item.partial then
    self:abort()
    self.cycle = nil
    return self:request(vim.lsp.protocol.InlineCompletionTriggerKind.Automatic)
  end
  local _, state = next(self.client_state)
  if not state.items.cycled then
    self.cycle = count
    self:request(vim.lsp.protocol.InlineCompletionTriggerKind.Invoked)
    return self:show(" (1/…)")
  end
  local total = self:count_items()
  local index = (item._index - 1 + count) % total + 1
  self:select(index)
  if sync(self) then
    self.current.hint = (" (%d/%d)"):format(index, total)
    self:show(self.current.hint)
  end
end

--- Accept the visible suggestion. Returns false when there is none.
function M.accept()
  local self = completor()
  if not self or not sync(self) then return false end
  self.skip_move = true
  return vim.lsp.inline_completion.get({
    on_accept = function(item)
      vim.cmd("let &undolevels = &undolevels") -- undo breakpoint
      return item
    end,
  })
end

--- Accept the suggestion up to where `finish(rest)` says its first part ends, or all of it.
local function accept_part(finish)
  local self = completor()
  if not self or not sync(self) then return false end
  local item = self.current
  if type(item.insert_text) ~= "string" or not item.range then return M.accept() end
  local _, scol = item.range:to_extmark()
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local rest = item.insert_text:sub(col - scol + 1)
  local last = finish(rest)
  if not last or last >= #rest then return M.accept() end
  vim.schedule(function()
    if self.current ~= item or vim.api.nvim_get_current_buf() ~= self.bufnr then return end
    vim.cmd("let &undolevels = &undolevels")
    local lines = vim.split(rest:sub(1, last), "\n", { plain = true })
    self.skip_move = true
    vim.api.nvim_buf_set_text(0, row - 1, col, row - 1, col, lines)
    row, col = row + #lines - 1, (#lines == 1 and col or 0) + #lines[#lines]
    vim.api.nvim_win_set_cursor(0, { row, col })
    if #lines > 1 then
      scol = 0
      item.insert_text = lines[#lines] .. rest:sub(last + 1)
    end
    item.partial, item.typed = true, nil
    item.range = vim.range.lsp(self.bufnr, {
      start = { line = row - 1, character = scol },
      ["end"] = { line = row - 1, character = math.max(col, #vim.api.nvim_get_current_line() - item.tail) },
    }, "utf-8")
    self:reset_timer()
    self:show(item.hint)
  end)
  return true
end

function M.accept_word()
  return accept_part(function(rest) return select(2, rest:find("%s*%p*[^%s%p]*%s*")) end)
end

function M.accept_line()
  return accept_part(function(rest)
    return select(2, rest:find(vim.startswith(rest, "\n") and "\n%s*[^\n]*\n%s*" or "\n%s*"))
  end)
end

--- Whether suggestions show up by themselves in this buffer.
function M.toggle_auto_trigger()
  local on = vim.b.copilot_suggestion_auto_trigger == false
  vim.b.copilot_suggestion_auto_trigger = on
  local self = completor()
  if not self then return end
  if on then self:automatic_request() else self:abort() end
end

function M.dismiss()
  local self = completor()
  if not self or not self.current then return false end
  self:abort()
  return true
end

function M.installed()
  local bin = M.binary()
  if vim.fn.executable(bin) == 1 then return true end
  notify("Copilot binary not found (`" .. bin .. "`). Install with `npm i -g @github/copilot-language-server`.", vim.log.levels.WARN)
  return false
end

function M.enable()
  if not M.installed() then return false end

  vim.g.copilot_on = true
  vim.lsp.enable("copilot", true)
  vim.lsp.inline_completion.enable(true)
  redraw_status()
  return true
end

function M.clear_commands(buf)
  for _, name in ipairs({ "LspCopilotSignIn", "LspCopilotSignOut" }) do
    pcall(vim.api.nvim_buf_del_user_command, buf, name)
  end
end

function M.disable()
  vim.g.copilot_on = false
  statuses = {}
  vim.lsp.inline_completion.enable(false)
  local clients = vim.lsp.get_clients({ name = "copilot" })
  for _, client in ipairs(clients) do
    for buf in pairs(client.attached_buffers or {}) do M.clear_commands(buf) end
  end
  -- Neovim 0.12 also stops clients when disabling their configuration.
  vim.lsp.enable("copilot", false)
  for _, client in ipairs(clients) do
    if not client.is_stopped or not client:is_stopped() then client:stop() end
  end
  redraw_status()
  return true
end

local KEYS = {
  { "<C-Right>", M.accept_word, "accept suggestion (word)" },
  { "<C-]>", M.dismiss, "dismiss suggestion" },
  { "<M-]>", function() M.cycle(1) return true end, "next suggestion" },
  { "<M-[>", function() M.cycle(-1) return true end, "prev suggestion" },
}

-- Buffers ------------------------------------------------------------------------------------
-- b:copilot_buffer is what `:Copilot attach` and `detach` asked for: "forced", "detached" or nothing.

--- The client of this buffer, or else any.
local function client()
  return vim.lsp.get_clients({ name = "copilot", bufnr = 0 })[1] or vim.lsp.get_clients({ name = "copilot" })[1]
end

local function is_attached()
  return #vim.lsp.get_clients({ name = "copilot", bufnr = 0 }) > 0
end

--- Attach this buffer. With `:Copilot!` also while Copilot is off, and to buffers that are not files.
function M.attach(opts)
  if is_attached() then return end
  local file = vim.bo.buflisted and vim.bo.buftype == ""
  if not opts.bang and not (M.is_enabled() and file) then
    return notify("should_attach config\nto force attach, run ':Copilot! attach'")
  end
  if not M.installed() then return end
  vim.b.copilot_buffer = opts.bang and "forced" or nil
  if not M.is_enabled() then vim.lsp.inline_completion.enable(true, { bufnr = 0 }) end
  local config = vim.deepcopy(vim.lsp.config["copilot"])
  config.root_dir = vim.fs.root(0, config.root_markers)
  vim.lsp.start(config, { bufnr = 0 })
  redraw_status()
end

function M.detach()
  for _, c in ipairs(vim.lsp.get_clients({ name = "copilot", bufnr = 0 })) do
    vim.lsp.buf_detach_client(0, c.id)
    vim.b.copilot_buffer = "detached"
  end
  redraw_status()
end

-- Commands -----------------------------------------------------------------------------------

local function status()
  local c = client()
  if not c then return notify("Status:\n" .. (M.is_enabled() and "Not Started" or "Offline")) end
  local asked = vim.b.copilot_buffer
  local buffer = is_attached() and (asked == "forced" and "force attached" or "attached")
    or asked == "detached" and "manually detached"
    or "not attached based on should_attach config"
  c:request("checkStatus", vim.empty_dict(), function(err, result)
    notify("Status:\nOnline\n" .. (err and err.message
      or not result.user and "Not authenticated. Run ':Copilot auth'"
      or result.status == "NoTelemetryConsent" and "Telemetry terms not accepted"
      or result.status == "NotAuthorized" and "Not authorized"
      or "Buffer status: " .. buffer))
  end)
end

local function auth_info()
  local c = client()
  if not c then return notify("Copilot is not running", vim.log.levels.WARN) end
  c:request("checkStatus", vim.empty_dict(), function(err, result)
    if err then
      notify("failed to retrieve authentication status: " .. err.message, vim.log.levels.ERROR)
    elseif result.user then
      notify(("Authenticated as GitHub user: %s (status: %s)"):format(result.user, result.status))
    else
      notify(("not authenticated (status: %s), make sure to sign in first"):format(result.status), vim.log.levels.ERROR)
    end
  end)
end

local function version()
  local bin, root = M.binary(), vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))))
  local function output(cmd)
    local ok, proc = pcall(vim.system, cmd, { text = true })
    local result = ok and proc:wait(5000)
    return result and result.code == 0 and vim.trim(result.stdout) or "unknown"
  end
  notify(("Neovim %s\ncopilot language server %s\nweld %s\n%s%s"):format(
    vim.fn.execute("version"):match("NVIM v(%S+)"), output({ bin, "--version" }), output({ "git", "-C", root, "rev-parse", "HEAD" }),
    bin, client() and "" or " not running"
  ))
end

-- The model asked for with `:Copilot model`, until Neovim exits.
local model

local function model_name(m, id)
  local notes = {}
  if m.default then notes[#notes + 1] = "default" end
  if m.preview then notes[#notes + 1] = "preview" end
  return m.modelName .. (id and " [" .. m.id .. "]" or "") .. (#notes > 0 and " (" .. table.concat(notes, ", ") .. ")" or "")
end

local function set_model(id, name)
  model = id
  local settings = { github = { copilot = { selectedCompletionModel = id } } }
  vim.lsp.config("copilot", { settings = settings }) -- for the next start
  for _, c in ipairs(vim.lsp.get_clients({ name = "copilot" })) do
    c.settings = vim.tbl_deep_extend("force", c.settings, settings)
    c:notify("workspace/didChangeConfiguration", { settings = c.settings })
  end
  notify("Copilot model set to: " .. (name or id))
end

--- Call fn with the models that complete code.
local function with_models(fn)
  local c = client()
  if not c then return notify("Copilot client not running") end
  c:request("copilot/models", vim.empty_dict(), function(err, models)
    if err then return notify("Failed to get models: " .. err.message) end
    models = vim.tbl_filter(function(m) return vim.tbl_contains(m.scopes or {}, "completion") end, models or {})
    if #models == 0 then return notify("No completion models available") end
    fn(models)
  end)
end

local function select_model()
  with_models(function(models)
    if #models == 1 then
      local name = model_name(models[1])
      notify("Only one completion model available: " .. name)
      if models[1].id == model then return notify("Copilot model is already set to: " .. name) end
      return set_model(models[1].id, name)
    end
    table.sort(models, function(a, b)
      if (a.default or false) ~= (b.default or false) then return a.default or false end
      return a.modelName < b.modelName
    end)
    vim.ui.select(models, {
      prompt = "Select Copilot completion model:",
      format_item = function(m) return model_name(m) .. (m.id == model and " [current]" or "") end,
    }, function(m)
      if m then set_model(m.id, model_name(m)) end
    end)
  end)
end

local function list_models()
  with_models(function(models)
    local lines = { "Available completion models:" }
    for _, m in ipairs(models) do
      lines[#lines + 1] = "  " .. model_name(m, true) .. (m.id == model and " <- current" or "")
    end
    notify(table.concat(lines, "\n"))
  end)
end

local function add_workspace(opts)
  if opts.rest == "" then return notify("folder is required to add a workspace_folder", vim.log.levels.ERROR) end
  local path = vim.fn.fnamemodify(opts.rest, ":p")
  if vim.fn.isdirectory(path) ~= 1 then return notify("invalid workspace folder: " .. path, vim.log.levels.ERROR) end
  local c = client()
  if not c then return notify("Copilot client not running") end
  local folder = { uri = vim.uri_from_fname(path), name = path }
  c.workspace_folders = c.workspace_folders or {}
  for _, known in ipairs(c.workspace_folders) do
    if known.uri == folder.uri then return end
  end
  table.insert(c.workspace_folders, folder)
  c:notify("workspace/didChangeWorkspaceFolders", { event = { added = { folder }, removed = {} } })
  notify("added workspace folder: " .. path)
end

local function panel(name)
  return function() return require("weld.copilot.panel")[name]() end
end

--- Runs a command of the language server, which only buffers it is attached to have.
local function server_command(name)
  return function()
    if vim.fn.exists(":" .. name) == 2 then return vim.cmd(name) end
    if M.is_enabled() or M.enable() then
      vim.notify("Copilot is starting, run the command again in a moment", vim.log.levels.INFO, { title = "weld" })
    end
  end
end

-- `:Copilot[!] <name> [<name>] [<argument>]` of copilot.lua. A group without a second name runs its default.
local COMMANDS = {
  enable = M.enable,
  disable = M.disable,
  attach = M.attach,
  detach = M.detach,
  toggle = function(opts) if is_attached() then M.detach() else M.attach(opts) end end,
  status = status,
  version = version,
  auth = {
    default = "signin",
    signin = server_command("LspCopilotSignIn"),
    signout = server_command("LspCopilotSignOut"),
    info = auth_info,
  },
  model = {
    default = "get",
    select = select_model,
    list = list_models,
    get = function() notify(model and "Current model: " .. model or "No model configured (using server default)") end,
    set = function(opts)
      if opts.rest == "" then return notify("Usage: :Copilot model set <model-id>") end
      set_model(opts.rest)
    end,
  },
  panel = {
    default = "open",
    open = panel("open"),
    close = panel("close"),
    toggle = panel("toggle"),
    accept = panel("accept"),
    refresh = panel("refresh"),
    jump_next = panel("jump_next"),
    jump_prev = panel("jump_prev"),
    is_open = function() print(panel("is_open")()) end,
  },
  workspace = { add = add_workspace },
  suggestion = {
    default = "toggle_auto_trigger",
    toggle_auto_trigger = M.toggle_auto_trigger,
    accept = M.accept,
    accept_word = M.accept_word,
    accept_line = M.accept_line,
    dismiss = M.dismiss,
    next = function() M.cycle(1) end,
    prev = function() M.cycle(-1) end,
    clear_preview = function()
      local self = completor()
      if self then self:hide() end
    end,
    update_preview = function()
      local self = completor()
      if self then self:show() end
    end,
  },
}

function M.setup()
  vim.g.copilot_on = false
  local ok, err = pcall(patch_engine) -- private API: never let it take the whole startup down
  if not ok then vim.notify("Copilot: " .. tostring(err), vim.log.levels.WARN, { title = "weld" }) end

  local group = vim.api.nvim_create_augroup("weld_copilot", { clear = true })
  vim.api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if not client or client.name ~= "copilot" then return end
      local asked = vim.b[args.buf].copilot_buffer
      if not vim.g.copilot_on and asked ~= "forced" then return client:stop() end
      if asked == "detached" or asked ~= "forced" and not vim.bo[args.buf].buflisted then
        return vim.schedule(function()
          if vim.api.nvim_buf_is_valid(args.buf) then vim.lsp.buf_detach_client(args.buf, client.id) end
        end)
      end
      -- `<Tab>` belongs to weld.completion, which tries snippet stops first.
      for _, key in ipairs(KEYS) do
        vim.keymap.set("i", key[1], function() return key[2]() and "" or key[1] end,
          { buffer = args.buf, expr = true, silent = true, desc = "[copilot] " .. key[3] })
      end
      redraw_status()
    end,
  })
  vim.api.nvim_create_autocmd("LspDetach", {
    group = group,
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if not client or client.name ~= "copilot" then return end
      for _, key in ipairs(KEYS) do pcall(vim.keymap.del, "i", key[1], { buffer = args.buf }) end
      local remaining = 0
      for b in pairs(client.attached_buffers or {}) do
        if b ~= args.buf then remaining = remaining + 1 end
      end
      if remaining == 0 then statuses[client.id] = nil end
      redraw_status()
    end,
  })

  require("weld.toggles").new({
    name = "Copilot",
    get = M.is_enabled,
    set = function(on) return on and M.enable() or not on and M.disable() end,
  }):map("<leader>ac")
  vim.keymap.set("i", "<C-CR>", function() require("weld.copilot.panel").open() end,
    { silent = true, desc = "[copilot] (panel) open" })

  local names = {}
  for name, action in pairs(COMMANDS) do
    names[#names + 1] = name
    for sub, run in pairs(type(action) == "table" and action or {}) do
      if type(run) == "function" then names[#names + 1] = name .. " " .. sub end
    end
  end
  table.sort(names)
  vim.api.nvim_create_user_command("Copilot", function(args)
    local action = COMMANDS[args.fargs[1] or "status"]
    if type(action) == "table" then action = action[args.fargs[2] or action.default] end
    if type(action) ~= "function" then
      return vim.notify("Copilot: no such command: " .. args.args, vim.log.levels.ERROR, { title = "weld" })
    end
    action({ bang = args.bang, rest = table.concat(args.fargs, " ", 3) })
  end, {
    nargs = "*",
    bang = true,
    desc = "GitHub Copilot",
    complete = function(_, line)
      local typed = line:match("Copilot!?%s+(.*)$") or ""
      local ret = {}
      for _, name in ipairs(names) do
        local word = vim.startswith(name, typed) and name:sub(#typed:match("^(.-)%S*$") + 1)
        if word and not word:find(" ") then ret[#ret + 1] = word end
      end
      return ret
    end,
  })
end

return M
