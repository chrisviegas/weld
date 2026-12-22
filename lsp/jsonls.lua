if vim.fn.exists(":WeldSchemaStoreUpdate") == 0 then
  vim.api.nvim_create_user_command("WeldSchemaStoreUpdate", function()
    require("weld.schemastore").update()
  end, { desc = "Download and cache latest SchemaStore JSON catalog" })
end

return {
  cmd = { "vscode-json-language-server", "--stdio" },
  filetypes = { "json", "jsonc" },
  root_markers = { ".git" },
  init_options = { provideFormatter = true },
  settings = {
    json = {
      schemas = {},
      validate = { enable = true },
    },
  },
  before_init = function(_, config)
    config.settings = config.settings or {}
    config.settings.json = config.settings.json or {}
    config.settings.json.schemas = require("weld.schemastore").json_schemas()
  end,
}
