return {
  cmd = { "vscode-eslint-language-server", "--stdio" },
  filetypes = { "javascript", "javascriptreact", "typescript", "typescriptreact", "vue", "svelte", "astro" },
  root_markers = {
    {
      "eslint.config.js",
      "eslint.config.mjs",
      "eslint.config.cjs",
      "eslint.config.ts",
      "eslint.config.mts",
      "eslint.config.cts",
      ".eslintrc",
      ".eslintrc.js",
      ".eslintrc.cjs",
      ".eslintrc.json",
      ".eslintrc.yaml",
      ".eslintrc.yml",
    },
  },
  workspace_required = true,
  settings = {
    validate = "on",
    run = "onType",
    format = true,
    workingDirectory = { mode = "auto" },
    codeActionOnSave = { enable = false, mode = "all" },
    codeAction = {
      disableRuleComment = { enable = true, location = "separateLine" },
      showDocumentation = { enable = true },
    },
  },
  before_init = function(_, config)
    local root = config.root_dir
    config.settings.workspaceFolder = { uri = vim.uri_from_fname(root), name = vim.fs.basename(root) }
  end,
  handlers = {
    ["eslint/noLibrary"] = function()
      return {}
    end,
    ["eslint/probeFailed"] = function()
      return {}
    end,
  },
}
