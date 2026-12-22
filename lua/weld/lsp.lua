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

local rename_ns = api.nvim_create_namespace("weld_rename")

local function rename_symbol(client, buf)
  local origin, old = api.nvim_get_current_win(), vim.fn.expand("<cword>")
  local encoding = client.offset_encoding or "utf-16"
  local params = lsp.util.make_position_params(origin, encoding)
  local input = api.nvim_create_buf(false, true)
  vim.bo[input].bufhidden = "wipe"
  api.nvim_buf_set_lines(input, 0, -1, false, { old })
  local win = api.nvim_open_win(input, true, {
    relative = "cursor", row = 1, col = 0, height = 1,
    width = math.min(math.max(30, vim.fn.strdisplaywidth(old) + 8), vim.o.columns - 2),
    style = "minimal", border = "rounded", title = " Rename ",
  })
  vim.wo[win].winhighlight = "Normal:NormalFloat,FloatBorder:FloatBorder,FloatTitle:FloatTitle"
  local closed, references, prepared = false, {}, nil

  local function active()
    return not closed and api.nvim_buf_is_loaded(buf) and api.nvim_win_is_valid(win)
      and api.nvim_win_is_valid(origin) and api.nvim_win_get_buf(origin) == buf
  end

  local function value()
    return api.nvim_buf_get_lines(input, 0, 1, false)[1] or ""
  end

  local function preview()
    if not active() then return end
    local name = value()
    api.nvim_buf_clear_namespace(buf, rename_ns, 0, -1)
    for _, range in ipairs(references) do
      local row, col, last, finish = unpack(range)
      api.nvim_buf_set_extmark(buf, rename_ns, row, col, {
        end_row = last, end_col = finish, hl_group = "IncSearch", priority = 200,
        strict = false,
      })
      if name ~= old then
        api.nvim_buf_set_extmark(buf, rename_ns, last, finish, {
          virt_text = { { " → " .. name, "Substitute" } }, virt_text_pos = "inline", strict = false,
        })
      end
    end
  end

  local resolved = false
  local function fallback()
    if resolved then return end
    references = {}
    if old ~= "" then
      local pattern = [[\C\<\V]] .. vim.fn.escape(old, "\\") .. [[\>]]
      for i, line in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
        local start = 0
        while start < #line do
          local _, a, b = unpack(vim.fn.matchstrpos(line, pattern, start))
          if a < 0 then break end
          references[#references + 1] = { i - 1, a, i - 1, b }
          start = b
        end
      end
    end
    if #references == 0 and prepared then references = { prepared } end
    preview()
  end

  local function close(confirm, leaving)
    if closed then return end
    local name = confirm and active() and value()
    closed = true
    if api.nvim_buf_is_valid(buf) then api.nvim_buf_clear_namespace(buf, rename_ns, 0, -1) end
    local function finish()
      if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
      if leaving or not api.nvim_win_is_valid(origin) or api.nvim_win_get_buf(origin) ~= buf then return end
      api.nvim_set_current_win(origin)
      if name and name ~= "" and name ~= old then lsp.buf.rename(name) end
    end
    if leaving then
      vim.schedule(finish)
    else
      vim.cmd.stopinsert()
      finish()
    end
  end

  api.nvim_create_autocmd({ "TextChangedI", "TextChanged", "TextChangedP" }, { buffer = input, callback = preview })
  api.nvim_create_autocmd({ "BufLeave", "BufWipeout" }, {
    buffer = input, once = true, callback = function() close(false, true) end,
  })
  for _, key in ipairs({ "<Esc>", "<C-c>", "<CR>" }) do
    vim.keymap.set({ "i", "n" }, key, function() close(key == "<CR>") end, { buffer = input, nowait = true })
  end
  vim.cmd.startinsert({ bang = true })
  fallback()

  local function bytes(range)
    return { vim.range.lsp(buf, range, encoding):to_extmark() }
  end
  if client:supports_method("textDocument/prepareRename", buf) then
    client:request("textDocument/prepareRename", params, function(err, result)
      if not active() or err or not result or result.defaultBehavior then return end
      prepared = bytes(result.range or result)
      local sr, sc, er, ec = unpack(prepared)
      local placeholder = result.placeholder or api.nvim_buf_get_text(buf, sr, sc, er, ec, {})[1]
      local pristine = value() == old
      old = placeholder or old
      if pristine then
        api.nvim_buf_set_lines(input, 0, -1, false, { old })
        api.nvim_win_set_cursor(win, { 1, #old })
      end
      if resolved then preview() else fallback() end
    end, buf)
  end
  if client:supports_method("textDocument/references", buf) then
    local request = vim.tbl_extend("force", params, { context = { includeDeclaration = true } })
    client:request("textDocument/references", request, function(err, result)
      if not active() or err or not result then return end
      local matches = {}
      for _, location in ipairs(result) do
        if location.uri == params.textDocument.uri then matches[#matches + 1] = bytes(location.range) end
      end
      if #matches > 0 then
        resolved, references = true, matches
        preview()
      end
    end, buf)
  end
end

local function open_locations(title, auto_jump_single)
  return function(options)
    local raw = (options and options.items) or {}
    local seen = {}
    local deduped = {}
    for _, it in ipairs(raw) do
      local fname = it.filename
      if (not fname or fname == "") and it.bufnr and api.nvim_buf_is_valid(it.bufnr) then
        fname = api.nvim_buf_get_name(it.bufnr)
      end
      local lnum = it.lnum or 1
      local col = it.col or 1
      local key = string.format("%s:%d:%d", fname or "", lnum, col)
      if fname and fname ~= "" and not seen[key] then
        seen[key] = true
        deduped[#deduped + 1] = {
          filename = vim.fs.normalize(fname),
          bufnr = it.bufnr,
          lnum = lnum,
          col = col,
          text = vim.trim((it.text or ""):gsub("[\r\n]+", " ")),
        }
      end
    end

    if #deduped == 0 then
      vim.notify("No " .. title:lower() .. " found", vim.log.levels.INFO, { title = "weld" })
      return
    end

    if auto_jump_single and #deduped == 1 then
      local target = deduped[1]
      vim.cmd("normal! m'")
      if target.bufnr and api.nvim_buf_is_valid(target.bufnr) then
        api.nvim_win_set_buf(0, target.bufnr)
      else
        vim.cmd("edit " .. vim.fn.fnameescape(target.filename))
      end
      local total = api.nvim_buf_line_count(0)
      local lnum = math.max(1, math.min(target.lnum, total))
      local line_str = api.nvim_buf_get_lines(0, lnum - 1, lnum, false)[1] or ""
      local col0 = math.max(0, math.min(target.col - 1, math.max(0, #line_str - 1)))
      pcall(api.nvim_win_set_cursor, 0, { lnum, col0 })
      pcall(vim.cmd, "normal! zz")
      return
    end

    local ok_root, root_mod = pcall(require, "weld.root")
    local root = (ok_root and type(root_mod.get) == "function" and vim.fs.normalize(root_mod.get()))
      or vim.fs.normalize(vim.uv.cwd() or vim.fn.getcwd())
    local ok_ic, ic = pcall(require, "weld.icons")
    local ui = require("weld.picker.ui")

    local items = {}
    for i, it in ipairs(deduped) do
      local rel = it.filename
      if vim.startswith(rel, root .. "/") then
        rel = rel:sub(#root + 2)
      else
        rel = vim.fn.fnamemodify(rel, ":~")
      end

      local glyph, icon_hl = "󰈙", "WeldPickerDir"
      if ok_ic then
        glyph, icon_hl = ic.file(rel)
      end
      local icon_prefix = glyph .. " "
      local loc_suffix = string.format(":%d:%d  ", it.lnum, it.col)
      local prefix = icon_prefix .. rel .. loc_suffix
      local display = prefix .. it.text

      local hls = { { 0, #icon_prefix, icon_hl } }
      local last_slash = rel:match("^.*()/")
      if last_slash and last_slash > 0 then
        hls[#hls + 1] = { #icon_prefix, #icon_prefix + last_slash, "WeldPickerDir" }
      end
      hls[#hls + 1] = { #icon_prefix + #rel, #prefix, "WeldPickerLineNr" }

      items[i] = {
        text = rel .. loc_suffix .. it.text,
        display = display,
        path = it.filename,
        bufnr = (it.bufnr and api.nvim_buf_is_valid(it.bufnr)) and it.bufnr or nil,
        line = it.lnum,
        col = it.col,
        match_offset = #icon_prefix,
        highlights = hls,
        data = { line_text = it.text },
      }
    end

    ui.open({
      title = title,
      root = root,
      mode = "static",
      on_open = function(session)
        session:set_items(items)
      end,
    })
  end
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
  map("gd", function()
    lsp.buf.definition({ on_list = open_locations("Definitions", true) })
  end, "Go to definition", "definition")
  map("gr", function()
    lsp.buf.references(nil, { on_list = open_locations("References", false) })
  end, "References", "references")
  map("gI", function()
    lsp.buf.implementation({ on_list = open_locations("Implementations", true) })
  end, "Go to implementation", "implementation")
  map("gy", function()
    lsp.buf.type_definition({ on_list = open_locations("Type Definitions", true) })
  end, "Go to type definition", "typeDefinition")
  map("gD", function()
    lsp.buf.declaration({ on_list = open_locations("Declarations", true) })
  end, "Go to declaration", "declaration")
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
  map("<leader>cr", function() rename_symbol(client, buf) end, "Rename symbol", "rename")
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
