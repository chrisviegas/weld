local M = {}

function M.setup(opts)
  opts = opts or {}

  if vim.loader then
    vim.loader.enable()
  end

  if opts.options ~= false then
    require("weld.config.options").setup()
  end
  if opts.autocmds ~= false then
    require("weld.config.autocmds").setup()
  end
  if opts.keymaps ~= false then
    require("weld.config.keymaps").setup()
  end

  -- Visual foundation: Omarchy theme + unified floating UI + global statusline
  if opts.theme ~= false then
    require("weld.theme").setup(type(opts.theme) == "table" and opts.theme or nil)
  end
  if opts.ui ~= false then
    require("weld.ui").setup()
  end
  if opts.statusline ~= false then
    require("weld.statusline").setup()
  end

  -- Native Rust async bridge (eventfd + vim.uv.new_poll)
  local bridge = require("weld.bridge")
  local mod = bridge.start()

  -- Core editor modules
  if opts.root ~= false then
    require("weld.root").setup()
  end
  if opts.bufs ~= false then
    require("weld.bufs").setup()
  end
  if opts.toggles ~= false then
    require("weld.toggles").setup()
  end
  if opts.treesitter ~= false then
    require("weld.treesitter").setup(type(opts.treesitter) == "table" and opts.treesitter or nil)
  end
  if opts.lsp ~= false then
    require("weld.lsp").setup(type(opts.lsp) == "table" and opts.lsp or nil)
  end
  if opts.copilot ~= false then
    require("weld.copilot").setup()
  end
  if opts.picker ~= false then
    require("weld.picker").setup()
  end

  vim.api.nvim_create_user_command("WeldHealth", function()
    local copilot = require("weld.copilot")
    local theme = require("weld.theme")
    local lsp_clients = #vim.lsp.get_clients({ bufnr = 0 })
    local ts_active = vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()] ~= nil
    local p = theme.palette()
    vim.notify(
      table.concat({
        string.format("weld v%s | native=%s | event_fd=%d", mod.version(), mod.ping(), mod.event_fd()),
        string.format("theme=%s (%s, accent=%s)", vim.g.colors_name or "none", vim.o.background, p.accent or "?"),
        string.format("lsp_attached=%d | treesitter=%s | copilot=%s", lsp_clients, ts_active and "on" or "off", copilot.is_enabled() and "on" or "off"),
      }, "\n"),
      vim.log.levels.INFO,
      { title = "weld" }
    )
  end, { desc = "Check weld health across native bridge, theme, LSP, Treesitter, and Copilot" })

  return M
end

return M
