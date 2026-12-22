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

  local bridge = require("weld.bridge")
  local mod = bridge.start()

  vim.api.nvim_create_user_command("WeldHealth", function()
    vim.notify(
      string.format("weld v%s | native=%s | event_fd=%d", mod.version(), mod.ping(), mod.event_fd()),
      vim.log.levels.INFO,
      { title = "weld" }
    )
  end, { desc = "Check weld native Rust bridge health" })

  return M
end

return M
