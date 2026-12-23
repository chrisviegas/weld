-- Native Neovim 0.12 LSP config for GitHub Copilot (`copilot-language-server`).
-- Kept disabled on startup by `weld.copilot` until toggled ON via `<leader>ac`.

local function find_copilot_binary()
  if vim.fn.executable("copilot-language-server") == 1 then
    return "copilot-language-server"
  end

  local mason_candidates = {
    vim.fn.stdpath("data") .. "/mason/bin/copilot-language-server",
    vim.fn.expand("~/.local/share/nvim/mason/bin/copilot-language-server"),
  }
  for _, path in ipairs(mason_candidates) do
    if vim.fn.executable(path) == 1 then
      return path
    end
  end

  local glob_patterns = {
    vim.fn.stdpath("data") .. "/copilot.lua/lsp/*/*/*/copilot-language-server",
    vim.fn.expand("~/.local/share/nvim/copilot.lua/lsp/*/*/*/copilot-language-server"),
  }
  for _, pattern in ipairs(glob_patterns) do
    local matches = vim.fn.glob(pattern, false, true)
    if type(matches) == "table" and #matches > 0 then
      table.sort(matches, function(a, b)
        return a > b
      end)
      for _, path in ipairs(matches) do
        if vim.fn.executable(path) == 1 then
          return path
        end
      end
    end
  end

  return "copilot-language-server"
end

---@param bufnr integer
---@param client vim.lsp.Client
local function sign_in(bufnr, client)
  client:request("signIn", vim.empty_dict(), function(err, result)
    if err then
      vim.notify("Copilot signIn error: " .. tostring(err.message or err), vim.log.levels.ERROR, { title = "weld" })
      return
    end
    if not result then
      return
    end

    if result.command then
      local code = result.userCode or ""
      if code ~= "" then
        pcall(vim.fn.setreg, "+", code)
        pcall(vim.fn.setreg, "*", code)
      end
      local msg = "Copied your one-time code (" .. code .. ") to clipboard.\nOpen browser to complete Copilot sign-in?"
      local choice = vim.fn.confirm(msg, "&Yes\n&No")
      if choice == 1 then
        client:exec_cmd(result.command, { bufnr = bufnr }, function(cmd_err, cmd_result)
          if cmd_err then
            vim.notify(
              "Copilot signIn command error: " .. tostring(cmd_err.message or cmd_err),
              vim.log.levels.ERROR,
              { title = "weld" }
            )
            return
          end
          if cmd_result and cmd_result.status == "OK" then
            vim.notify("Copilot signed in as " .. tostring(cmd_result.user) .. ".", vim.log.levels.INFO, {
              title = "weld",
            })
          end
        end)
      end
    end

    if result.status == "PromptUserDeviceFlow" then
      vim.notify(
        string.format("Enter code %s at %s", tostring(result.userCode), tostring(result.verificationUri)),
        vim.log.levels.INFO,
        { title = "weld" }
      )
    elseif result.status == "AlreadySignedIn" then
      vim.notify("Copilot already signed in as " .. tostring(result.user) .. ".", vim.log.levels.INFO, {
        title = "weld",
      })
    end
  end)
end

---@param client vim.lsp.Client
local function sign_out(_, client)
  client:request("signOut", vim.empty_dict(), function(err, result)
    if err then
      vim.notify("Copilot signOut error: " .. tostring(err.message or err), vim.log.levels.ERROR, { title = "weld" })
      return
    end
    if result and result.status == "NotSignedIn" then
      vim.notify("Copilot signed out.", vim.log.levels.INFO, { title = "weld" })
    end
  end)
end

local binary = find_copilot_binary()

---@type vim.lsp.Config
return {
  cmd = { binary, "--stdio" },
  root_markers = { ".git" },
  init_options = {
    editorInfo = {
      name = "Neovim",
      version = tostring(vim.version()),
    },
    editorPluginInfo = {
      name = "weld",
      version = "0.1.0",
    },
  },
  settings = {
    telemetry = {
      telemetryLevel = "off",
    },
  },
  handlers = {
    didChangeStatus = function(err, res, ctx)
      require("weld.copilot").on_status(err, res, ctx)
    end,
    statusNotification = function(err, res, ctx)
      require("weld.copilot").on_status(err, res, ctx)
    end,
  },
  on_attach = function(_, bufnr)
    local group = vim.api.nvim_create_augroup("WeldCopilotCommands", { clear = false })
    vim.api.nvim_clear_autocmds({ group = group, buffer = bufnr })
    local function attached(exclude)
      for _, client in ipairs(vim.lsp.get_clients({ bufnr = bufnr, name = "copilot" })) do
        if client.id ~= exclude then return client end
      end
    end
    vim.api.nvim_create_autocmd("LspDetach", {
      group = group,
      buffer = bufnr,
      callback = function(ev)
        local client = vim.lsp.get_client_by_id(ev.data.client_id)
        if client and client.name == "copilot" and not attached(client.id) then
          require("weld.copilot").clear_commands(bufnr)
          return true
        end
      end,
    })
    vim.api.nvim_buf_create_user_command(bufnr, "LspCopilotSignIn", function()
      local client = attached()
      if client then sign_in(bufnr, client) end
    end, { desc = "Sign in GitHub Copilot" })
    vim.api.nvim_buf_create_user_command(bufnr, "LspCopilotSignOut", function()
      local client = attached()
      if client then sign_out(bufnr, client) end
    end, { desc = "Sign out GitHub Copilot" })
  end,
}
