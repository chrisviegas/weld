local configs = {
  ".eslintrc",
  ".eslintrc.js",
  ".eslintrc.cjs",
  ".eslintrc.yaml",
  ".eslintrc.yml",
  ".eslintrc.json",
  "eslint.config.js",
  "eslint.config.mjs",
  "eslint.config.cjs",
  "eslint.config.ts",
  "eslint.config.mts",
  "eslint.config.cts",
}

return {
  cmd = require("weld.lsp").project_cmd({ "vscode-eslint-language-server", "--stdio" }),
  filetypes = {
    "javascript",
    "javascriptreact",
    "typescript",
    "typescriptreact",
    "vue",
    "svelte",
    "astro",
    "htmlangular",
  },
  workspace_required = true,
  root_dir = function(buf, on_dir)
    if vim.fs.root(buf, { "deno.json", "deno.jsonc", "deno.lock" }) then
      return
    end
    local locks = { "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lockb", "bun.lock" }
    local root = vim.fs.root(buf, { locks, { ".git" } }) or vim.fn.getcwd()
    local file = vim.api.nvim_buf_get_name(buf)
    -- Only buffers governed by an ESLint config inside the project.
    local markers = require("weld.lsp").markers_with_field(configs, { "package.json", "package.json5" }, "eslintConfig", file)
    if vim.fs.find(markers, { path = file, type = "file", upward = true, stop = vim.fs.dirname(root) })[1] then
      on_dir(root)
    end
  end,
  settings = {
    validate = "on",
    useESLintClass = false,
    experimental = vim.empty_dict(),
    codeActionOnSave = { enable = false, mode = "all" },
    format = true,
    quiet = false,
    onIgnoredFiles = "off",
    rulesCustomizations = {},
    run = "onType",
    problems = { shortenToSingleLine = false },
    nodePath = "",
    workingDirectory = { mode = "auto" },
    workingDirectories = { mode = "auto" },
    codeAction = {
      disableRuleComment = { enable = true, location = "separateLine" },
      showDocumentation = { enable = true },
    },
  },
  before_init = function(_, config)
    local root = config.root_dir
    if root then
      config.settings.workspaceFolder = { uri = vim.uri_from_fname(root), name = vim.fs.basename(root) }
    end
  end,
  on_attach = function(client, buf)
    vim.api.nvim_buf_create_user_command(buf, "LspEslintFixAll", function()
      client:request_sync("workspace/executeCommand", {
        command = "eslint.applyAllFixes",
        arguments = { { uri = vim.uri_from_bufnr(buf), version = vim.lsp.util.buf_versions[buf] } },
      }, nil, buf)
    end, {})
  end,
  handlers = {
    ["eslint/openDoc"] = function(_, result)
      if result then
        vim.ui.open(result.url)
      end
      return {}
    end,
    ["eslint/confirmESLintExecution"] = function(_, result)
      return result and 4 -- approved
    end,
    ["eslint/probeFailed"] = function()
      vim.notify("ESLint probe failed.", vim.log.levels.WARN)
      return {}
    end,
    ["eslint/noLibrary"] = function()
      vim.notify("Unable to find ESLint library.", vim.log.levels.WARN)
      return {}
    end,
  },
}
