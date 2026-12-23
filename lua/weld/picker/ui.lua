-- Pickers fed by other weld modules, and a small session API over every picker.
local format = require("weld.picker.format")

local M = {}

-- Fields read from the picker.
local fields = {
  source_name = function(s)
    return s.picker.opts.source
  end,
  closed = function(s)
    return s.picker ~= nil and s.picker.closed == true
  end,
  -- every item
  items = function(s)
    local run, ret = s.picker.run, {}
    for i = 1, run:total() do
      ret[i] = run:item(i)
    end
    return ret
  end,
  -- the matching ones, in order
  filtered = function(s)
    return s.picker:items()
  end,
}

local Session = {}

function Session:__index(key)
  if Session[key] then
    return Session[key]
  end
  return fields[key] and fields[key](self)
end

function M.wrap(picker)
  return picker and setmetatable({ picker = picker, gen = 1 }, Session)
end

local function to_item(item)
  return {
    text = item.text,
    file = item.path,
    buf = item.bufnr,
    pos = item.line and { item.line, math.max((item.col or 1) - 1, 0) } or nil,
    end_pos = item.line and item.end_col and { item.line, item.end_col - 1 } or nil,
    cwd = item.root,
    line = item.line_text,
    name = item.name,
    kind = item.kind,
    source_item = item,
  }
end

function Session:set_items(items)
  local root = self.spec.root
  self.converted = vim.tbl_map(function(item)
    local ret = to_item(item)
    ret.cwd = root
    return ret
  end, items)
  self.loading = false
  if self.picker and not self.querying then
    self.keep_query = true
    self.picker:find()
  end
end
Session.set_filtered = Session.set_items

function Session:set_loading(loading)
  self.loading = loading
end

function Session:set_status(status)
  if status then
    vim.notify(status, vim.log.levels.WARN, { title = "Picker" })
  end
end

function Session:is_valid(gen)
  return not self.closed and gen == self.gen
end

-- Cancelled when the query changes or the picker closes.
function Session:track_job(id)
  self.job = id
end

function Session:cancel_job()
  if self.job then
    require("weld.bridge").cancel(self.job)
    self.job = nil
  end
end

function Session:set_query(query)
  local live = self.picker.opts.live
  self.picker.input:set(not live and query or nil, live and query or nil)
  self.picker:find({ refresh = false })
end

function Session:get_selected()
  local item = self.picker:current()
  return item and item.source_item or item
end

function Session:confirm(cmd)
  local actions = { split = "split", vsplit = "vsplit", tabedit = "tab" }
  self.picker:action(actions[cmd] or "confirm")
end

function Session:send_to_quickfix()
  self.picker:action("qflist")
end

function Session:close()
  self.picker:close()
end

function Session:render_preview_now()
  local ctx = self.preview_ctx
  if not ctx then
    return self.picker:show_preview()
  end
  local item = self:get_selected()
  if not item or not item.preview_lines then
    return require("weld.picker.preview").file(ctx)
  end
  ctx.preview:reset()
  ctx.preview:set_lines(item.preview_lines)
  ctx.preview:highlight({ ft = item.preview_ft })
  ctx.preview:loc()
end

local commands = { split = "split", vsplit = "vsplit", tab = "tabedit" }

--- spec: { title, root, mode = "static"|"live", preview = false?, initial_query, on_open(session),
---   on_query(session, query, gen), on_confirm(item, cmd), actions = { [lhs] = { modes, fn(session, item) } } }
--- items: { text, display, path, bufnr, line, col, end_col, highlights = { { from, to, hl } },
---   place = what to show at the right, line_text = show this line of the file, name and kind = show this symbol,
---   preview_lines, preview_ft, ... } with 1-based columns.
--- meta: { name, resume_fn }
function M.open(spec, meta)
  local live = spec.mode == "live"
  local session = setmetatable({ spec = spec, gen = 1, converted = {} }, Session)
  local actions, keys = {}, {}
  local n = 0
  for lhs, action in pairs(spec.actions or {}) do
    n = n + 1
    actions["custom_" .. n] = function(_, item)
      action.fn(session, item and item.source_item)
    end
    keys[lhs] = { "custom_" .. n, mode = action.modes, desc = action.desc }
  end

  session.picker = require("weld.picker.session").open({
    source = meta and meta.name or spec.title,
    title = spec.title,
    cwd = spec.root,
    live = live,
    supports_live = live,
    show_empty = true,
    pattern = not live and spec.initial_query or nil,
    search = live and spec.initial_query or nil,
    layout = spec.preview == false and { preset = "select" } or nil,
    win = { input = { keys = keys }, list = { keys = keys } },
    actions = actions,
    confirm = spec.on_confirm and function(picker, item, action)
      picker:norm(function()
        picker:close()
        if item then
          spec.on_confirm(item.source_item, commands[action.cmd] or "edit")
        end
      end)
    end,
    finder = function(_, ctx)
      if session.keep_query then
        session.keep_query = false
        return session.converted
      end
      if live then
        session:cancel_job()
        session.gen = session.gen + 1
        session.querying = true
        spec.on_query(session, ctx.filter.search, session.gen)
        session.querying = false
      end
      return session.converted
    end,
    format = function(item, picker)
      local source = item.source_item
      if item.name or item.line then
        local row = item.name and format.lsp_symbol({ name = item.name, kind = item.kind }, picker) or format.file(item, picker)
        return item.name and vim.list_extend(row, format.place(item, picker)) or row
      end
      local ret = {}
      for _, hl in ipairs(source.highlights or {}) do
        ret[#ret + 1] = { col = hl[1], end_col = hl[2], hl_group = hl[3] }
      end
      ret[#ret + 1] = { source.display or source.text }
      ret[#ret + 1] = { source.place or "", "WeldMuted", side = "right" }
      return ret
    end,
    preview = function(ctx)
      session.preview_ctx = ctx
      session:render_preview_now()
    end,
    on_close = function()
      session:cancel_job()
    end,
  })
  if not session.picker then
    return
  end
  if spec.on_open then
    spec.on_open(session)
  end
  return session
end

return M
