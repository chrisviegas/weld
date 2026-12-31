return {
  cmd = require("weld.lsp").project_cmd({ "vscode-html-language-server", "--stdio" }, {
    NODE_OPTIONS = vim.trim(('%s --require "%s"'):format(
      vim.env.NODE_OPTIONS or "",
      vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/html-server.js"
    )),
  }),
  filetypes = { "html" },
  root_markers = { "package.json", ".git" },
  init_options = {
    provideFormatter = true,
    embeddedLanguages = { css = true, javascript = true },
    configurationSection = { "html", "css", "javascript" },
  },
}
