local markers = {
  { ".emmyrc.json", ".luarc.json", ".luarc.jsonc" },
  { ".luacheckrc", ".stylua.toml", "stylua.toml", "selene.toml", "selene.yml" },
  { ".git" },
}

return {
  cmd = { "lua-language-server" },
  filetypes = { "lua" },
  root_dir = function(buf, on_dir)
    on_dir(require("weld.lsp.lazydev").workspace(buf) or vim.fs.root(buf, markers))
  end,
  settings = {
    Lua = {
      workspace = { checkThirdParty = false },
      codeLens = { enable = true },
      completion = { callSnippet = "Replace" },
      doc = { privateName = { "^_" } },
      hint = {
        enable = true,
        setType = false,
        paramType = true,
        paramName = "Disable",
        semicolon = "Disable",
        arrayIndex = "Disable",
      },
    },
  },
  on_attach = function(client, buf)
    require("weld.lsp.lazydev").attach(client, buf)
  end,
}
