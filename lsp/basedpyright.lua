return {
  cmd = { "basedpyright-langserver", "--stdio" },
  filetypes = { "python" },
  root_markers = {
    "pyrightconfig.json",
    "pyproject.toml",
    "setup.py",
    "setup.cfg",
    "requirements.txt",
    "Pipfile",
    ".git",
  },
  settings = {
    basedpyright = {
      analysis = { autoSearchPaths = true, diagnosticMode = "openFilesOnly" },
      disableTaggedHints = true,
    },
  },
  on_attach = function(client, buf)
    vim.api.nvim_buf_create_user_command(buf, "LspPyrightOrganizeImports", function()
      -- Not advertised as a capability, so client:exec_cmd() would refuse it.
      client:request("workspace/executeCommand", {
        command = "basedpyright.organizeimports",
        arguments = { vim.uri_from_bufnr(buf) },
      }, nil, buf)
    end, { desc = "Organize Imports" })
    vim.api.nvim_buf_create_user_command(buf, "LspPyrightSetPythonPath", function(cmd)
      client.settings.python = vim.tbl_extend("force", client.settings.python or {}, { pythonPath = cmd.args })
      client:notify("workspace/didChangeConfiguration", { settings = client.settings })
    end, { desc = "Reconfigure basedpyright with the provided python path", nargs = 1, complete = "file" })
  end,
}
