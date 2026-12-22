local M = {}
local api = vim.api
local lsp = vim.lsp

M.SERVERS = {
  "gopls",
  "basedpyright",
  "ruff",
  "vtsls",
  "eslint",
  "html",
  "cssls",
  "emmet_language_server",
  "tailwindcss",
  "jsonls",
  "yamlls",
  "taplo",
  "dockerls",
  "docker_compose_language_service",
  "marksman",
  "bashls",
  "lua_ls",
  "rust_analyzer",
}

local status = {}

local function mason_path()
  for _, dir in ipairs({ vim.fn.expand("~/.local/share/nvim/mason/bin"), vim.fn.stdpath("data") .. "/mason/bin" }) do
    if vim.fn.isdirectory(dir) == 1 and not vim.list_contains(vim.split(vim.env.PATH, ":"), dir) then
      vim.env.PATH = dir .. ":" .. vim.env.PATH
    end
  end
end

local function enable(name)
  local cmd = lsp.config[name].cmd[1]
  if vim.fn.executable(cmd) ~= 1 then
    status[name] = cmd .. " (missing)"
    return
  end
  local path = vim.fn.exepath(cmd)
  -- A mise shim can exist even when rustup lacks the component.
  if name == "rust_analyzer" and path:find("/mise/shims/", 1, true) then
    status[name] = path .. " (checking)"
    vim.system(
      { path, "--version" },
      { timeout = 3000 },
      vim.schedule_wrap(function(result)
        if result.code == 0 then
          status[name] = path
          lsp.enable(name)
        else
          status[name] = path .. " (unavailable)"
        end
      end)
    )
    return
  end
  status[name] = path
  lsp.enable(name)
end

local function info()
  local lines = { "Attached clients" }
  for _, client in ipairs(lsp.get_clients({ bufnr = 0 })) do
    local caps = {}
    for key, value in pairs(client.server_capabilities) do
      if value and key:match("Provider$") then
        table.insert(caps, (key:gsub("Provider$", "")))
      end
    end
    table.sort(caps)
    table.insert(lines, ("%s (#%d)  %s"):format(client.name, client.id, client.root_dir or "(single file)"))
    table.insert(lines, "  " .. table.concat(caps, ", "))
  end
  if #lines == 1 then
    table.insert(lines, "  None")
  end
  vim.list_extend(lines, { "", "Configured servers" })
  for _, name in ipairs(M.SERVERS) do
    table.insert(lines, ("%-32s %s"):format(name, status[name]))
  end
  lsp.util.open_floating_preview(lines, "plaintext", { border = "rounded", title = " Weld LSP ", wrap = true })
end

local function rename_file(buf)
  local old = api.nvim_buf_get_name(buf)
  if vim.fn.filereadable(old) ~= 1 then
    return vim.notify("Save the file before renaming it", vim.log.levels.WARN)
  end
  vim.ui.input({ prompt = "Rename file to ", default = old, completion = "file" }, function(input)
    if not input or input == "" or not api.nvim_buf_is_valid(buf) or api.nvim_buf_get_name(buf) ~= old then
      return
    end
    local new = vim.fs.normalize(vim.fs.abspath(input))
    if old == new then
      return
    end
    if vim.uv.fs_lstat(new) or vim.fn.bufloaded(new) == 1 then
      return vim.notify("Destination already exists: " .. new, vim.log.levels.WARN)
    end
    local params = { files = { { oldUri = vim.uri_from_fname(old), newUri = vim.uri_from_fname(new) } } }
    local clients = lsp.get_clients({ bufnr = buf })
    local edits = {}
    for _, client in ipairs(clients) do
      if client:supports_method("workspace/willRenameFiles", buf) then
        local reply, err = client:request_sync("workspace/willRenameFiles", params, 3000, buf)
        if not reply or reply.err then
          return vim.notify(client.name .. ": " .. (err or reply.err.message), vim.log.levels.ERROR)
        end
        if reply.result then
          table.insert(edits, { edit = reply.result, encoding = client.offset_encoding })
        end
      end
    end
    for _, change in ipairs(edits) do
      lsp.util.apply_workspace_edit(change.edit, change.encoding)
    end
    local ok, err = pcall(lsp.util.rename, old, new)
    if not ok then
      return vim.notify(tostring(err), vim.log.levels.ERROR)
    end
    if not vim.uv.fs_stat(new) or vim.uv.fs_stat(old) then
      return
    end
    for _, client in ipairs(clients) do
      if client:supports_method("workspace/didRenameFiles", buf) then
        client:notify("workspace/didRenameFiles", params)
      end
    end
  end)
end

local function action(kind)
  return function()
    lsp.buf.code_action({ context = { only = { kind }, diagnostics = {} }, apply = kind ~= "source" })
  end
end

local installed = {}

local function attach(client, buf)
  installed[buf] = installed[buf] or {}
  client.server_capabilities.documentHighlightProvider = false
  local function map(key, fn, desc, method, mode)
    if not method or client:supports_method("textDocument/" .. method, buf) then
      for _, m in ipairs(type(mode) == "table" and mode or { mode or "n" }) do
        vim.keymap.set(m, key, fn, { buffer = buf, desc = desc, silent = true })
        installed[buf][m .. key] = { mode = m, key = key, rhs = fn }
      end
    end
  end
  local function signature()
    lsp.buf.signature_help({ border = "rounded" })
  end
  map("gd", lsp.buf.definition, "Go to definition", "definition")
  map("gr", lsp.buf.references, "References", "references")
  map("gI", lsp.buf.implementation, "Go to implementation", "implementation")
  map("gy", lsp.buf.type_definition, "Go to type definition", "typeDefinition")
  map("gD", lsp.buf.declaration, "Go to declaration", "declaration")
  if client.name ~= "ruff" then
    map("K", function()
      lsp.buf.hover({ border = "rounded" })
    end, "Hover", "hover")
  end
  map("gK", signature, "Signature help", "signatureHelp")
  map("<C-k>", signature, "Signature help", "signatureHelp", "i")
  map("<leader>ca", lsp.buf.code_action, "Code action", "codeAction", { "n", "v" })
  map("<leader>cA", action("source"), "Source action", "codeAction")
  map("<leader>co", function()
    local ts = lsp.get_clients({ bufnr = buf, name = "vtsls" })[1]
    local commands = ts and vim.tbl_get(ts.server_capabilities, "executeCommandProvider", "commands")
    if commands and vim.list_contains(commands, "_typescript.organizeImports") then
      ts:exec_cmd(
        {
          command = "_typescript.organizeImports",
          title = "Organize imports",
          arguments = { api.nvim_buf_get_name(buf) },
        },
        { bufnr = buf }
      )
    else
      action("source.organizeImports")()
    end
  end, "Organize imports", "codeAction")
  map("<leader>cr", lsp.buf.rename, "Rename symbol", "rename")
  map("<leader>cR", function()
    rename_file(buf)
  end, "Rename file")
  local function format()
    require("weld.format").format({ bufnr = buf, async = true })
  end
  map("<leader>cf", format, "Format file", "formatting")
  map("<leader>cf", format, "Format selection", "rangeFormatting", "v")
  map("<leader>cl", "<cmd>WeldLspInfo<cr>", "LSP info")
  if client.name == "vtsls" then
    map("<leader>cM", action("source.addMissingImports.ts"), "Add missing imports")
    map("<leader>cD", action("source.fixAll.ts"), "Fix all")
  end
end

function M.setup(opts)
  mason_path()
  local severity = vim.diagnostic.severity
  vim.diagnostic.config({
    signs = {
      text = {
        [severity.ERROR] = "",
        [severity.WARN] = "",
        [severity.INFO] = "",
        [severity.HINT] = "",
      },
    },
    underline = true,
    update_in_insert = false,
    severity_sort = true,
    virtual_text = { spacing = 4, source = "if_many", prefix = "●" },
    float = { border = "rounded", source = "if_many" },
  })
  lsp.config("*", { root_markers = { ".git" } })
  lsp.config("*", { capabilities = { workspace = { fileOperations = { willRename = true, didRename = true } } } })
  -- Native hints default to off. Never reset a user's toggle when another client attaches.
  local excluded = { python = true, javascript = true, typescript = true, go = true }
  local group = api.nvim_create_augroup("WeldLsp", { clear = true })
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(ev) installed[ev.buf] = nil end,
  })
  api.nvim_create_autocmd("LspDetach", {
    group = group,
    callback = function(ev)
      local buf = ev.buf
      local previous = installed[buf]
      if not previous then return end
      installed[buf] = nil
      for _, client in ipairs(lsp.get_clients({ bufnr = buf })) do
        if client.id ~= ev.data.client_id then attach(client, buf) end
      end
      api.nvim_buf_call(buf, function()
        for id, map in pairs(previous) do
          if not (installed[buf] and installed[buf][id]) then
            local current = vim.fn.maparg(map.key, map.mode, false, true)
            if current.buffer == 1 and (current.callback or current.rhs) == map.rhs then
              vim.keymap.del(map.mode, map.key, { buffer = buf })
            end
          end
        end
      end)
    end,
  })
  api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(ev)
      local client = lsp.get_client_by_id(ev.data.client_id)
      if not client then
        return
      end
      attach(client, ev.buf)
      if
        opts
        and opts.inlay_hints_default
        and not excluded[vim.bo[ev.buf].filetype]
        and not vim.b[ev.buf].weld_hints_initialized
      then
        vim.b[ev.buf].weld_hints_initialized = true
        lsp.inlay_hint.enable(true, { bufnr = ev.buf })
      end
    end,
  })
  api.nvim_create_user_command("WeldLspInfo", info, {})
  api.nvim_create_user_command("WeldLspRestart", "lsp restart", {})
  for _, name in ipairs(M.SERVERS) do
    enable(name)
  end
end

return M
