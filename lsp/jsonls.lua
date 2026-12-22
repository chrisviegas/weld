return {
  cmd = require("weld.lsp").project_cmd({ "vscode-json-language-server", "--stdio" }),
  filetypes = { "json", "jsonc" },
  root_markers = { ".git" },
  init_options = { provideFormatter = true },
  settings = { json = { format = { enable = true }, validate = { enable = true } } },
  before_init = function(_, config)
    config.settings.json.schemas = require("weld.schemastore").json_schemas()
  end,
}
