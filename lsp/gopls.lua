-- Dependencies and the standard library belong to the workspace they were opened from.
local shared = {}
local function detect_shared()
  for _, var in ipairs({ "GOMODCACHE", "GOROOT" }) do
    if shared[var] == nil then
      shared[var] = false
      pcall(vim.system, { "go", "env", var }, { text = true }, function(res)
        local dir = vim.trim(res.stdout or "")
        shared[var] = res.code == 0 and dir ~= "" and (var == "GOROOT" and dir .. "/src" or dir)
      end)
    end
  end
end

return {
  cmd = { "gopls" },
  filetypes = { "go", "gomod", "gowork", "gotmpl" },
  root_dir = function(buf, on_dir)
    detect_shared()
    local file = vim.api.nvim_buf_get_name(buf)
    for _, dir in pairs(shared) do
      local clients = dir and vim.startswith(file, dir .. "/") and vim.lsp.get_clients({ name = "gopls" }) or {}
      if #clients > 0 then
        return on_dir(clients[#clients].root_dir)
      end
    end
    on_dir(vim.fs.root(file, "go.work") or vim.fs.root(file, "go.mod") or vim.fs.root(file, ".git"))
  end,
  init_options = { semanticTokens = true },
  settings = {
    gopls = {
      gofumpt = true,
      codelenses = {
        gc_details = false,
        generate = true,
        regenerate_cgo = true,
        run_govulncheck = true,
        test = true,
        tidy = true,
        upgrade_dependency = true,
        vendor = true,
      },
      hints = {
        assignVariableTypes = true,
        compositeLiteralFields = true,
        compositeLiteralTypes = true,
        constantValues = true,
        functionTypeParameters = true,
        parameterNames = true,
        rangeVariableTypes = true,
      },
      analyses = { nilness = true, unusedparams = true, unusedwrite = true, useany = true },
      usePlaceholders = true,
      completeUnimported = true,
      staticcheck = true,
      directoryFilters = { "-.git", "-.vscode", "-.idea", "-.vscode-test", "-node_modules" },
      semanticTokens = true,
    },
  },
  on_init = function(client)
    -- gopls does not advertise semantic tokens statically (golang/go#54531).
    if not client.server_capabilities.semanticTokensProvider then
      local semantic = client.config.capabilities.textDocument.semanticTokens
      client.server_capabilities.semanticTokensProvider = {
        full = true,
        legend = { tokenTypes = semantic.tokenTypes, tokenModifiers = semantic.tokenModifiers },
        range = true,
      }
    end
  end,
}
