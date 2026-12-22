if vim.fn.exists(":WeldSchemaStoreUpdate") == 0 then
  vim.api.nvim_create_user_command("WeldSchemaStoreUpdate", function()
    require("weld.schemastore").update()
  end, { desc = "Download and cache latest SchemaStore JSON catalog" })
end

return {
  cmd = { "yaml-language-server", "--stdio" },
  filetypes = { "yaml", "yaml.docker-compose", "yaml.gitlab", "yaml.helm-values" },
  root_markers = { ".git" },
  settings = {
    yaml = {
      keyOrdering = false,
      schemaStore = { enable = false, url = "" },
      schemas = {},
    },
  },
  before_init = function(_, config)
    config.settings = config.settings or {}
    config.settings.yaml = config.settings.yaml or {}
    config.settings.yaml.schemas = require("weld.schemastore").yaml_schemas()
  end,
}
