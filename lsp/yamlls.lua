return {
  cmd = require("weld.lsp").project_cmd({ "yaml-language-server", "--stdio" }),
  filetypes = { "yaml", "yaml.docker-compose", "yaml.gitlab", "yaml.helm-values" },
  root_markers = { ".git" },
  capabilities = {
    textDocument = { foldingRange = { dynamicRegistration = false, lineFoldingOnly = true } },
  },
  settings = {
    redhat = { telemetry = { enabled = false } },
    yaml = {
      keyOrdering = false,
      format = { enable = true },
      validate = true,
      schemaStore = { enable = false, url = "" }, -- weld.schemastore provides the schemas
    },
  },
  before_init = function(_, config)
    config.settings.yaml.schemas = require("weld.schemastore").yaml_schemas()
  end,
  on_init = function(client)
    -- Reported as unsupported until the server has read `yaml.format.enable`.
    client.server_capabilities.documentFormattingProvider = true
  end,
}
