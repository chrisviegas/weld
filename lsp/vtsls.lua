local hints = {
  parameterNames = { enabled = "literals" },
  parameterTypes = { enabled = true },
  variableTypes = { enabled = true },
  propertyDeclarationTypes = { enabled = true },
  functionLikeReturnTypes = { enabled = true },
  enumMemberValues = { enabled = true },
}

return {
  cmd = { "vtsls", "--stdio" },
  filetypes = { "javascript", "javascriptreact", "typescript", "typescriptreact" },
  root_markers = {
    { "pnpm-workspace.yaml", "yarn.lock", "package-lock.json", "pnpm-lock.yaml", "bun.lock" },
    "package.json",
    ".git",
  },
  settings = {
    complete_function_calls = true,
    vtsls = { autoUseWorkspaceTsdk = true },
    typescript = { inlayHints = hints, suggest = { completeFunctionCalls = true } },
    javascript = { inlayHints = hints, suggest = { completeFunctionCalls = true } },
  },
}
