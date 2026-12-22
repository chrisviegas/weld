local language = {
  updateImportsOnFileMove = { enabled = "always" },
  suggest = { completeFunctionCalls = true },
  inlayHints = {
    enumMemberValues = { enabled = true },
    functionLikeReturnTypes = { enabled = true },
    parameterNames = { enabled = "literals" },
    parameterTypes = { enabled = true },
    propertyDeclarationTypes = { enabled = true },
    variableTypes = { enabled = false },
  },
}

-- "Move to file" needs a destination, which tsserver leaves to the editor.
local function move_to_file(command, ctx)
  local client = assert(vim.lsp.get_client_by_id(ctx.client_id))
  local action, uri, range = unpack(command.arguments)
  local function move(target)
    client:request("workspace/executeCommand", {
      command = command.command,
      arguments = { action, uri, range, target },
    })
  end
  local file = vim.uri_to_fname(uri)
  client:request("workspace/executeCommand", {
    command = "typescript.tsserverRequest",
    arguments = {
      "getMoveToRefactoringFileSuggestions",
      {
        file = file,
        startLine = range.start.line + 1,
        startOffset = range.start.character + 1,
        endLine = range["end"].line + 1,
        endOffset = range["end"].character + 1,
      },
    },
  }, function(err, result)
    if err or not result then
      return vim.notify(err and err.message or "No move destinations", vim.log.levels.ERROR)
    end
    local new = "Enter new path..."
    vim.ui.select(vim.list_extend({ new }, result.body.files), {
      prompt = "Select move destination:",
      format_item = function(path)
        return vim.fn.fnamemodify(path, ":~:.")
      end,
    }, function(choice)
      if choice == new then
        vim.ui.input({
          prompt = "Enter move destination:",
          default = vim.fs.dirname(file) .. "/",
          completion = "file",
        }, function(path)
          if path and path ~= "" then
            move(path)
          end
        end)
      elseif choice then
        move(choice)
      end
    end)
  end)
end

return {
  cmd = { "vtsls", "--stdio" },
  init_options = { hostInfo = "neovim" },
  filetypes = {
    "javascript",
    "javascriptreact",
    "javascript.jsx",
    "typescript",
    "typescriptreact",
    "typescript.tsx",
  },
  root_dir = function(buf, on_dir)
    local locks = { "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lockb", "bun.lock" }
    local root = vim.fs.root(buf, { locks, { ".git" } })
    local deno_lock = vim.fs.root(buf, { "deno.lock" })
    local deno = vim.fs.root(buf, { "deno.json", "deno.jsonc" })
    -- A Deno project closer than the package manager's belongs to the Deno server.
    if (deno_lock and (not root or #deno_lock > #root)) or (deno and (not root or #deno >= #root)) then
      return
    end
    on_dir(root or vim.fn.getcwd())
  end,
  commands = { ["_typescript.moveToFileRefactoring"] = move_to_file },
  settings = {
    complete_function_calls = true,
    vtsls = {
      enableMoveToFileCodeAction = true,
      autoUseWorkspaceTsdk = true,
      experimental = { maxInlayHintLength = 30, completion = { enableServerSideFuzzyMatch = true } },
    },
    typescript = language,
    javascript = language,
  },
}
