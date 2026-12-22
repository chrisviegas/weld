return {
  cmd = { "lua-language-server" },
  filetypes = { "lua" },
  root_markers = { { ".luarc.json", ".luarc.jsonc" }, ".git", "lua" },
  settings = { Lua = { runtime = { version = "LuaJIT" }, workspace = { checkThirdParty = false } } },
  before_init = function(_, config)
    local root = config.root_dir
    if
      root
      and (
        root == vim.fn.stdpath("config")
        or vim.fs.basename(root) == "nvim"
        or vim.fs.basename(root) == "weld"
        or vim.uv.fs_stat(root .. "/lua/weld")
      )
    then
      config.settings.Lua.workspace.library = { vim.env.VIMRUNTIME .. "/lua" }
    end
  end,
}
