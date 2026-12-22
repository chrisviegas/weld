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

local function completion_open()
  local completion = package.loaded["weld.completion"]
  return vim.fn.pumvisible() == 1 or (completion and completion.is_open()) or false
end

local function completor()
  return require("vim.lsp._capability").all.inline_completion.active[vim.api.nvim_get_current_buf()]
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
    if completion_open() then return self:abort() end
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
  local self = vim.g.copilot_on and completor()
  if not self or not sync(self) then return false end
  self.skip_move = true
  return vim.lsp.inline_completion.get({
    on_accept = function(item)
      vim.cmd("let &undolevels = &undolevels") -- undo breakpoint
      return item
    end,
  })
end

function M.accept_word()
  local self = vim.g.copilot_on and completor()
  if not self or not sync(self) then return false end
  local item = self.current
  if type(item.insert_text) ~= "string" or not item.range then return M.accept() end
  local _, scol = item.range:to_extmark()
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local rest = item.insert_text:sub(col - scol + 1)
  local _, last = rest:find("%s*%p*[^%s%p]*%s*")
  if last >= #rest then return M.accept() end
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

function M.dismiss()
  local self = vim.g.copilot_on and completor()
  if not self or not self.current then return false end
  self:abort()
  return true
end

function M.enable()
  local bin = M.binary()
  if vim.fn.executable(bin) ~= 1 then
    vim.notify(
      "Copilot binary not found (`"
        .. bin
        .. "`). Install with `npm i -g @github/copilot-language-server`.",
      vim.log.levels.WARN,
      { title = "weld" }
    )
    return false
  end

  vim.g.copilot_on = true
  vim.lsp.enable("copilot", true)
  vim.lsp.inline_completion.enable(true)
  vim.cmd.redrawstatus()
  return true
end

function M.clear_commands(buf)
  for _, name in ipairs({ "LspCopilotSignIn", "LspCopilotSignOut" }) do
    pcall(vim.api.nvim_buf_del_user_command, buf, name)
  end
end

function M.disable()
  vim.g.copilot_on = false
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
  vim.cmd.redrawstatus()
  return true
end

function M.toggle()
  if M.is_enabled() then
    return M.disable()
  end
  return M.enable()
end

local KEYS = {
  { "<C-Right>", M.accept_word, "accept suggestion (word)" },
  { "<C-]>", M.dismiss, "dismiss suggestion" },
  { "<M-]>", function() M.cycle(1) return true end, "next suggestion" },
  { "<M-[>", function() M.cycle(-1) return true end, "prev suggestion" },
}

local function status()
  vim.notify(
    string.format(
      "Copilot: %s | clients=%d | bin=%s (executable=%d)",
      M.is_enabled() and "ON" or "OFF",
      #vim.lsp.get_clients({ name = "copilot" }),
      M.binary(),
      vim.fn.executable(M.binary())
    ),
    vim.log.levels.INFO,
    { title = "weld" }
  )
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

-- `:Copilot <name> [<name>]` of copilot.lua. A group without a second name runs its default.
local COMMANDS = {
  enable = M.enable,
  disable = M.disable,
  toggle = M.toggle,
  status = status,
  auth = {
    default = "signin",
    signin = server_command("LspCopilotSignIn"),
    signout = server_command("LspCopilotSignOut"),
  },
  panel = { default = "open", open = function() require("weld.copilot.panel").open() end },
  suggestion = {
    accept = M.accept,
    accept_word = M.accept_word,
    dismiss = M.dismiss,
    next = function() M.cycle(1) end,
    prev = function() M.cycle(-1) end,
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
      if not vim.g.copilot_on then return client:stop() end
      if not vim.bo[args.buf].buflisted then
        return vim.schedule(function()
          if vim.api.nvim_buf_is_valid(args.buf) then vim.lsp.buf_detach_client(args.buf, client.id) end
        end)
      end
      -- `<Tab>` belongs to weld.completion, which tries snippet stops first.
      for _, key in ipairs(KEYS) do
        vim.keymap.set("i", key[1], function() return key[2]() and "" or key[1] end,
          { buffer = args.buf, expr = true, silent = true, desc = "[copilot] " .. key[3] })
      end
    end,
  })
  vim.api.nvim_create_autocmd("LspDetach", {
    group = group,
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if not client or client.name ~= "copilot" then return end
      for _, key in ipairs(KEYS) do pcall(vim.keymap.del, "i", key[1], { buffer = args.buf }) end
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
    action()
  end, {
    nargs = "*",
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
