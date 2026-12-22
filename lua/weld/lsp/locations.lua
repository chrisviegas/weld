-- Derived from snacks.nvim (Apache-2.0, folke): the LSP picker sources and the picker's jump action
local M = {}
local api = vim.api

local OPEN = { edit = "buffer", split = "sbuffer", vsplit = "vert sbuffer", tabedit = "tab sbuffer" }

-- Jump to a quickfix-like item: pushes the jumplist and tagstack and reuses a window of this tab.
function M.jump(item, cmd)
  if api.nvim_get_mode().mode:sub(1, 1) == "i" then
    -- Leaving Insert mode moves the cursor, so jump afterwards.
    vim.cmd.stopinsert()
    return vim.schedule(function()
      M.jump(item, cmd)
    end)
  end
  local current = api.nvim_get_current_buf()
  local empty = vim.bo.buftype == ""
    and vim.bo.filetype == ""
    and api.nvim_buf_get_name(current) == ""
    and api.nvim_buf_line_count(current) == 1
    and api.nvim_get_current_line() == ""
  if not empty then
    vim.cmd("normal! m'")
    local from = vim.fn.getpos(".")
    from[1] = current
    vim.fn.settagstack(api.nvim_get_current_win(), {
      items = { { tagname = vim.fn.expand("<cword>"), from = from } },
    }, "t")
  end

  local buf = vim.fn.bufadd(item.filename)
  vim.bo[buf].buflisted = true
  local open = OPEN[cmd or "edit"]
  if open == "buffer" and buf ~= current then
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      if api.nvim_win_get_buf(win) == buf and api.nvim_win_get_config(win).relative == "" then
        api.nvim_set_current_win(win)
        break
      end
    end
  end
  vim.cmd(("%s %d"):format(open, buf))
  local row = math.max(1, math.min(item.lnum, api.nvim_buf_line_count(0)))
  api.nvim_win_set_cursor(0, { row, math.max(0, (item.col or 1) - 1) })
  vim.cmd("normal! zzzv")
  if empty and api.nvim_buf_is_valid(current) and #vim.fn.win_findbuf(current) == 0 then
    api.nvim_buf_delete(current, { force = true })
  end
end

local function relative(file)
  return vim.fs.relpath(vim.fn.getcwd(), file) or vim.fn.fnamemodify(file, ":~")
end

-- `items` are quickfix-like; `kind` and `name` make a symbol row, otherwise a file row is drawn.
local function pick(title, items)
  local icons = require("weld.icons")
  local rows = vim.tbl_map(function(item)
    local file = relative(item.filename)
    local place = (":%d:%d"):format(item.lnum, item.col)
    local chunks
    if item.name then
      local icon, hl = icons.lsp_kind(item.kind)
      chunks = { { icon .. " ", hl }, { item.name .. "  " }, { file, "WeldPickerDir" }, { place, "WeldPickerLineNr" } }
    else
      local icon, hl = icons.file(file)
      local dir, base = file:match("^(.*/)([^/]*)$")
      chunks = { { icon .. " ", hl }, { dir or "", "WeldPickerDir" }, { base or file }, { place, "WeldPickerLineNr" } }
      chunks[#chunks + 1] = { "  " .. vim.trim(item.text or "") }
    end
    local display, highlights = "", {}
    for _, chunk in ipairs(chunks) do
      if chunk[2] and chunk[1] ~= "" then
        highlights[#highlights + 1] = { #display, #display + #chunk[1], chunk[2] }
      end
      display = display .. chunk[1]
    end
    display = display:gsub("[\r\n]", " ")
    local offset = #chunks[1][1]
    return {
      text = display:sub(offset + 1),
      display = display,
      match_offset = offset,
      highlights = highlights,
      path = item.filename,
      bufnr = vim.fn.bufloaded(item.filename) == 1 and vim.fn.bufnr(item.filename) or nil,
      line = item.lnum,
      col = item.col,
      end_col = item.end_lnum == item.lnum and item.end_col or nil,
      data = { line_text = item.text, item = item },
    }
  end, items)
  require("weld.picker.ui").open({
    title = title,
    root = vim.fn.getcwd(),
    mode = "static",
    on_open = function(session)
      session:set_items(rows)
    end,
    on_confirm = function(row, cmd)
      M.jump(row.data.item, cmd)
    end,
  })
end

-- Nothing: say so. One result: go there. Several: let the user choose with `choose(title, items)`.
local function present(title, items, choose)
  if #items == 0 then
    vim.notify(("No results found for `%s`"):format(title), vim.log.levels.WARN)
  elseif #items == 1 then
    M.jump(items[1])
  else
    choose(title, items)
  end
end

-- Where the request was made; results that merely point back there are dropped.
local function origin()
  local buf = api.nvim_get_current_buf()
  return {
    buf = buf,
    win = api.nvim_get_current_win(),
    file = vim.fs.normalize(api.nvim_buf_get_name(buf)),
    row = api.nvim_win_get_cursor(0)[1],
  }
end

local function moved_on(from)
  return not api.nvim_win_is_valid(from.win)
    or api.nvim_get_current_win() ~= from.win
    or api.nvim_win_get_buf(from.win) ~= from.buf
end

local function to_items(from, result, encoding, items, seen)
  local list = vim.islist(result) and result or { result }
  for _, item in ipairs(vim.lsp.util.locations_to_items(list, encoding)) do
    local here = vim.fs.normalize(item.filename) == from.file
      and item.lnum <= from.row
      and (item.end_lnum or item.lnum) >= from.row
    local key = ("%s:%d:%d"):format(item.filename, item.lnum, item.col)
    if not here and not seen[key] then
      seen[key] = true
      items[#items + 1] = item
    end
  end
end

local function locations(method, title, context)
  return function()
    local from = origin()
    if #vim.lsp.get_clients({ bufnr = from.buf, method = method }) == 0 then
      return present(title, {})
    end
    vim.lsp.buf_request_all(from.buf, method, function(client)
      local params = vim.lsp.util.make_position_params(from.win, client.offset_encoding)
      params.context = context
      return params
    end, function(results)
      if moved_on(from) then
        return
      end
      local items, seen = {}, {}
      for id, res in vim.spairs(results) do
        local client = vim.lsp.get_client_by_id(id)
        if res.result and client then
          to_items(from, res.result, client.offset_encoding, items, seen)
        end
      end
      present(title, items, pick)
    end)
  end
end

M.definitions = locations("textDocument/definition", "Lsp Definitions")
M.references = locations("textDocument/references", "Lsp References", { includeDeclaration = true })
M.implementations = locations("textDocument/implementation", "Lsp Implementations")
M.type_definitions = locations("textDocument/typeDefinition", "Lsp Type Definitions")
M.declarations = locations("textDocument/declaration", "Lsp Declarations")

-- Locations returned by a server command, listed in the trouble panel.
function M.command(client, title, command, arguments)
  local from = origin()
  client:request("workspace/executeCommand", { command = command, arguments = arguments }, function(err, result)
    if err then
      return vim.notify(err.message, vim.log.levels.ERROR)
    end
    if moved_on(from) then
      return
    end
    local items = {}
    to_items(from, result or {}, client.offset_encoding, items, {})
    present(title, items, function(_, list)
      local trouble = require("weld.trouble")
      if trouble.open_items then
        return trouble.open_items(list)
      end
      vim.fn.setqflist({}, " ", { title = title, items = list })
      trouble.open("quickfix")
    end)
  end, from.buf)
end

-- direction: "incoming" | "outgoing"
function M.calls(direction)
  local from, items = origin(), {}
  local incoming = direction == "incoming"
  local title = incoming and "Lsp Incoming Calls" or "Lsp Outgoing Calls"
  local pending = 1
  local function finish()
    pending = pending - 1
    if pending == 0 and not moved_on(from) then
      present(title, items, pick)
    end
  end
  local function add(client, call, range)
    local loc = { uri = call.uri, range = range or call.selectionRange }
    local item = vim.lsp.util.locations_to_items({ loc }, client.offset_encoding)[1]
    item.name, item.kind = call.name, vim.lsp.protocol.SymbolKind[call.kind]
    items[#items + 1] = item
  end
  local function request(client, method, params, cb)
    pending = pending + 1
    local sent = client:request(method, params, function(_, result)
      for _, entry in ipairs(result or {}) do
        cb(entry)
      end
      finish()
    end, from.buf)
    if not sent then
      finish()
    end
  end
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = from.buf, method = "textDocument/prepareCallHierarchy" })) do
    local params = vim.lsp.util.make_position_params(from.win, client.offset_encoding)
    request(client, "textDocument/prepareCallHierarchy", params, function(symbol)
      request(client, "callHierarchy/" .. direction .. "Calls", { item = symbol }, function(call)
        if not incoming then
          return add(client, call.to)
        end
        for _, range in ipairs(call.fromRanges or {}) do
          add(client, call.from, range)
        end
      end)
    end)
  end
  finish()
end

return M
