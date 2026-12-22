-- Native GitHub Copilot integration built on Neovim 0.12 `vim.lsp.inline_completion`.
-- Preserves user muscle memory from `~/.config/nvim/lua/plugins/copilot.lua`:
--   - OFF by default on every Neovim start (`vim.g.copilot_on = false`), zero requests until toggled.
--   - `<leader>ac` toggles Copilot ON/OFF.
--   - `<Tab>` accepts inline completion (coordinating with pumvisible and `vim.snippet`).
--   - `<C-Right>` accepts the next word of the inline completion.
--   - `<M-]>` / `<M-[>` cycles next / previous suggestion.
--   - `<C-]>` dismisses the current suggestion.

local M = {}

local function resolve_binary()
  local cfg = vim.lsp.config["copilot"]
  if cfg and type(cfg.cmd) == "table" and type(cfg.cmd[1]) == "string" then
    return cfg.cmd[1]
  end
  return "copilot-language-server"
end

function M.is_enabled()
  return vim.g.copilot_on == true
end

function M.binary()
  return resolve_binary()
end

local function lcp_len(a, b)
  local i, la, lb = 1, #a, #b
  while i <= la and i <= lb and a:sub(i, i) == b:sub(i, i) do
    i = i + 1
  end
  return i - 1
end

--- Compute a modified inline-completion item containing only the next word after the cursor.
---@param item vim.lsp.inline_completion.Item
---@return vim.lsp.inline_completion.Item?
local function slice_next_word(item)
  if not item or type(item.insert_text) ~= "string" then
    return item
  end

  local text = item.insert_text
  local bufnr = vim.api.nvim_get_current_buf()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local cursor_row = cursor[1] - 1
  local cursor_col = cursor[2]

  local prefix_len = 0
  if item.range then
    local start_row, start_col = item.range:to_extmark()
    local line_text = vim.api.nvim_buf_get_lines(bufnr, start_row, start_row + 1, false)[1] or ""
    local first_line = text:match("^([^\n]*)") or text
    prefix_len = lcp_len(line_text:sub(start_col + 1), first_line)
    if start_row == cursor_row then
      prefix_len = math.min(prefix_len, math.max(0, cursor_col - start_col))
    end
  end

  if prefix_len >= #text then
    return nil
  end

  local prefix = text:sub(1, prefix_len)
  local rest = text:sub(prefix_len + 1)

  -- Take next word (leading horizontal spaces + word, or newline + leading indent, or single punctuation run).
  local chunk = rest:match("^[ \t]*[%w_]+")
    or rest:match("^\r?\n[ \t]*")
    or rest:match("^[ \t]*[^%s%w_]+")
    or rest:match("^[ \t]+")
    or rest:sub(1, 1)

  if not chunk or chunk == "" then
    return item
  end

  -- Only adjust end_col of range to cursor when accepting partially, so text after cursor isn't wiped.
  local new_item = vim.tbl_extend("force", {}, item)
  new_item.insert_text = prefix .. chunk
  new_item.command = nil
  if item.range then
    local start_row, start_col = item.range:to_extmark()
    -- Build a replacement up to cursor position only, preserving rest of line if any.
    local end_row, end_col = start_row, start_col + prefix_len
    new_item.range = vim.range.lsp(bufnr, {
      start = { line = start_row, character = start_col },
      ["end"] = { line = end_row, character = end_col },
    }, "utf-8")
  end
  return new_item
end

function M.enable()
  local bin = resolve_binary()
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
  if vim.lsp.inline_completion then
    vim.lsp.inline_completion.enable(true)
  end
  vim.notify("Copilot: ON", vim.log.levels.INFO, { title = "weld" })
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
  if vim.lsp.inline_completion then
    vim.lsp.inline_completion.enable(false)
  end
  local clients = vim.lsp.get_clients({ name = "copilot" })
  for _, client in ipairs(clients) do
    for buf in pairs(client.attached_buffers or {}) do M.clear_commands(buf) end
  end
  -- Neovim 0.12 also stops clients when disabling their configuration.
  vim.lsp.enable("copilot", false)
  for _, client in ipairs(clients) do
    if not client.is_stopped or not client:is_stopped() then client:stop() end
  end
  vim.notify("Copilot: OFF", vim.log.levels.INFO, { title = "weld" })
  vim.cmd.redrawstatus()
  return true
end

function M.toggle()
  if M.is_enabled() then
    return M.disable()
  end
  return M.enable()
end

function M.dismiss()
  if not vim.lsp.inline_completion then
    return false
  end
  return vim.lsp.inline_completion.get({
    on_accept = function()
      return nil
    end,
  })
end

function M.setup()
  -- Always reset to OFF on Neovim start (matches user's copilot.lua config).
  vim.g.copilot_on = false
  if vim.lsp.inline_completion then
    vim.lsp.inline_completion.enable(false)
  end

  local group = vim.api.nvim_create_augroup("weld_copilot", { clear = true })

  vim.api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if not client or client.name ~= "copilot" then
        return
      end
      if not vim.g.copilot_on then
        pcall(function()
          client:stop()
        end)
        return
      end
      if
        vim.lsp.inline_completion
        and client:supports_method(vim.lsp.protocol.Methods.textDocument_inlineCompletion, args.buf)
      then
        vim.lsp.inline_completion.enable(true, { bufnr = args.buf })
      end
    end,
  })

  -- Hide inline suggestion while popup completion menu is visible.
  vim.api.nvim_create_autocmd("CompleteChanged", {
    group = group,
    callback = function()
      if vim.g.copilot_on and vim.fn.pumvisible() == 1 then
        M.dismiss()
      end
    end,
  })

  -- Toggle keymap
  vim.keymap.set("n", "<leader>ac", M.toggle, { desc = "Toggle Copilot" })

  -- Insert-mode inline completion + snippet coordination
  vim.keymap.set("i", "<Tab>", function()
    if vim.fn.pumvisible() == 0 and vim.g.copilot_on and vim.lsp.inline_completion then
      if vim.lsp.inline_completion.get() then
        return ""
      end
    end
    if vim.snippet and vim.snippet.active({ direction = 1 }) then
      vim.schedule(function()
        vim.snippet.jump(1)
      end)
      return ""
    end
    return "<Tab>"
  end, { expr = true, silent = true, desc = "Accept Copilot / jump snippet / Tab" })

  vim.keymap.set("i", "<S-Tab>", function()
    if vim.snippet and vim.snippet.active({ direction = -1 }) then
      vim.schedule(function()
        vim.snippet.jump(-1)
      end)
      return ""
    end
    return "<S-Tab>"
  end, { expr = true, silent = true, desc = "Jump snippet back / Shift-Tab" })

  vim.keymap.set("i", "<C-Right>", function()
    if vim.fn.pumvisible() == 0 and vim.g.copilot_on and vim.lsp.inline_completion then
      if vim.lsp.inline_completion.get({ on_accept = slice_next_word }) then
        return ""
      end
    end
    return "<C-Right>"
  end, { expr = true, silent = true, desc = "Copilot accept next word" })

  vim.keymap.set("i", "<M-]>", function()
    if vim.g.copilot_on and vim.lsp.inline_completion then
      vim.lsp.inline_completion.select({ count = 1 })
    end
  end, { silent = true, desc = "Copilot next suggestion" })

  vim.keymap.set("i", "<M-[>", function()
    if vim.g.copilot_on and vim.lsp.inline_completion then
      vim.lsp.inline_completion.select({ count = -1 })
    end
  end, { silent = true, desc = "Copilot prev suggestion" })

  vim.keymap.set("i", "<C-]>", function()
    if vim.g.copilot_on then
      M.dismiss()
    end
  end, { silent = true, desc = "Copilot dismiss suggestion" })

  -- Commands
  vim.api.nvim_create_user_command("WeldCopilotToggle", M.toggle, { desc = "Toggle GitHub Copilot" })
  vim.api.nvim_create_user_command("WeldCopilotEnable", M.enable, { desc = "Enable GitHub Copilot" })
  vim.api.nvim_create_user_command("WeldCopilotDisable", M.disable, { desc = "Disable GitHub Copilot" })
  vim.api.nvim_create_user_command("WeldCopilotStatus", function()
    local clients = vim.lsp.get_clients({ name = "copilot" })
    vim.notify(
      string.format(
        "Copilot: %s | clients=%d | bin=%s (executable=%d)",
        M.is_enabled() and "ON" or "OFF",
        #clients,
        resolve_binary(),
        vim.fn.executable(resolve_binary())
      ),
      vim.log.levels.INFO,
      { title = "weld" }
    )
  end, { desc = "Show Copilot status" })

  vim.api.nvim_create_user_command("WeldCopilotSignIn", function()
    if not M.is_enabled() then
      M.enable()
    end
    local clients = vim.lsp.get_clients({ name = "copilot" })
    if #clients == 0 then
      vim.notify("Copilot client starting — run :LspCopilotSignIn once attached.", vim.log.levels.INFO, {
        title = "weld",
      })
      return
    end
    if vim.fn.exists(":LspCopilotSignIn") == 2 then
      vim.cmd("LspCopilotSignIn")
    end
  end, { desc = "Sign in GitHub Copilot" })
end

return M
