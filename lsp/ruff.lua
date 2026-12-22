return {
  cmd = { "ruff", "server" },
  cmd_env = { RUFF_TRACE = "messages" },
  filetypes = { "python" },
  root_markers = { "pyproject.toml", "ruff.toml", ".ruff.toml", ".git" },
  init_options = { settings = { logLevel = "error" } },
  on_init = function(client)
    client.server_capabilities.hoverProvider = false -- basedpyright hovers
  end,
}
