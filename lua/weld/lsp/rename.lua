-- Derived from inc-rename.nvim (MIT, Jonas Strittmatter): `:IncRename` with live command preview
local M = {}
local api = vim.api

local fetched = false -- references were requested for this command line
local references -- buf -> row -> sorted { start_col, end_col } byte ranges

local function keys(text)
  api.nvim_feedkeys(vim.keycode(text), "n", false)
end

local function warn(msg)
  vim.notify(msg, vim.log.levels.WARN)
end

local function reset()
  fetched, references = false, nil
end

-- Command preview runs synchronously, so only buffers on screen are worth resolving.
local function collect(result, encoding)
  local visible, found, seen = {}, {}, {}
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local buf = api.nvim_win_get_buf(win)
    if vim.bo[buf].modifiable then
      visible[vim.uri_from_bufnr(buf)] = buf
    end
  end
  for _, ref in ipairs(result) do
    local first, last = ref.range.start, ref.range["end"]
    local buf = visible[ref.uri]
    local key = ("%s:%d:%d"):format(ref.uri, first.line, first.character)
    -- lua_ls reports a whole function as a reference to the field it is assigned to.
    if buf and first.line == last.line and not seen[key] then
      seen[key] = true
      local line = api.nvim_buf_get_lines(buf, first.line, first.line + 1, false)[1] or ""
      found[buf] = found[buf] or {}
      found[buf][first.line] = found[buf][first.line] or {}
      table.insert(found[buf][first.line], {
        vim.str_byteindex(line, encoding, first.character, false),
        vim.str_byteindex(line, encoding, last.character, false),
      })
    end
  end
  for _, rows in pairs(found) do
    for _, ranges in pairs(rows) do
      table.sort(ranges, function(a, b)
        return a[1] < b[1]
      end)
    end
  end
  return found
end

local function fetch(buf)
  local win = api.nvim_get_current_win()
  local function in_cmdline()
    return fetched and api.nvim_get_mode().mode:sub(1, 1) == "c"
  end

  for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf, method = "textDocument/prepareRename" })) do
    local params = vim.lsp.util.make_position_params(win, client.offset_encoding)
    client:request("textDocument/prepareRename", params, function(err)
      if err and in_cmdline() then
        reset()
        keys("<C-c>")
        warn(("Cannot rename this element, server '%s' responded with: %s"):format(client.name, err.message))
      end
    end, buf)
  end

  local clients = vim.lsp.get_clients({ bufnr = buf, method = "textDocument/rename" })
  local pending, message = #clients, "Nothing to rename"
  for _, client in ipairs(clients) do
    local params = vim.lsp.util.make_position_params(win, client.offset_encoding)
    params.context = { includeDeclaration = true }
    client:request("textDocument/references", params, function(err, result)
      pending = pending - 1
      if not in_cmdline() or references then
        return
      end
      if result and #result > 0 then
        references = collect(result, client.offset_encoding)
        keys("a<BS>") -- run the preview again now that there is something to show
      else
        message = err and "Error while finding references: " .. err.message or message
        if pending == 0 then
          keys("<C-c>")
          warn(message)
        end
      end
    end, buf)
  end
end

local function preview(opts, ns)
  if not fetched then
    fetched = true
    fetch(api.nvim_get_current_buf())
  end
  local name = opts.args
  if not references or name:find("^%s*$") then
    return 0
  end
  for buf, rows in pairs(references) do
    for row, ranges in pairs(rows) do
      local shift = 0
      for _, range in ipairs(ranges) do
        local col = range[1] + shift
        api.nvim_buf_set_text(buf, row, col, row, range[2] + shift, { name })
        vim.hl.range(buf, ns, "WeldPreview", { row, col }, { row, col + #name })
        shift = shift + #name - (range[2] - range[1])
      end
    end
  end
  return 1
end

local function execute(name)
  reset()
  local client = vim.lsp.get_clients({ bufnr = 0, method = "textDocument/rename" })[1]
  if not client then
    return warn("No active language server with textDocument/rename capability")
  end
  local params = vim.lsp.util.make_position_params(0, client.offset_encoding)
  params.newName = name
  client:request("textDocument/rename", params, function(err, result)
    if err then
      return vim.notify("Error while renaming: " .. err.message, vim.log.levels.ERROR)
    elseif not result or vim.tbl_isempty(result) then
      return warn("Nothing renamed")
    end
    vim.lsp.util.apply_workspace_edit(result, client.offset_encoding)
    local instances, files = 0, 0
    for _, change in pairs(result.documentChanges or result.changes or {}) do
      instances = instances + #(result.documentChanges and (change.edits or {}) or change)
      files = files + 1
    end
    local plural = function(n)
      return n == 1 and "" or "s"
    end
    vim.notify(("Renamed %d instance%s in %d file%s"):format(instances, plural(instances), files, plural(files)))
  end)
end

function M.setup()
  api.nvim_create_user_command("IncRename", function(opts)
    execute(opts.args)
  end, { nargs = 1, addr = "lines", preview = preview, desc = "Rename the symbol under the cursor" })
  api.nvim_create_autocmd("CmdlineLeave", {
    group = api.nvim_create_augroup("WeldIncRename", { clear = true }),
    callback = reset,
  })
end

-- Rename the current file on disk, letting servers update imports first.
function M.rename_file()
  local from = vim.fs.normalize(vim.fn.fnamemodify(api.nvim_buf_get_name(0), ":p"))
  local root = vim.fs.normalize(vim.fn.getcwd(0))
  if not vim.fs.relpath(root, from) then
    root = vim.fs.dirname(from)
  end
  local default = vim.fs.relpath(root, from)
  vim.ui.input({ prompt = "New File Name: ", default = default, completion = "file" }, function(value)
    if not value or value == "" or value == default then
      return
    end
    local to = vim.fs.normalize(vim.fs.joinpath(root, value))
    if vim.uv.fs_lstat(to) then
      return vim.notify("Destination already exists: " .. to, vim.log.levels.ERROR)
    end
    local params = { files = { { oldUri = vim.uri_from_fname(from), newUri = vim.uri_from_fname(to) } } }
    for _, client in ipairs(vim.lsp.get_clients({ method = "workspace/willRenameFiles" })) do
      local reply = client:request_sync("workspace/willRenameFiles", params, 1000)
      if reply and reply.result then
        vim.lsp.util.apply_workspace_edit(reply.result, client.offset_encoding)
      end
    end
    -- Neovim renames the buffer with :saveas, which keeps unsaved edits; it must not autoformat, though.
    local ignore = vim.o.eventignore
    vim.opt.eventignore:append("BufWritePre")
    local ok, err = pcall(vim.lsp.util.rename, from, to)
    vim.o.eventignore = ignore
    if not ok then
      return vim.notify("Failed to rename file: " .. tostring(err), vim.log.levels.ERROR)
    elseif not vim.uv.fs_stat(to) then
      return -- refused; Neovim has already said why
    end
    for _, client in ipairs(vim.lsp.get_clients({ method = "workspace/didRenameFiles" })) do
      client:notify("workspace/didRenameFiles", params)
    end
  end)
end

return M
