-- `:checkhealth weld` / `:WeldTools`: the external programs weld drives and how to get them.
local M = {}

M.tools = {
  { "language servers", {
    ["gopls"] = "go install golang.org/x/tools/gopls@latest",
    ["basedpyright-langserver"] = "pip install basedpyright",
    ["vtsls"] = "npm i -g @vtsls/language-server",
    ["vscode-eslint-language-server"] = "npm i -g vscode-langservers-extracted",
    ["vscode-html-language-server"] = "npm i -g vscode-langservers-extracted",
    ["vscode-css-language-server"] = "npm i -g vscode-langservers-extracted",
    ["vscode-json-language-server"] = "npm i -g vscode-langservers-extracted",
    ["emmet-language-server"] = "npm i -g @olrtg/emmet-language-server",
    ["tailwindcss-language-server"] = "npm i -g @tailwindcss/language-server",
    ["yaml-language-server"] = "npm i -g yaml-language-server",
    ["taplo"] = "mise use -g taplo",
    ["docker-langserver"] = "npm i -g dockerfile-language-server-nodejs",
    ["docker-compose-langserver"] = "npm i -g @microsoft/compose-language-service",
    ["marksman"] = "mise use -g marksman",
    ["bash-language-server"] = "npm i -g bash-language-server",
    ["lua-language-server"] = "mise use -g lua-language-server",
    ["rust-analyzer"] = "rustup component add rust-analyzer",
  } },
  { "formatters and linters", {
    ["stylua"] = "mise use -g stylua",
    ["shfmt"] = "mise use -g shfmt",
    ["fish_indent"] = "ships with fish",
    ["fish"] = "install fish with the system package manager",
    ["prettier"] = "npm i -g prettier",
    ["ruff"] = "mise use -g ruff",
    ["goimports"] = "go install golang.org/x/tools/cmd/goimports@latest",
    ["gofumpt"] = "go install mvdan.cc/gofumpt@latest",
    ["golangci-lint"] = "mise use -g golangci-lint",
    ["hadolint"] = "mise use -g hadolint",
    ["markdownlint-cli2"] = "npm i -g markdownlint-cli2",
    ["markdown-toc"] = "npm i -g markdown-toc",
    ["shellcheck"] = "mise use -g shellcheck",
    ["sqlfluff"] = "pip install sqlfluff",
  } },
}

function M.install_hint(bin)
  for _, group in ipairs(M.tools) do
    if group[2][bin] then
      return group[2][bin]
    end
  end
end

function M.check()
  for _, group in ipairs(M.tools) do
    vim.health.start("weld: " .. group[1])
    for bin, install in vim.spairs(group[2]) do
      local path = vim.fn.exepath(bin)
      if path ~= "" then
        vim.health.ok(("%s: %s"):format(bin, vim.fn.fnamemodify(path, ":~")))
      else
        vim.health.warn(bin .. " is missing", install)
      end
    end
  end
end

return M
