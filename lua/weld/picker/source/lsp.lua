-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/source/lsp/init.lua
local api, lsp = vim.api, vim.lsp

local M = {}

-- Names of the symbol kinds by number: other code may replace the strings in `SymbolKind`.
local kinds = {}
for name, number in pairs(lsp.protocol.SymbolKind) do
  if type(number) == "number" then
    kinds[number] = name
  end
end

-- Ask the clients of the buffer; `cb(client, result)` runs in the finder as each one answers.
local function request(ctx, clients, method, params, cb)
  local answers, left, wake = {}, #clients, nil
  for _, client in ipairs(clients) do
    local ok, id = client:request(method, params(client), function(err, result)
      left = left - 1
      if not err and result then
        answers[#answers + 1] = { client, result }
      end
      if wake then
        wake()
      end
    end, ctx.filter.current_buf)
    if ok then
      -- cancelled with the finder, like a process
      ctx.run.procs[{
        kill = function()
          client:cancel_request(id)
        end,
      }] = true
    else
      left = left - 1
    end
  end
  while left > 0 or #answers > 0 do
    if #answers == 0 then
      ctx:await(function(resume)
        wake = resume
      end)
    else
      cb(unpack(table.remove(answers, 1)))
    end
  end
end

local function listed_buffers()
  local ret = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if vim.bo[buf].buflisted and vim.bo[buf].buftype == "" and api.nvim_buf_is_loaded(buf) then
      ret[api.nvim_buf_get_name(buf)] = buf
    end
  end
  return ret
end

-- Flatten a symbol tree; `parent` and `last` draw the hierarchy.
local function to_items(client, results, opts)
  local items = {}
  local function add(result, parent)
    local kind = kinds[result.kind] or "Unknown"
    local at = result.location or { uri = result.uri or opts.uri, range = result.selectionRange or result.range }
    local range = at.range or { start = { line = 0, character = 0 }, ["end"] = { line = 0, character = 0 } }
    local item = {
      kind = kind,
      parent = parent,
      detail = result.detail,
      name = result.name,
      loc = { uri = at.uri, range = range, encoding = client.offset_encoding },
      pos = { range.start.line + 1, range.start.character },
      end_pos = { range["end"].line + 1, range["end"].character },
      file = vim.uri_to_fname(at.uri),
    }
    item.text = kind .. " " .. result.name .. (opts.workspace and " " .. item.file or "")
    if not opts.want or opts.want(kind) then
      items[#items + 1] = item
      parent = item
    end
    for _, child in ipairs(result.children or {}) do
      add(child, parent)
    end
  end
  local root = { root = true }
  for _, result in ipairs(results) do
    add(result, root)
  end
  return items
end

function M.symbols(opts, ctx)
  local buf = ctx.filter.current_buf
  local filter = opts.filter[vim.bo[buf].filetype]
  if filter == nil then
    filter = opts.filter.default
  end
  local method = opts.workspace and "workspace/symbol" or "textDocument/documentSymbol"
  local params = opts.workspace and { query = ctx.filter.search }
    or { textDocument = lsp.util.make_text_document_params(buf) }
  local bufs = listed_buffers()

  return function(cb)
    request(ctx, lsp.get_clients({ bufnr = buf, method = method }), method, function()
      return params
    end, function(client, result)
      local items = to_items(client, result, {
        uri = not opts.workspace and params.textDocument.uri or nil,
        workspace = opts.workspace,
        want = type(filter) == "table" and function(kind)
          return vim.tbl_contains(filter, kind)
        end,
      })
      if not opts.workspace then
        table.sort(items, function(a, b)
          if a.pos[1] == b.pos[1] then
            return a.pos[2] < b.pos[2]
          end
          return a.pos[1] < b.pos[1]
        end)
      end
      local last = {}
      for _, item in ipairs(items) do
        if last[item.parent] then
          last[item.parent].last = nil
        end
        last[item.parent], item.last = item, true
      end
      for _, item in ipairs(items) do
        item.tree = opts.tree
        item.buf = bufs[item.file]
        cb(item)
      end
    end)
  end
end

local function calls(ctx, incoming)
  local buf, win = ctx.filter.current_buf, ctx.filter.current_win
  local prepare = "textDocument/prepareCallHierarchy"
  return function(cb)
    request(ctx, lsp.get_clients({ bufnr = buf, method = prepare }), prepare, function(client)
      return lsp.util.make_position_params(win, client.offset_encoding)
    end, function(client, result)
      for _, res in ipairs(result) do
        local method = incoming and "callHierarchy/incomingCalls" or "callHierarchy/outgoingCalls"
        request(ctx, { client }, method, function()
          return { item = res }
        end, function(_, found)
          local list = {}
          for _, call in ipairs(found) do
            -- one entry per call site
            for _, range in ipairs(incoming and call.fromRanges or {}) do
              list[#list + 1] = vim.tbl_extend("force", call.from, { selectionRange = range })
            end
            list[#list + 1] = call.to
          end
          vim.tbl_map(cb, to_items(client, list, { uri = res.uri }))
        end)
      end
    end)
  end
end

function M.incoming_calls(_, ctx)
  return calls(ctx, true)
end

function M.outgoing_calls(_, ctx)
  return calls(ctx, false)
end

return M
