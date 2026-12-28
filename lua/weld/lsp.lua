-- Native LSP with LazyVim's keymaps and behaviour; server settings live in lsp/*.lua.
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

-- Filetypes where the user turned inlay hints off.
local NO_HINTS = { python = true, javascript = true, typescript = true, go = true }

local function mason_path()
  for _, dir in ipairs({ vim.fn.expand("~/.local/share/nvim/mason/bin"), vim.fn.stdpath("data") .. "/mason/bin" }) do
    if vim.fn.isdirectory(dir) == 1 and not vim.list_contains(vim.split(vim.env.PATH, ":"), dir) then
      vim.env.PATH = dir .. ":" .. vim.env.PATH
    end
  end
end

local commands = {}

-- `cmd` for servers that a project may ship in its own node_modules, as nvim-lspconfig runs them.
---@param env? table<string, string>
function M.project_cmd(cmd, env)
  local function start(dispatchers, config)
    local argv = vim.list_slice(cmd)
    local bin = config and config.root_dir and vim.fs.joinpath(config.root_dir, "node_modules/.bin", cmd[1])
    if bin and vim.fn.executable(bin) == 1 then
      argv[1] = bin
    end
    return lsp.rpc.start(argv, dispatchers, { env = env })
  end
  commands[start] = cmd
  return start
end

function M.executable(config)
  return (commands[config.cmd] or config.cmd)[1]
end

-- `markers` plus every file of `names` above `file` that mentions `field`.
function M.markers_with_field(markers, names, field, file)
  markers = vim.list_slice(markers)
  for _, path in ipairs(vim.fs.find(names, { path = vim.fs.dirname(file), upward = true, type = "file" })) do
    local ok, lines = pcall(vim.fn.readfile, path)
    if ok and table.concat(lines, "\n"):find(field, 1, true) then
      markers[#markers + 1] = vim.fs.basename(path)
    end
  end
  return markers
end

local function action(kind)
  return function()
    lsp.buf.code_action({ apply = true, context = { only = { kind }, diagnostics = {} } })
  end
end

local function goto_location(name)
  return function()
    require("weld.lsp.locations")[name]()
  end
end

local function calls(direction)
  return function()
    local picker = require("weld.picker")
    local open = picker.lsp_calls or require("weld.lsp.locations").calls
    open(direction)
  end
end

local function can_organize_imports(buf)
  local kinds = {}
  for _, client in ipairs(lsp.get_clients({ bufnr = buf })) do
    local provider = client.server_capabilities.codeActionProvider
    vim.list_extend(kinds, type(provider) == "table" and provider.codeActionKinds or {})
    for _, reg in ipairs(client.dynamic_capabilities:get("codeActionProvider", { bufnr = buf }) or {}) do
      vim.list_extend(kinds, vim.tbl_get(reg, "registerOptions", "codeActionKinds") or {})
    end
  end
  return vim.iter(kinds):any(function(kind)
    return kind:find("^source%.organizeImports%.?") ~= nil
  end)
end

local function vtsls_command(title, command, arguments)
  return function()
    local client = lsp.get_clients({ bufnr = 0, name = "vtsls" })[1]
    if client then
      require("weld.lsp.locations").command(client, title, command, arguments())
    end
  end
end

-- `border` keeps Neovim from writing the signature's title into the text; weld.lsp.look replaces it.
local DOCS = { border = "rounded", max_height = 20, max_width = 120 }

local function signature_help()
  lsp.buf.signature_help(DOCS)
end

-- { lhs, rhs, desc, mode?, has? = method(s), server?, enabled?, nowait?, expr? }; the first match for a key wins.
local KEYS = {
  {
    "gD",
    vtsls_command("Source Definition", "typescript.goToSourceDefinition", function()
      local params = lsp.util.make_position_params(0, "utf-16")
      return { params.textDocument.uri, params.position }
    end),
    "Goto Source Definition",
    server = "vtsls",
  },
  {
    "gR",
    vtsls_command("File References", "typescript.findAllFileReferences", function()
      return { vim.uri_from_bufnr(0) }
    end),
    "File References",
    server = "vtsls",
  },
  { "<leader>cM", action("source.addMissingImports.ts"), "Add missing imports", server = "vtsls" },
  { "<leader>cu", action("source.removeUnused.ts"), "Remove unused imports", server = "vtsls" },
  { "<leader>cD", action("source.fixAll.ts"), "Fix all diagnostics", server = "vtsls" },
  {
    "<leader>cV",
    function()
      local client = lsp.get_clients({ bufnr = 0, name = "vtsls" })[1]
      if client then
        local command = { title = "Select TypeScript Version", command = "typescript.selectTypeScriptVersion" }
        client:exec_cmd(command, { bufnr = 0 })
      end
    end,
    "Select TS workspace version",
    server = "vtsls",
  },
  {
    "<leader>cl",
    function()
      require("weld.lsp.config").pick()
    end,
    "Lsp Info",
  },
  { "gd", goto_location("definitions"), "Goto Definition", has = "textDocument/definition" },
  { "gr", goto_location("references"), "References", nowait = true },
  { "gI", goto_location("implementations"), "Goto Implementation" },
  { "gy", goto_location("type_definitions"), "Goto T[y]pe Definition" },
  { "gD", goto_location("declarations"), "Goto Declaration" },
  { "gai", calls("incoming"), "C[a]lls Incoming", has = "callHierarchy/incomingCalls" },
  { "gao", calls("outgoing"), "C[a]lls Outgoing", has = "callHierarchy/outgoingCalls" },
  {
    "K",
    function()
      lsp.buf.hover(DOCS)
    end,
    "Hover",
  },
  { "gK", signature_help, "Signature Help", has = "textDocument/signatureHelp" },
  { "<C-k>", signature_help, "Signature Help", mode = "i", has = "textDocument/signatureHelp" },
  {
    "<leader>ca",
    function()
      lsp.buf.code_action()
    end,
    "Code Action",
    mode = { "n", "x" },
    has = "textDocument/codeAction",
  },
  {
    "<leader>cc",
    function()
      lsp.codelens.run()
    end,
    "Run Codelens",
    mode = { "n", "x" },
    has = "textDocument/codeLens",
  },
  {
    "<leader>cC",
    function()
      lsp.codelens.enable(true, { bufnr = 0 })
    end,
    "Refresh & Display Codelens",
    has = "textDocument/codeLens",
  },
  {
    "<leader>cR",
    function()
      require("weld.lsp.rename").rename_file()
    end,
    "Rename File",
    has = { "workspace/didRenameFiles", "workspace/willRenameFiles" },
  },
  {
    "<leader>cr",
    function()
      return ":IncRename " .. vim.fn.expand("<cword>")
    end,
    "Rename",
    expr = true,
    has = "textDocument/rename",
  },
  { "<leader>cA", action("source"), "Source Action", has = "textDocument/codeAction" },
  {
    "<leader>co",
    action("source.organizeImports"),
    "Organize Imports",
    has = "textDocument/codeAction",
    enabled = can_organize_imports,
  },
}

local function applies(key, buf)
  local methods = type(key.has) == "table" and key.has or { key.has or false }
  local matches = vim.iter(methods):any(function(method)
    return #lsp.get_clients({ bufnr = buf, name = key.server, method = method or nil }) > 0
  end)
  return matches and (not key.enabled or key.enabled(buf))
end

local installed = {} -- buf -> "<mode><lhs>" -> KEYS entry

-- Bring the buffer's maps in line with what its clients can do right now.
local function update_keys(buf)
  if not api.nvim_buf_is_loaded(buf) then
    return
  end
  local old, new = installed[buf] or {}, {}
  for _, key in ipairs(KEYS) do
    local modes = type(key.mode) == "table" and key.mode or { key.mode or "n" }
    if not new[modes[1] .. key[1]] and applies(key, buf) then
      for _, mode in ipairs(modes) do
        new[mode .. key[1]] = key
        vim.keymap.set(mode, key[1], key[2], {
          buffer = buf,
          desc = key[3],
          silent = true,
          nowait = key.nowait,
          expr = key.expr,
        })
      end
    end
  end
  for id, key in pairs(old) do
    if not new[id] then
      local mode = id:sub(1, 1)
      local map = api.nvim_buf_call(buf, function()
        return vim.fn.maparg(key[1], mode, false, true)
      end)
      if map.buffer == 1 and map.callback == key[2] then
        vim.keymap.del(mode, key[1], { buffer = buf })
      end
    end
  end
  installed[buf] = next(new) and new or nil
end

local function fold(buf)
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local wo = vim.wo[win][0]
    -- Leave a fold method somebody chose alone (markers, manual, a diff).
    if wo.foldmethod == "expr" or wo.foldmethod == vim.go.foldmethod then
      wo.foldmethod = "expr"
      wo.foldexpr = "v:lua.vim.lsp.foldexpr()"
    end
  end
end

local done = {} -- "<client>:<buf>:<method>"

-- Runs on attach and again whenever a server registers more capabilities.
local function refresh(client, buf)
  if not api.nvim_buf_is_loaded(buf) then
    return
  end
  update_keys(buf)
  local function once(method, fn)
    local id = ("%d:%d:%s"):format(client.id, buf, method)
    if not done[id] and client:supports_method(method, buf) then
      done[id] = true
      fn()
    end
  end
  once("textDocument/inlayHint", function()
    if vim.bo[buf].buftype == "" and not NO_HINTS[vim.bo[buf].filetype] then
      lsp.inlay_hint.enable(true, { bufnr = buf })
    end
  end)
  once("textDocument/foldingRange", function()
    fold(buf)
  end)
end

-- Say once per filetype which server is missing instead of failing silently.
local function report_missing(buf)
  local ft = vim.bo[buf].filetype
  if vim.bo[buf].buftype ~= "" then
    return
  end
  for _, name in ipairs(M.SERVERS) do
    local config = lsp.config[name]
    local bin = M.executable(config)
    if vim.list_contains(config.filetypes, ft) and vim.fn.executable(bin) ~= 1 then
      local install = require("weld.health").install_hint(bin)
      local msg = ("%s: `%s` is not installed (%s). See :WeldTools"):format(ft, bin, install)
      vim.notify_once(msg, vim.log.levels.WARN)
    end
  end
end

-- A mise shim exists even when rustup lacks the component, and starting it would fail.
local function enable_rust_analyzer()
  local path = vim.fn.exepath("rust-analyzer")
  if path:find("/mise/shims/", 1, true) then
    vim.system({ path, "--version" }, { timeout = 3000 }, function(res)
      if res.code == 0 then
        vim.schedule(function()
          lsp.enable("rust_analyzer")
        end)
      end
    end)
  elseif path ~= "" then
    lsp.enable("rust_analyzer")
  end
end

function M.setup()
  mason_path()
  local severity = vim.diagnostic.severity
  vim.diagnostic.config({
    underline = true,
    update_in_insert = false,
    virtual_text = { spacing = 4, source = "if_many", prefix = "●" },
    float = require("weld.lsp.look").float,
    severity_sort = true,
    signs = {
      text = {
        [severity.ERROR] = " ",
        [severity.WARN] = " ",
        [severity.HINT] = " ",
        [severity.INFO] = " ",
      },
    },
  })
  lsp.config("*", { capabilities = { workspace = { fileOperations = { didRename = true, willRename = true } } } })

  local register = lsp.handlers["client/registerCapability"]
  lsp.handlers["client/registerCapability"] = function(err, res, ctx)
    local ret = register(err, res, ctx)
    vim.schedule(function()
      local client = lsp.get_client_by_id(ctx.client_id)
      for buf in pairs(client and client.attached_buffers or {}) do
        refresh(client, buf)
      end
    end)
    return ret
  end

  local group = api.nvim_create_augroup("WeldLsp", { clear = true })
  api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(ev)
      local client = lsp.get_client_by_id(ev.data.client_id)
      if client then
        refresh(client, ev.buf)
      end
    end,
  })
  api.nvim_create_autocmd("LspDetach", {
    group = group,
    callback = function(ev)
      for id in pairs(done) do
        if vim.startswith(id, ("%d:%d:"):format(ev.data.client_id, ev.buf)) then
          done[id] = nil
        end
      end
      -- Neovim 0.12 forgets the pulled diagnostics of a client that goes away, e.g. on `:lsp restart`.
      local client = vim.lsp.get_client_by_id(ev.data.client_id)
      local pulled = client and ("nvim.lsp.%s.%d."):format(client.name, client.id)
      for ns, meta in pairs(pulled and vim.diagnostic.get_namespaces() or {}) do
        if vim.startswith(meta.name, pulled) then
          vim.diagnostic.reset(ns, ev.buf)
        end
      end
      -- The client still counts as attached inside the event.
      vim.schedule(function()
        update_keys(ev.buf)
      end)
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(ev)
      installed[ev.buf] = nil
    end,
  })
  api.nvim_create_autocmd("FileType", {
    group = group,
    callback = function(ev)
      report_missing(ev.buf)
    end,
  })

  require("weld.lsp.look").setup()
  require("weld.lsp.rename").setup()
  api.nvim_create_user_command("WeldLspInfo", function()
    require("weld.lsp.config").pick()
  end, { desc = "Lsp Info" })
  api.nvim_create_user_command("WeldLspRestart", "lsp restart", {})
  api.nvim_create_user_command("LazyDev", function()
    require("weld.lsp.lazydev").info()
  end, { desc = "Libraries lua_ls sees" })
  api.nvim_create_user_command("WeldTools", "checkhealth weld", { desc = "External tools weld needs" })
  api.nvim_create_user_command("WeldSchemaStoreUpdate", function()
    require("weld.schemastore").update()
  end, { desc = "Download and cache latest SchemaStore JSON catalog" })

  lsp.enable(vim.tbl_filter(function(name)
    return name ~= "rust_analyzer"
  end, M.SERVERS))
  enable_rust_analyzer()
end

return M
