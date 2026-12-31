-- Derived from trouble.nvim (Apache-2.0, folke)
-- Diagnostics, quickfix, LSP, todo and picker results as a foldable tree with live preview.
local M = {}

local api, fn, uv = vim.api, vim.fn, vim.uv
local NS = api.nvim_create_namespace("weld_trouble")
local PREVIEW_NS = api.nvim_create_namespace("weld_trouble_preview")

local ICONS = {
  indent = {
    top = "│ ",
    middle = "├╴",
    last = "└╴",
    fold_open = " ",
    fold_closed = " ",
    ws = "  ",
  },
  folder_closed = " ",
  folder_open = " ",
  kinds = {
    Array = " ",
    Boolean = "󰨙 ",
    Class = " ",
    Constant = "󰏿 ",
    Constructor = " ",
    Enum = " ",
    EnumMember = " ",
    Event = " ",
    Field = " ",
    File = " ",
    Function = "󰊕 ",
    Interface = " ",
    Key = " ",
    Method = "󰊕 ",
    Module = " ",
    Namespace = "󰦮 ",
    Null = " ",
    Number = "󰎠 ",
    Object = " ",
    Operator = " ",
    Package = " ",
    Property = " ",
    String = " ",
    Struct = "󰆼 ",
    TypeParameter = " ",
    Variable = "󰀫 ",
  },
}

local FOLDS = { foldcolumn = "0", foldenable = false, foldlevel = 99, foldmethod = "manual" }
local PANEL_WO = {
  cursorcolumn = false,
  cursorline = true,
  cursorlineopt = "both",
  fillchars = "eob: ",
  list = false,
  number = false,
  relativenumber = false,
  signcolumn = "no",
  spell = false,
  winbar = "",
  statuscolumn = "",
  winfixheight = true,
  winfixwidth = true,
  winhighlight = "Normal:TroubleNormal,NormalNC:TroubleNormalNC,EndOfBuffer:TroubleNormal",
  wrap = false,
}

---------------------------------------------------------------------------------------------------
-- Modes
---------------------------------------------------------------------------------------------------

local FILE_GROUP = { { "filename", format = "{file_icon} {filename} {count}" } }

local modes = {
  diagnostics = {
    desc = "diagnostics",
    events = { "DiagnosticChanged", "BufEnter" },
    source = "diagnostics",
    groups = { { "directory" }, { "filename", format = "{file_icon} {basename} {count}" } },
    sort = { "severity", "filename", "pos", "message" },
    format = "{severity_icon} {message:md} {item.source} {code} {pos}",
  },
  qflist = {
    desc = "Quickfix List",
    events = { "QuickFixCmdPost", { event = "TextChanged", main = true } },
    source = "qflist",
    groups = FILE_GROUP,
    sort = { "severity", "filename", "pos", "message" },
    format = "{severity_icon|item.type:DiagnosticSignWarn} {text:ts} {pos}",
  },
  loclist = {
    mode = "qflist",
    desc = "Location List",
    events = { "BufEnter", { event = "TextChanged", main = true } },
    source = "loclist",
  },
  todo = {
    desc = "Todo",
    events = { "BufEnter", "BufWritePost" },
    source = "todo",
    groups = { { "tag", format = "{todo_icon} {tag}" }, FILE_GROUP[1] },
    sort = { { buf = 0 }, "filename", "pos", "message" },
    format = "{todo_icon} {text} {pos}",
  },
  picker = {
    desc = "Picker results",
    source = "picker",
    title = "{hl:Title}Picker{hl} {count}",
    groups = FILE_GROUP,
    sort = { "filename", "pos" },
    format = "{text:ts} {pos}",
  },
  picker_files = {
    desc = "Picker files",
    source = "picker",
    title = "{hl:Title}Picker{hl} {count}",
    sort = { "filename", "pos" },
    format = "{file_icon} {filename}",
  },
  lsp_document_symbols = {
    title = "{hl:Title}Document Symbols{hl} {count}",
    desc = "document symbols",
    events = {
      "BufEnter",
      { event = "TextChanged", main = true },
      { event = "CursorMoved", main = true },
      { event = "LspAttach", main = true },
    },
    source = "document_symbols",
    groups = FILE_GROUP,
    sort = { "filename", "pos", "text" },
    format = "{kind_icon} {symbol.name} {text:Comment} {pos}",
  },
  symbols = {
    mode = "lsp_document_symbols",
    desc = "document symbols",
    focus = false,
    win = { position = "right" },
    filter = {
      -- lua_ls uses Package for control flow structures
      ["not"] = { ft = "lua", kind = "Package" },
      any = {
        ft = { "help", "markdown" },
        kind = {
          "Class",
          "Constructor",
          "Enum",
          "Field",
          "Function",
          "Interface",
          "Method",
          "Module",
          "Namespace",
          "Package",
          "Property",
          "Struct",
          "Trait",
        },
      },
    },
  },
  lsp_base = {
    events = { "BufEnter", { event = "CursorHold", main = true }, { event = "LspAttach", main = true } },
    groups = FILE_GROUP,
    sort = { "filename", "pos", "text" },
    format = "{text:ts} ({item.client}) {pos}",
    params = { include_current = false },
  },
  lsp = {
    desc = "LSP definitions, references, implementations, type definitions, and declarations",
    win = { position = "right" },
    sections = {
      "lsp_definitions",
      "lsp_references",
      "lsp_implementations",
      "lsp_type_definitions",
      "lsp_declarations",
      "lsp_incoming_calls",
      "lsp_outgoing_calls",
    },
  },
}
modes.quickfix = modes.qflist

local function camel(str, sep)
  return table.concat(
    vim.tbl_map(function(part)
      return part:sub(1, 1):upper() .. part:sub(2)
    end, vim.split(str, "[%.%-%_]")),
    sep or ""
  )
end

for _, name in ipairs({ "definitions", "references", "implementations", "type_definitions", "declarations" }) do
  modes["lsp_" .. name] = {
    auto_jump = true,
    mode = "lsp_base",
    title = "{hl:Title}" .. camel(name, " ") .. "{hl} {count}",
    source = name,
    desc = camel(name, " "):lower(),
  }
end
for _, name in ipairs({ "incoming_calls", "outgoing_calls" }) do
  modes["lsp_" .. name] = {
    mode = "lsp_base",
    title = "{hl:Title}" .. camel(name, " ") .. "{hl} {count}",
    desc = camel(name, " "),
    source = name,
    format = "{kind_icon} {text:ts} {pos} {hl:Title}{item.client:Title}{hl}",
  }
end

local DEFAULTS = {
  auto_close = false,
  auto_preview = true,
  auto_refresh = true,
  auto_jump = false,
  focus = false,
  restore = true,
  follow = true,
  indent_guides = true,
  max_items = 200,
  multiline = true,
  pinned = false,
  warn_no_results = true,
  open_no_results = false,
  win = {},
  preview = { type = "main", scratch = true },
}

local function mode_names()
  local out = {}
  for name, mode in pairs(modes) do
    if mode.source or mode.mode or mode.sections then
      out[#out + 1] = name
    end
  end
  table.sort(out)
  return out
end

--- Merge option layers, expanding each `mode` into the modes it inherits from.
local function resolve(...)
  local layers, first, seen = { DEFAULTS }, nil, {}
  for i = 1, select("#", ...) do
    local opts = select(i, ...)
    opts = type(opts) == "string" and { mode = opts } or opts
    if opts then
      table.insert(layers, opts)
      local at = #layers
      while opts.mode and not seen[opts.mode] do
        first = first or opts.mode
        seen[opts.mode] = true
        opts = modes[opts.mode] or {}
        table.insert(layers, at, opts)
      end
    end
  end
  local ret = vim.tbl_deep_extend("force", {}, unpack(layers))
  ret.mode = first
  return ret
end

local function notify(msg, level)
  vim.notify(type(msg) == "table" and table.concat(msg, "\n") or msg, vim.log.levels[level or "WARN"], { title = "Trouble" })
end

local function noautocmd(f)
  local saved = vim.o.eventignore
  vim.o.eventignore = "all"
  local ok, err = pcall(f)
  vim.o.eventignore = saved
  if not ok then
    error(err, 0)
  end
end

local function throttle(ms, f)
  local pending, last = false, 0
  return function()
    if not pending then
      pending = true
      vim.defer_fn(function()
        pending, last = false, uv.now()
        f()
      end, math.max(0, ms - (uv.now() - last)))
    end
  end
end

---------------------------------------------------------------------------------------------------
-- Items
---------------------------------------------------------------------------------------------------

local Item = {}
-- Fields of the source's own item (severity, text, kind...) and dotted paths read through.
Item.__index = function(self, key)
  local inner = rawget(self, "item")
  if inner and inner[key] ~= nil then
    return inner[key]
  end
  if type(key) == "string" and key:find(".", 1, true) then
    return vim.tbl_get(self, unpack(vim.split(key, ".", { plain = true })))
  end
end

local function new_item(item)
  item.pos = { math.max(item.pos and item.pos[1] or 1, 1), math.max(item.pos and item.pos[2] or 0, 0) }
  local stop = item.end_pos or {}
  item.end_pos = { stop[1] or item.pos[1], stop[2] or item.pos[2] }
  item.item = item.item or {}
  if not item.filename then
    item.filename = api.nvim_buf_get_name(item.buf)
    if item.filename == "" then
      item.filename = "[buffer:" .. item.buf .. "]"
    end
  end
  item.filename = vim.fs.normalize(item.filename)
  item.dirname, item.basename = item.filename:match("^(.*)/([^/]*)$")
  item.dirname, item.basename = item.dirname or "", item.basename or item.filename
  setmetatable(item, Item)
  item.id = item.id
    or table.concat({
      item.source,
      item.filename,
      item.pos[1],
      item.pos[2],
      item.end_pos[1],
      item.end_pos[2],
      item["item.source"] or "",
      item.severity or "",
      tostring(item.code or ""),
    }, ":")
  return item
end

local function item_lang(item)
  local ft
  if item.buf and api.nvim_buf_is_loaded(item.buf) then
    ft = vim.bo[item.buf].filetype
  else
    ft = vim.filetype.match({ filename = item.filename })
  end
  return ft and ft ~= "" and vim.treesitter.language.get_lang(ft) or nil
end

---------------------------------------------------------------------------------------------------
-- Filter and sort
---------------------------------------------------------------------------------------------------

local function overlaps(pos, range)
  return pos[1] >= range.pos[1] and pos[1] <= range.end_pos[1]
end

local matches

local FILTERS = {
  buf = function(item, buf, main)
    if buf == 0 then
      return main ~= nil and (main.filename == item.filename or main.buf == item.buf)
    end
    return item.buf == buf
  end,
  ft = function(item, fts)
    local ft = item.buf and api.nvim_buf_is_valid(item.buf) and vim.bo[item.buf].filetype
    return ft and vim.tbl_contains(type(fts) == "table" and fts or { fts }, ft) or false
  end,
  range = function(item, _, main)
    return main ~= nil and main.buf == item.buf and overlaps(main.cursor, item.range or item)
  end,
  ["not"] = function(item, filter, main)
    return not matches(item, filter, main)
  end,
  any = function(item, any, main)
    for key, filter in pairs(any) do
      if matches(item, type(key) == "string" and { [key] = filter } or filter, main) then
        return true
      end
    end
    return false
  end,
}

function matches(item, filter, main)
  if vim.islist(filter) then
    for _, each in ipairs(filter) do
      if not matches(item, each, main) then
        return false
      end
    end
    return true
  end
  for key, want in pairs(filter) do
    local ok
    if FILTERS[key] then
      ok = FILTERS[key](item, want, main)
    elseif type(want) == "table" then
      ok = vim.tbl_contains(want, item[key])
    else
      ok = item[key] == want
    end
    if not ok then
      return false
    end
  end
  return true
end

local function sort_items(items, fields, main)
  local keys = {}
  for _, item in ipairs(items) do
    local key = {}
    for i, field in ipairs(fields) do
      if type(field) == "table" then
        key[i] = matches(item, field, main) and 0 or 1
      elseif field == "pos" then
        key[i] = (item.pos[1] + item.end_pos[1]) * 1000000 + (item.pos[2] + item.end_pos[2]) * 1000
      else
        key[i] = item[field] or false
      end
    end
    keys[item] = key
  end
  table.sort(items, function(a, b)
    local x, y = keys[a], keys[b]
    for i = 1, #fields do
      if x[i] ~= y[i] then
        if not x[i] or not y[i] then
          return x[i] and true or false
        end
        return x[i] < y[i]
      end
    end
    return false
  end)
end

---------------------------------------------------------------------------------------------------
-- Tree
---------------------------------------------------------------------------------------------------

local Node = {}
Node.__index = Node

local function new_node(node)
  node.children, node.index = {}, {}
  node.id = node.id or node.item and node.item.id
  return setmetatable(node, Node)
end

function Node:add(node)
  while node.id and self.index[node.id] do
    node.id = node.id .. "_"
  end
  self.index[node.id] = node
  node.parent = self
  self.children[#self.children + 1] = node
  return node
end

function Node:depth()
  return self.parent and self.parent:depth() + 1 or 0
end

function Node:degree()
  local degree = 0
  for _, child in ipairs(self.children) do
    degree = math.max(degree, child:degree())
  end
  return degree + 1
end

function Node:count()
  if not self._count then
    self._count = not self.group and self.item and 1 or 0
    for _, child in ipairs(self.children) do
      self._count = self._count + child:count()
    end
  end
  return self._count
end

function Node:first_item()
  if not self.group and self.item then
    return self.item
  end
  for _, child in ipairs(self.children) do
    local item = child:first_item()
    if item then
      return item
    end
  end
end

function Node:delete()
  local parent = self.parent
  if not parent then
    return
  end
  parent.children = vim.tbl_filter(function(child)
    return child ~= self
  end, parent.children)
  parent.index[self.id] = nil
  local up = parent
  while up do
    up._count, up = nil, up.parent
  end
  if parent:count() == 0 then
    parent:delete()
  end
end

local function is_dir_node(node)
  return node.item ~= nil and node.item.source == "fs"
end

local function group_by_directory(item, root, group)
  local directory, parent = "", root
  for _, part in ipairs(vim.split(item.dirname, "/", { plain = true })) do
    directory = directory .. part .. "/"
    local id = root.id .. "#" .. directory
    local child = parent.index[id]
    if not child then
      child = parent:add(new_node({
        id = id,
        group = group,
        item = new_item({ filename = directory, source = "fs", id = id, item = { directory = directory } }),
      }))
    end
    parent = child
  end
  return parent
end

local function group_by_fields(item, parent, group)
  local values = {}
  for i, field in ipairs(group.fields) do
    values[i] = tostring(item[field])
  end
  local id = parent.id .. "#" .. (#values > 0 and table.concat(values, "|") or group.format)
  return parent.index[id] or parent:add(new_node({ id = id, item = item, group = group }))
end

--- Merge chains of directories with a single subdirectory.
local function collapse(node)
  if is_dir_node(node) and #node.children == 1 and is_dir_node(node.children[1]) then
    node.children[1].parent = node.parent
    return collapse(node.children[1])
  end
  for i, child in ipairs(node.children) do
    node.children[i] = collapse(child)
  end
  return node
end

local function build_tree(items, section)
  local root, leaves, order = new_node({ id = "$root" }), {}, {}
  for i = 1, math.min(#items, section.max_items) do
    local node = root
    for _, group in ipairs(section.groups) do
      node = (group.directory and group_by_directory or group_by_fields)(items[i], node, group)
    end
    if not leaves[node] then
      leaves[node] = {}
      order[#order + 1] = node
    end
    table.insert(leaves[node], items[i])
  end
  for _, group_node in ipairs(order) do
    local nodes = {}
    for _, item in ipairs(leaves[group_node]) do
      nodes[item] = new_node({ item = item })
    end
    for _, item in ipairs(leaves[group_node]) do
      local parent = item.parent
      while parent and not nodes[parent] do
        parent = parent.parent
      end
      (parent and nodes[parent] or group_node):add(nodes[item])
    end
  end
  return collapse(root)
end

---------------------------------------------------------------------------------------------------
-- Formatting
---------------------------------------------------------------------------------------------------

local FORMATTERS = {
  pos = function(ctx)
    return ("[%d, %d]"):format(ctx.item.pos[1], ctx.item.pos[2] + 1)
  end,
  code = function(ctx)
    local code = ctx.item.code
    if code and code ~= vim.NIL then
      return ("(%s)"):format(code), "TroubleCode"
    end
  end,
  severity = function(ctx)
    local name = vim.diagnostic.severity[ctx.item.severity or 1] or "OTHER"
    return name, "Diagnostic" .. camel(name:lower())
  end,
  severity_icon = function(ctx)
    local severity = ctx.item.severity or 1
    local name = vim.diagnostic.severity[severity]
    if not name then
      return
    end
    name = camel(name:lower())
    local signs = vim.diagnostic.config().signs
    signs = type(signs) == "function" and signs(0, 0) or signs
    local text = type(signs) == "table" and signs.text and signs.text[severity]
    return (text or name:sub(1, 1)):gsub("%S$", "%0 "), "DiagnosticSign" .. name
  end,
  file_icon = function(ctx)
    local icon, hl = require("weld.icons").file(ctx.item.filename)
    return icon .. " ", hl
  end,
  count = function(ctx)
    return (" %d "):format(ctx.node:count())
  end,
  filename = function(ctx)
    return fn.fnamemodify(ctx.item.filename, ":p:~:.")
  end,
  dirname = function(ctx)
    return fn.fnamemodify(ctx.item.dirname, ":p:~:.")
  end,
  filter = function(ctx)
    return (vim.inspect(ctx.item.filter):gsub("%s+", " ")), "ts.lua"
  end,
  kind_icon = function(ctx)
    local icon = ICONS.kinds[ctx.item.kind]
    if icon then
      return icon, "TroubleIcon" .. ctx.item.kind
    end
  end,
  directory = function(ctx)
    local parent = ctx.node.parent and ctx.node.parent.item
    local directory = ctx.item.directory
    if parent and parent.directory then
      return directory:sub(#parent.directory + 1), "TroubleDirectory"
    end
    return fn.fnamemodify(directory, ":~"), "TroubleDirectory"
  end,
  directory_icon = function(ctx)
    return ctx.node.folded and ICONS.folder_closed or ICONS.folder_open, "TroubleIconDirectory"
  end,
  todo_icon = function(ctx)
    return require("weld.todo").icon(ctx.item.tag), "TodoFg" .. ctx.item.tag
  end,
}

--- "{field:hl} text {a|b}" -> list of { text, hl }. The first alternative that exists wins.
local function format(template, ctx)
  local out, hl = {}, nil
  while true do
    local before, fields, after = template:match("^(.-){(.-)}(.*)$")
    if not before then
      break
    end
    template = after
    if before ~= "" then
      out[#out + 1] = { before, hl }
    end
    for _, field in ipairs(vim.split(fields, "|", { plain = true })) do
      local name, field_hl = field:match("^(.-):(.+)$")
      name = name or field
      if name == "hl" then
        hl = field_hl
      else
        local text, own_hl
        if FORMATTERS[name] then
          text, own_hl = FORMATTERS[name](ctx)
        else
          text = vim.trim(tostring(ctx.item[name] or ""))
        end
        if text then
          out[#out + 1] = { text, field_hl or hl or own_hl or "Trouble" .. camel(ctx.item.source) .. camel(name) }
          break
        end
      end
    end
  end
  if template ~= "" then
    out[#out + 1] = { template, hl }
  end
  return out
end

local ts_cache = setmetatable({}, { __mode = "v" })

--- Highlight captures of a text fragment, per line: { { from, to, group, conceal, priority }, ... }.
local function ts_marks(text, lang)
  local key = lang .. "\0" .. text
  if ts_cache[key] then
    return ts_cache[key]
  end
  local out = {}
  local ok, parser = pcall(vim.treesitter.get_string_parser, text, lang)
  local query = ok and #text < 20000 and vim.treesitter.query.get(lang, "highlights")
  if query then
    local lines = vim.split(text, "\n", { plain = true })
    for id, node, metadata in query:iter_captures(parser:parse()[1]:root(), text) do
      local name = query.captures[id]
      if name:sub(1, 1) ~= "_" then
        local first, from, last, to = node:range()
        local base = tonumber(metadata[id] and metadata[id].priority or metadata.priority) or vim.hl.priorities.treesitter
        for row = first, math.min(last, #lines - 1) do
          local col_from = row == first and from or 0
          local col_to = math.min(row == last and to or math.huge, #lines[row + 1])
          local row_marks = out[row + 1]
          if not row_marks then
            row_marks = {}
            out[row + 1] = row_marks
          end
          local bump = 0
          for i = #row_marks, 1, -1 do
            local prev = row_marks[i]
            if prev[1] < col_to and prev[2] > col_from and math.floor(prev[5] / 32) == base then
              bump = math.max(bump, prev[5] % 32 + 1)
            end
          end
          table.insert(row_marks, {
            col_from,
            col_to,
            "@" .. name .. "." .. lang,
            metadata[id] and metadata[id].conceal or metadata.conceal,
            math.min(65000, base * 32 + math.min(31, bump)),
          })
        end
      end
    end
  end
  ts_cache[key] = out
  return out
end

---------------------------------------------------------------------------------------------------
-- Main window and preview
---------------------------------------------------------------------------------------------------

local last_main, preview

local function is_main(win)
  return win ~= nil
    and api.nvim_win_is_valid(win)
    and not vim.w[win].trouble
    and api.nvim_win_get_config(win).relative == ""
    and vim.bo[api.nvim_win_get_buf(win)].buftype == ""
end

--- The editing window the panel works for: the last one entered, or any normal one.
local function get_main(view)
  local win = view and view.opts.pinned and view.pinned_win or last_main
  if not is_main(win) then
    win = nil
    for _, candidate in ipairs(vim.list_extend({ api.nvim_get_current_win() }, api.nvim_list_wins())) do
      if is_main(candidate) then
        win = candidate
        break
      end
    end
  end
  win = win or api.nvim_get_current_win()
  if view then
    view.pinned_win = win
  end
  local buf = api.nvim_win_get_buf(win)
  return {
    win = win,
    buf = buf,
    filename = vim.fs.normalize(api.nvim_buf_get_name(buf)),
    cursor = api.nvim_win_get_cursor(win),
  }
end

local function close_preview()
  local current = preview
  preview = nil
  if current then
    if api.nvim_buf_is_valid(current.buf) then
      api.nvim_buf_clear_namespace(current.buf, PREVIEW_NS, 0, -1)
    end
    pcall(api.nvim_win_close, current.win, true)
  end
end

local function preview_buffer(item, scratch)
  if fn.isdirectory(item.filename) == 1 then
    return
  end
  local buf = item.buf or fn.bufnr(item.filename)
  if buf > 0 and api.nvim_buf_is_loaded(buf) then
    return buf
  end
  if not scratch then
    item.buf = fn.bufadd(item.filename)
    fn.bufload(item.buf)
    vim.bo[item.buf].buflisted = true
    return item.buf
  end
  local ok, lines = pcall(fn.readfile, item.filename, "b")
  if not ok then
    return
  end
  buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  for i, line in ipairs(lines) do
    lines[i] = line:gsub("\n", "\0"):gsub("\r$", "")
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local ft = vim.filetype.match({ filename = item.filename, buf = buf })
  if ft and not pcall(vim.treesitter.start, buf, vim.treesitter.language.get_lang(ft)) then
    vim.bo[buf].syntax = ft
  end
  return buf
end

-- "10" / "0.4" sizes and positions as trouble reads them.
local function fraction(value, total)
  return value <= 1 and math.floor(total * value) or value
end

local function open_float(buf, opts, parent)
  local size = type(opts.size) == "table" and opts.size or { width = 0.8, height = 0.8 }
  local width, height = fraction(size.width, parent.width), fraction(size.height, parent.height)
  local position = type(opts.position) == "table" and opts.position or { 0.5, 0.5 }
  local function place(value, total, own)
    local at = math.abs(value) <= 1 and math.floor((total - own) * value) or value
    return at < 0 and total + at or at
  end
  return api.nvim_open_win(buf, false, {
    relative = parent.win and "win" or "editor",
    win = parent.win,
    width = width,
    height = height,
    row = place(position[1], parent.height, height),
    col = place(position[2], parent.width, width),
    border = opts.border or "none",
    zindex = opts.zindex,
  })
end

local function set_wo(win, options)
  for name, value in pairs(options) do
    api.nvim_set_option_value(name, value, { scope = "local", win = win })
  end
end

local function win_parent(win)
  return {
    win = win,
    width = api.nvim_win_get_width(win),
    height = api.nvim_win_get_height(win) - (vim.wo[win].winbar ~= "" and 1 or 0),
  }
end

local SPLITS = {
  editor = { top = "topleft", right = "vertical botright", bottom = "botright", left = "vertical topleft" },
  win = { top = "aboveleft", right = "vertical rightbelow", bottom = "belowright", left = "vertical leftabove" },
}

local function open_split(buf, opts, anchor)
  local position = opts.position or "bottom"
  local vertical = position == "left" or position == "right"
  local relative = opts.relative or "editor"
  local size = opts.size or (vertical and 30 or 10)
  if type(size) == "table" then
    size = vertical and size.width or size.height
  end
  local parent = relative == "win" and win_parent(anchor) or { width = vim.o.columns, height = vim.o.lines }
  size = fraction(size, vertical and parent.width or parent.height)
  local win
  noautocmd(function()
    api.nvim_win_call(anchor, function()
      vim.cmd(("silent noswapfile %s %dsplit"):format(SPLITS[relative][position], size))
      win = api.nvim_get_current_win()
      api.nvim_win_set_buf(win, buf)
    end)
  end)
  return win
end

local function open_preview(view, item)
  if preview and preview.item == item then
    return
  end
  if preview and preview.item.filename ~= item.filename then
    close_preview()
  end
  if not preview then
    local opts = view.opts.preview
    local buf = preview_buffer(item, opts.scratch)
    if not buf then
      return
    end
    local win
    noautocmd(function()
      if opts.type == "split" then
        win = open_split(buf, opts, view.win)
      elseif opts.type == "float" then
        local parent = opts.relative == "win" and win_parent(view.win) or { width = vim.o.columns, height = vim.o.lines }
        win = open_float(buf, opts, parent)
      else
        win = open_float(buf, { size = { width = 1, height = 1 }, position = { 0, 0 } }, win_parent(get_main(view).win))
      end
      vim.w[win].trouble = { preview = true }
      set_wo(win, { winbar = "", winblend = 0, winhighlight = "Normal:Normal" })
    end)
    preview = { win = win, buf = buf }
  end
  preview.item = item
  api.nvim_buf_clear_namespace(preview.buf, PREVIEW_NS, 0, -1)
  local stop = { item.end_pos[1], item.end_pos[2] }
  if stop[1] == item.pos[1] and stop[2] == item.pos[2] then
    stop[2] = stop[2] + 1
  end
  pcall(api.nvim_buf_set_extmark, preview.buf, PREVIEW_NS, item.pos[1] - 1, 0, {
    end_row = stop[1],
    hl_group = "CursorLine",
    hl_eol = true,
    strict = false,
    priority = 150,
  })
  pcall(api.nvim_buf_set_extmark, preview.buf, PREVIEW_NS, item.pos[1] - 1, item.pos[2], {
    end_row = stop[1] - 1,
    end_col = stop[2],
    hl_group = "TroublePreview",
    strict = false,
    priority = 160,
  })
  if item.source == "todo" then
    require("weld.todo").highlight(preview.buf, item.pos[1] - 1, item.pos[1] - 1)
  end
  noautocmd(function()
    if pcall(api.nvim_win_set_cursor, preview.win, item.pos) then
      api.nvim_win_call(preview.win, function()
        vim.cmd("norm! zzzv")
      end)
    end
  end)
end

---------------------------------------------------------------------------------------------------
-- Sources: source(cb, ctx) runs in the main window; ctx = { main, opts }
---------------------------------------------------------------------------------------------------

local sources, picker_items = {}, {}

function sources.diagnostics(cb, ctx)
  local buf = type(ctx.opts.filter) == "table" and ctx.opts.filter.buf or nil
  local items = {}
  for _, diag in ipairs(vim.diagnostic.get(buf == 0 and ctx.main.buf or buf)) do
    if api.nvim_buf_is_valid(diag.bufnr) then
      items[#items + 1] = new_item({
        source = "diagnostics",
        buf = diag.bufnr,
        pos = { diag.lnum + 1, diag.col },
        end_pos = { diag.end_lnum and diag.end_lnum + 1, diag.end_col },
        item = diag,
      })
    end
  end
  cb(items)
end

local QF_SEVERITY = { E = 1, W = 2, I = 3, H = 4, N = 4 }

local function list_items(cb, list)
  local items = {}
  for _, entry in ipairs(list) do
    if entry.valid == 1 and entry.bufnr > 0 then
      local row, col = math.max(entry.lnum, 1), math.max(entry.col, 1) - 1
      items[#items + 1] = new_item({
        source = "qf",
        buf = entry.bufnr,
        pos = { row, col },
        end_pos = { entry.end_lnum == 0 and row or entry.end_lnum, entry.end_col == 0 and col or entry.end_col - 1 },
        severity = QF_SEVERITY[entry.type] or 0,
        item = entry,
      })
    elseif #items > 0 then
      items[#items].item.text = items[#items].item.text .. "\n" .. entry.text
    end
  end
  cb(items)
end

function sources.qflist(cb)
  list_items(cb, fn.getqflist())
end

function sources.loclist(cb)
  list_items(cb, fn.getloclist(0))
end

function sources.picker(cb)
  cb(picker_items)
end

function sources.todo(cb)
  require("weld.todo").search({}, function(hits)
    cb(vim.tbl_map(function(hit)
      return new_item({
        source = "todo",
        buf = fn.bufadd(hit.filename),
        filename = hit.filename,
        pos = { hit.lnum, hit.col - 1 },
        end_pos = { hit.lnum, hit.col - 1 + #hit.tag },
        item = hit,
      })
    end, hits))
  end)
end

local symbols_cache, locations_cache = {}, {}

--- Ask every capable client (or `only`), then cb({ { client, result }, ... }) in client order.
local function lsp_request(method, params, cb, only)
  local buf = api.nvim_get_current_buf()
  local clients = only and { only } or vim.lsp.get_clients({ method = method, bufnr = buf })
  local results, pending = {}, #clients
  local function finish()
    pending = pending - 1
    if pending == 0 then
      local out = {}
      for i = 1, #clients do
        out[#out + 1] = results[i]
      end
      cb(out)
    end
  end
  if pending == 0 then
    return cb({})
  end
  for i, client in ipairs(clients) do
    local sent = client:request(method, params(client), function(_, result)
      results[i] = result and { client = client, result = result } or nil
      finish()
    end, buf)
    if not sent then
      finish()
    end
  end
end

local function position_params(client)
  return vim.lsp.util.make_position_params(0, client.offset_encoding)
end

--- LSP locations -> items keyed by the location table they came from.
local function location_items(client, locations)
  local out = {}
  for _, entry in ipairs(vim.lsp.util.locations_to_items(locations, client.offset_encoding)) do
    local location = entry.user_data
    out[location] = new_item({
      source = "lsp",
      buf = vim.uri_to_bufnr(location.uri or location.targetUri),
      filename = entry.filename,
      pos = { entry.lnum, entry.col - 1 },
      end_pos = { entry.end_lnum, entry.end_col and entry.end_col - 1 },
      item = { client = client.name, client_id = client.id, location = location, text = vim.trim(entry.text), line = entry.text },
    })
  end
  return out
end

--- DocumentSymbol / SymbolInformation / CallHierarchyItem lists -> flat items linked by `parent`.
local function symbol_items(client, results, default_uri)
  local locations, of = {}, {}
  local function collect(result)
    local uri = result.location and result.location.uri or result.uri or default_uri
    local at = result.location and { uri = uri, range = result.location.range }
      or { uri = uri, range = result.selectionRange or result.range }
    local whole = result.range and { uri = uri, range = result.range }
    of[result] = { at = at, whole = whole }
    locations[#locations + 1] = at
    locations[#locations + 1] = whole
    for _, child in ipairs(result.children or {}) do
      collect(child)
    end
  end
  for _, result in ipairs(results) do
    collect(result)
  end
  local ranges, items = location_items(client, locations), {}
  local function add(result, parent)
    local item = ranges[of[result].at]
    item.range = of[result].whole and ranges[of[result].whole]
    item.parent = parent
    item.kind = vim.lsp.protocol.SymbolKind[result.kind] or tostring(result.kind)
    item.symbol = { name = result.name, detail = result.detail, kind = result.kind }
    item.item.text = result.text or item.item.line:sub(item.pos[2] + 1)
    item.id = item.id .. ":" .. item.kind
    items[#items + 1] = item
    for _, child in ipairs(result.children or {}) do
      add(child, item)
    end
  end
  for _, result in ipairs(results) do
    add(result)
  end
  return items
end

function sources.document_symbols(cb)
  local buf = api.nvim_get_current_buf()
  if symbols_cache[buf] then
    return cb(symbols_cache[buf])
  end
  local tick = vim.b[buf].changedtick
  local uri = vim.uri_from_bufnr(buf)
  lsp_request("textDocument/documentSymbol", function()
    return { textDocument = { uri = uri } }
  end, function(results)
    if not api.nvim_buf_is_valid(buf) or vim.b[buf].changedtick ~= tick then
      return cb({})
    end
    local items = {}
    for _, res in ipairs(results) do
      vim.list_extend(items, symbol_items(res.client, res.result, uri))
    end
    if #results > 0 then
      symbols_cache[buf] = items
    end
    cb(items)
  end)
end

local function lsp_locations(method)
  return function(cb, ctx)
    local buf, cursor = api.nvim_get_current_buf(), api.nvim_win_get_cursor(0)
    local params = ctx.opts.params or {}
    local key = table.concat({ method, buf, cursor[1], cursor[2] }, "-")
    if locations_cache[key] then
      return cb(locations_cache[key])
    end
    local fname = vim.fs.normalize(api.nvim_buf_get_name(buf))
    lsp_request(method, function(client)
      local ret = position_params(client)
      if method == "textDocument/references" then
        ret.context = { includeDeclaration = params.include_declaration ~= false }
      end
      return ret
    end, function(results)
      local items = {}
      for _, res in ipairs(results) do
        local locations = vim.islist(res.result) and res.result or { res.result }
        for _, item in pairs(location_items(res.client, vim.list_slice(locations, 1, DEFAULTS.max_items))) do
          if params.include_current or not (item.filename == fname and overlaps(cursor, item)) then
            items[#items + 1] = item
          end
        end
      end
      locations_cache[key] = items
      cb(items)
    end)
  end
end

sources.definitions = lsp_locations("textDocument/definition")
sources.references = lsp_locations("textDocument/references")
sources.implementations = lsp_locations("textDocument/implementation")
sources.type_definitions = lsp_locations("textDocument/typeDefinition")
sources.declarations = lsp_locations("textDocument/declaration")

local function call_hierarchy(direction)
  return function(cb)
    lsp_request("textDocument/prepareCallHierarchy", position_params, function(prepared)
      local items, pending = {}, 1
      local function done()
        pending = pending - 1
        if pending == 0 then
          cb(items)
        end
      end
      for _, res in ipairs(prepared) do
        for _, target in ipairs(res.result) do
          pending = pending + 1
          lsp_request("callHierarchy/" .. direction .. "Calls", function()
            return { item = target }
          end, function(responses)
            for _, response in ipairs(responses) do
              local todo = {}
              for _, call in ipairs(response.result) do
                if direction == "outgoing" then
                  todo[#todo + 1] = call.to
                else
                  -- One entry per call site, labelled with the caller's own line.
                  local caller = symbol_items(response.client, { call.from })[1]
                  for _, range in ipairs(call.fromRanges or {}) do
                    todo[#todo + 1] = vim.tbl_extend("force", call.from, {
                      location = { range = range, uri = call.from.uri },
                      text = caller.text,
                    })
                  end
                end
              end
              vim.list_extend(items, symbol_items(response.client, todo))
            end
            done()
          end, res.client)
        end
      end
      done()
    end)
  end
end

sources.incoming_calls = call_hierarchy("incoming")
sources.outgoing_calls = call_hierarchy("outgoing")

---------------------------------------------------------------------------------------------------
-- Sections: one source rendered as one tree
---------------------------------------------------------------------------------------------------

local Section = {}
Section.__index = Section
local section_id = 0

local function new_section(mode, view, on_update)
  section_id = section_id + 1
  local groups, events = {}, {}
  if mode.title then
    groups[1] = { fields = {}, format = mode.title }
  end
  for _, group in ipairs(mode.groups or {}) do
    if group[1] == "directory" then
      groups[#groups + 1] = { directory = true, format = "{directory_icon} {directory} {count}" }
    else
      groups[#groups + 1] = { fields = { unpack(group) }, format = group.format }
    end
  end
  for _, event in ipairs(mode.events or {}) do
    events[#events + 1] = type(event) == "string" and { event = event } or event
  end
  local self = setmetatable({
    source = mode.source,
    groups = groups,
    events = events,
    format = mode.format,
    filter = mode.filter,
    sort = mode.sort or {},
    max_items = mode.max_items,
    opts = mode,
    view = view,
    on_update = on_update,
    waiting = {},
    augroup = "weld_trouble_section_" .. section_id,
  }, Section)
  self.throttled = throttle(20, function()
    if self.listening then
      self:refresh()
    end
  end)
  return self
end

function Section:uses_range()
  return self.filter and self.filter.range
end

--- Narrows `items` to the ones around the cursor. True when they are not the ones of last time.
function Section:pick_range(main)
  local items, old = {}, self.items
  for i, range in ipairs(self.ranges) do
    if range and overlaps(main.cursor, range) then
      items[#items + 1] = self.all[i]
    end
  end
  self.items = items
  if #items ~= #old then
    return true
  end
  for i, item in ipairs(items) do
    if item ~= old[i] then
      return true
    end
  end
  return false
end

--- Fetch and rebuild. Overlapping calls collapse into one more run after the current one.
function Section:refresh(done, force)
  if done then
    self.waiting[#self.waiting + 1] = done
  end
  if force then
    self.raw = nil
  end
  if self.fetching then
    self.again = true
    return
  end
  local token = {}
  self.fetching, self.again = token, false
  local function finish()
    if self.fetching ~= token then
      return
    end
    self.fetching = nil
    local waiting = self.waiting
    self.waiting = {}
    for _, callback in ipairs(waiting) do
      callback()
    end
    if self.again then
      self:refresh()
    end
  end
  vim.defer_fn(finish, 2000)
  local main = get_main(self.view)
  local function receive(raw)
    if self.fetching ~= token then
      return
    end
    -- Moving the cursor asks for the same symbols again.
    local fresh = raw ~= self.raw or main.buf ~= self.main_buf or self.view_filter ~= self.used_filter
    if fresh then
      self.raw, self.main_buf, self.used_filter = raw, main.buf, self.view_filter
      local filter = self.filter and vim.tbl_extend("force", {}, self.filter)
      if self:uses_range() then
        filter.range = nil
      end
      local items = {}
      for _, item in ipairs(raw) do
        if (not filter or matches(item, filter, main)) and (not self.view_filter or matches(item, self.view_filter, main)) then
          items[#items + 1] = item
        end
      end
      sort_items(items, self.sort, main)
      self.items, self.all = items, items
      self.ranges = self:uses_range() and vim.tbl_map(function(item)
        return main.buf == item.buf and (item.range or item) or false
      end, items)
    end
    local changed = self.ranges and self:pick_range(main)
    if fresh or changed then
      self.node = build_tree(self.items, self)
      self.on_update()
    end
    finish()
  end
  api.nvim_win_call(main.win, function()
    sources[self.source](receive, { main = main, opts = self.opts })
  end)
end

function Section:listen()
  self.listening = true
  local group = api.nvim_create_augroup(self.augroup, { clear = true })
  for _, event in ipairs(self.events) do
    api.nvim_create_autocmd(event.event, {
      group = group,
      callback = function(args)
        if self.view and not self.view.opts.auto_refresh or not api.nvim_buf_is_valid(args.buf) then
          return
        end
        if event.main and get_main(self.view).buf ~= args.buf then
          return
        end
        if args.event == "BufEnter" and vim.bo[args.buf].buftype ~= "" then
          return
        end
        self.throttled()
      end,
    })
  end
end

function Section:stop()
  if not self.listening then
    return
  end
  self.listening = false
  pcall(api.nvim_del_augroup_by_name, self.augroup)
end

---------------------------------------------------------------------------------------------------
-- View
---------------------------------------------------------------------------------------------------

local View = {}
View.__index = View
local views, last_location = {}, {}

function View:valid()
  return self.win ~= nil
    and api.nvim_win_is_valid(self.win)
    and api.nvim_buf_is_valid(self.buf)
    and api.nvim_win_get_buf(self.win) == self.buf
end

function View:at(row)
  return self:valid() and self.locations[row or api.nvim_win_get_cursor(self.win)[1]] or {}
end

function View:count()
  local count = 0
  for _, section in ipairs(self.sections) do
    count = count + (section.node and section.node:count() or 0)
  end
  return count
end

function View:is_folded(node)
  return self.foldenable and self.folded[node.id] or false
end

function View:refresh(done, force)
  local pending = #self.sections
  for _, section in ipairs(self.sections) do
    section:refresh(function()
      pending = pending - 1
      if pending == 0 and done then
        done()
      end
    end, force)
  end
end

--- Lines of { text, hl, marks? } segments plus what each line belongs to.
function View:layout()
  local lines, locations, indent = { {} }, {}, {}
  self.roots, self.max_depth = {}, 0

  local function put(text, hl, marks)
    table.insert(lines[#lines], { text, hl, marks })
  end
  local function put_indent()
    for _, symbol in ipairs(indent) do
      put(ICONS.indent[self.opts.indent_guides and symbol or "ws"], "TroubleIndent" .. camel(symbol))
    end
  end
  local function width()
    local cells = 0
    for _, segment in ipairs(lines[#lines]) do
      cells = cells + api.nvim_strwidth(segment[1])
    end
    return cells
  end

  local function put_formatted(segments, item)
    for _, segment in ipairs(segments) do
      local text, hl, lang = segment[1], segment[2], nil
      if not self.opts.multiline then
        text = text:gsub("[\r\n]+", " ")
      end
      if hl == "md" then
        lang = "markdown_inline"
      elseif hl == "ts" then
        lang = item_lang(item)
      elseif hl and hl:sub(1, 3) == "ts." then
        lang = hl:sub(4)
      end
      local marks = lang and ts_marks(text, lang)
      hl = hl ~= "ts" and not lang and hl or nil
      local offset = width()
      for i, line in ipairs(vim.split(text, "\n", { plain = true })) do
        if i > 1 then
          lines[#lines + 1] = {}
          put_indent()
          put((" "):rep(offset - width()))
        end
        put(line, hl, marks and marks[i])
      end
    end
  end

  for _, filter in pairs(self.filters) do
    local item = vim.tbl_extend("force", { source = "view", filter = filter.filter }, filter.filter)
    put_formatted(format(filter.template or "{hl:Title}Filter:{hl} {filter}", { item = item }), item)
    lines[#lines + 1] = {}
  end

  local function walk(node, template, is_last)
    local depth, folded = node:depth(), self:is_folded(node)
    node.folded = folded
    local leaf = #node.children == 0
    indent[#indent + 1] = depth == 1 and leaf and "ws"
      or folded and "fold_closed"
      or depth == 1 and "fold_open"
      or is_last and "last"
      or "middle"
    local first = #lines
    put_indent()
    local segments = format(node.group and node.group.format or template, { item = node.item, node = node })
    local symbol = indent[#indent]
    indent[#indent] = symbol == "middle" and "top" or symbol == "last" and "ws" or symbol
    put_formatted(segments, node.item)
    indent[#indent] = nil
    for row = first, #lines do
      locations[row] = { first_line = row == first, item = not node.group and node.item or nil, node = node }
    end
    lines[#lines + 1] = {}
    if folded then
      return
    end
    indent[#indent + 1] = (is_last or depth == 1) and "ws" or "top"
    for i, child in ipairs(node.children) do
      walk(child, template, i == #node.children)
    end
    indent[#indent] = nil
  end
  for _, section in ipairs(self.sections) do
    local nodes = section.node and section.node.children or {}
    for i, node in ipairs(nodes) do
      self.roots[#self.roots + 1] = node
      self.max_depth = math.max(self.max_depth, node:degree())
      walk(node, section.format, i == #nodes)
    end
  end
  while #lines > 1 and #lines[#lines] == 0 do
    lines[#lines] = nil
  end
  return lines, locations
end

local function draw_segments(buf, lines, padding)
  local text, marks = {}, {}
  for row, line in ipairs(lines) do
    local parts, col = { (" "):rep(padding) }, padding
    for _, segment in ipairs(line) do
      parts[#parts + 1] = segment[1]
      if segment[2] and segment[1] ~= "" then
        marks[#marks + 1] = { row - 1, col, col + #segment[1], segment[2] }
      end
      for _, mark in ipairs(segment[3] or {}) do
        marks[#marks + 1] = { row - 1, col + mark[1], col + mark[2], mark[3], mark[4], mark[5] }
      end
      col = col + #segment[1]
    end
    text[row] = table.concat(parts):gsub("\n", " ")
  end
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, text)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, NS, mark[1], mark[2], {
      end_col = mark[3],
      hl_group = mark[4],
      conceal = mark[5],
      priority = mark[6],
      strict = false,
    })
  end
end

local function same_node(a, b)
  return a ~= nil and b ~= nil and (a == b or a.id == b.id and a.group == b.group)
end

function View:render()
  if not self:valid() then
    return
  end
  local location = self.rendered and self:at().node or self.opts.restore and last_location[self.opts.mode] or nil
  local restoring = not self.rendered and location ~= nil
  self.rendered = true
  local lines, locations = self:layout()
  self.locations = locations
  local view = api.nvim_win_call(self.win, fn.winsaveview)
  draw_segments(self.buf, lines, 1)
  api.nvim_win_call(self.win, function()
    fn.winrestview(view)
  end)
  if self.opts.follow and self:follow() or not restoring and view.topline == 1 then
    return
  end
  if location and not same_node(self:at().node, location) then
    for row = 1, #lines do
      if locations[row] and same_node(locations[row].node, location) then
        api.nvim_win_set_cursor(self.win, { row, api.nvim_win_get_cursor(self.win)[2] })
        break
      end
    end
  end
end

--- Keep the panel on the item (or its file) under the main window's cursor.
function View:follow()
  if not self:valid() or uv.now() < (self.moving_until or 0) or api.nvim_get_current_win() == self.win then
    return
  end
  local main = get_main(self)
  local here = self:at().node
  local in_group = here and here.item and here.item.filename == main.filename
  local on_item, on_group
  for row = 1, api.nvim_buf_line_count(self.buf) do
    local location = self.locations[row]
    if location then
      local group = location.node.group
      if not in_group and group and not group.directory and location.node.item.filename == main.filename then
        on_group = row
      end
      if location.item and matches(location.item, { range = true }, main) then
        on_item = row
      end
    end
  end
  if on_item or on_group then
    vim.wo[self.win].cursorline = true
    api.nvim_win_set_cursor(self.win, { on_item or on_group, 1 })
    return true
  end
end

function View:goto_main()
  local main = get_main(self)
  if api.nvim_win_is_valid(main.win) then
    api.nvim_set_current_win(main.win)
  end
end

function View:close()
  if api.nvim_get_current_win() == self.win then
    self:goto_main()
  end
  close_preview()
  if self.win and api.nvim_win_is_valid(self.win) then
    pcall(api.nvim_win_close, self.win, true)
  end
  self:dispose()
end

--- Forget the view once its window is gone.
function View:dispose()
  self.closed = true
  for _, section in ipairs(self.sections) do
    section:stop()
  end
  pcall(api.nvim_del_augroup_by_id, self.augroup)
  for i, view in ipairs(views) do
    if view == self then
      table.remove(views, i)
      break
    end
  end
end

function View:jump(item, split)
  vim.schedule(close_preview)
  item = item or self:at().item
  if not item then
    return notify("No item to jump to")
  end
  local buf = item.buf or fn.bufadd(item.filename)
  item.buf = buf
  local main = get_main(self)
  local win = main.win
  api.nvim_win_call(win, function()
    vim.cmd("normal! m'")
    if split then
      vim.cmd(split)
      win = api.nvim_get_current_win()
    end
  end)
  vim.bo[buf].buflisted = true
  api.nvim_win_set_buf(win, buf)
  api.nvim_set_current_win(win)
  pcall(api.nvim_win_set_cursor, win, { math.min(item.pos[1], api.nvim_buf_line_count(buf)), item.pos[2] })
  vim.cmd("norm! zzzv")
end

function View:preview(item)
  item = item or self:at().item
  if not item then
    return notify("No item to preview")
  end
  open_preview(self, item)
end

function View:move(opts)
  self.moving_until = uv.now() + 4000
  local cursor = api.nvim_win_get_cursor(self.win)
  local from, to = 1, api.nvim_buf_line_count(self.buf)
  local todo = opts.idx or opts.up or opts.down
  if opts.idx and opts.idx < 0 then
    from, to, todo = to, 1, -todo
  elseif opts.down then
    from = cursor[1] + 1
  elseif opts.up then
    from, to = cursor[1] - 1, 1
  end
  for row = from, to, from > to and -1 or 1 do
    local location = self.locations[row]
    if location and location.item and location.first_line then
      todo = todo - 1
      if todo == 0 then
        api.nvim_win_set_cursor(self.win, { row, cursor[2] })
        if opts.jump then
          self:jump(location.item)
        end
        return
      end
    end
  end
end

function View:fold(node, action, recursive)
  node = node or self:at().node
  if not node then
    return
  end
  self.foldenable = true
  if #node.children == 0 and node.parent then
    node = node.parent
  end
  action = action ~= "toggle" and action or self.folded[node.id] and "open" or "close"
  local function apply(target)
    if #target.children == 0 then
      return
    end
    self.folded[target.id] = action == "close" or nil
    if action == "open" then
      local parent = target.parent
      while parent do
        self.folded[parent.id], parent = nil, parent.parent
      end
    end
    for _, child in ipairs(recursive and target.children or {}) do
      apply(child)
    end
  end
  apply(node)
  self:render()
end

function View:fold_level(level, add)
  self.foldenable = true
  level = (level or self.foldlevel or self.max_depth - 1) + (add or 0)
  self.foldlevel = math.max(0, math.min(self.max_depth - 1, level))
  local function apply(node)
    if #node.children > 0 then
      self.folded[node.id] = node:depth() > self.foldlevel or nil
      vim.tbl_map(apply, node.children)
    end
  end
  vim.tbl_map(apply, self.roots)
  self:render()
end

function View:filter(filter, opts)
  opts = opts or {}
  local id = opts.id or vim.inspect(filter)
  if opts.del or opts.toggle and self.filters[id] then
    self.filters[id] = nil
  else
    self.filters[id] = { filter = filter, template = opts.template }
  end
  local active = vim.tbl_map(function(entry)
    return entry.filter
  end, vim.tbl_values(self.filters))
  for _, section in ipairs(self.sections) do
    section.view_filter = #active > 0 and active or nil
  end
  self:refresh()
end

function View:delete()
  local nodes = {}
  if fn.mode():lower():find("v") or fn.mode() == "\22" then
    api.nvim_feedkeys(vim.keycode("<esc>"), "nx", false)
    for row = fn.line("'<"), fn.line("'>") do
      local node = self:at(row).node
      if node and not vim.tbl_contains(nodes, node) then
        nodes[#nodes + 1] = node
      end
    end
  else
    nodes = { self:at().node }
  end
  if #nodes == 0 then
    return
  end
  for _, node in ipairs(nodes) do
    node:delete()
  end
  if self.opts.auto_refresh then
    self.opts.auto_refresh = false
    notify("Auto refresh **disabled**")
  end
  self:render()
end

---------------------------------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------------------------------

local function toggle_option(name, label)
  return function(view)
    view.opts[name] = not view.opts[name]
    local on = view.opts[name]
    notify(("%s **%s**"):format(label, on and "enabled" or "disabled"), on and "INFO" or "WARN")
    return on
  end
end

local function jumper(split, close)
  return function(view, ctx)
    if ctx.item then
      view:jump(ctx.item, split)
      if close then
        view:close()
      end
    end
  end
end

local toggle_auto_preview = toggle_option("auto_preview", "Auto preview")

local actions = {
  refresh = function(view)
    view:refresh(nil, true)
  end,
  close = View.close,
  cancel = View.goto_main,
  focus = function(view)
    api.nvim_set_current_win(view.win)
  end,
  preview = function(view, ctx)
    if preview then
      close_preview()
    else
      view:preview(ctx.item)
    end
  end,
  delete = View.delete,
  toggle_preview = function(view, ctx)
    if not toggle_auto_preview(view) then
      close_preview()
    elseif ctx.item then
      view:preview(ctx.item)
    end
  end,
  toggle_refresh = toggle_option("auto_refresh", "Auto refresh"),
  filter = function(view, ctx)
    view:filter(ctx.opts.filter)
  end,
  next = function(view, ctx)
    view:move({ down = vim.v.count1, jump = ctx.opts.jump })
  end,
  prev = function(view, ctx)
    view:move({ up = vim.v.count1, jump = ctx.opts.jump })
  end,
  first = function(view, ctx)
    view:move({ idx = vim.v.count1, jump = ctx.opts.jump })
  end,
  last = function(view, ctx)
    view:move({ idx = -vim.v.count1, jump = ctx.opts.jump })
  end,
  jump_only = jumper(),
  jump = function(view, ctx)
    if ctx.item then
      view:jump(ctx.item)
    elseif ctx.node then
      view:fold(ctx.node, "toggle")
    end
  end,
  jump_close = jumper(nil, true),
  jump_split = jumper("split"),
  jump_split_close = jumper("split", true),
  jump_vsplit = jumper("vsplit"),
  jump_vsplit_close = jumper("vsplit", true),
  inspect = function(_, ctx)
    vim.print(ctx.item or ctx.node and ctx.node.item)
  end,
  fold_reduce = function(view)
    view:fold_level(nil, vim.v.count1)
  end,
  fold_open_all = function(view)
    view:fold_level(1000)
  end,
  fold_more = function(view)
    view:fold_level(nil, -vim.v.count1)
  end,
  fold_close_all = function(view)
    view:fold_level(0)
  end,
  fold_update = function(view, ctx)
    view:fold_level()
    view:fold(ctx.node, "open")
  end,
  fold_update_all = function(view)
    view:fold_level()
  end,
  fold_disable = function(view)
    view.foldenable = false
    view:render()
  end,
  fold_enable = function(view)
    view.foldenable = true
    view:render()
  end,
  fold_toggle_enable = function(view)
    view.foldenable = not view.foldenable
    view:render()
  end,
  toggle_buffer_filter = function(view)
    view:filter({ buf = 0 }, { toggle = true })
  end,
  toggle_severity_filter = function(view)
    local current = view.filters.severity
    local severity = ((current and current.filter.severity or 0) + 1) % 5
    view:filter({ severity = severity }, {
      id = "severity",
      template = "{hl:Title}Filter:{hl} {severity}",
      del = severity == 0,
    })
  end,
}
for _, action in ipairs({ "toggle", "open", "close" }) do
  for suffix, recursive in pairs({ [""] = false, _recursive = true }) do
    actions["fold_" .. action .. suffix] = function(view, ctx)
      view:fold(ctx.node, action, recursive)
    end
  end
end

local KEYS = {
  ["?"] = "help",
  r = "refresh",
  R = "toggle_refresh",
  q = "close",
  o = "jump_close",
  ["<esc>"] = "cancel",
  ["<cr>"] = "jump",
  ["<2-leftmouse>"] = "jump",
  ["<c-s>"] = "jump_split",
  ["<c-v>"] = "jump_vsplit",
  ["}"] = "next",
  ["]]"] = "next",
  ["{"] = "prev",
  ["[["] = "prev",
  dd = "delete",
  d = "delete",
  i = "inspect",
  p = "preview",
  P = "toggle_preview",
  zo = "fold_open",
  zO = "fold_open_recursive",
  zc = "fold_close",
  zC = "fold_close_recursive",
  za = "fold_toggle",
  zA = "fold_toggle_recursive",
  zm = "fold_more",
  zM = "fold_close_all",
  zr = "fold_reduce",
  zR = "fold_open_all",
  zx = "fold_update",
  zX = "fold_update_all",
  zn = "fold_disable",
  zN = "fold_enable",
  zi = "fold_toggle_enable",
  gb = "toggle_buffer_filter",
  s = "toggle_severity_filter",
}

local KEY_DESC = { gb = "Toggle Current Buffer Filter", s = "Toggle Severity Filter" }

local function key_desc(key)
  local name = KEYS[key]:gsub("_", " ")
  local action = name:gsub(" recursive$", "")
  local on_node = action == "fold toggle" or action == "fold open" or action == "fold close"
  return KEY_DESC[key] or on_node and name:gsub("^f", "F") or name
end

function actions.help()
  local lines = {
    { { "# Help ", "Title" } },
    { { "Press ", "Comment" }, { "<q>", "Special" }, { " to close", "Comment" } },
    {},
    { { "# Keymaps ", "Title" } },
    {},
  }
  local keys = vim.tbl_keys(KEYS)
  keys[#keys + 1] = "<leftmouse>"
  table.sort(keys, function(a, b)
    if a:lower() == b:lower() then
      return a > b
    end
    return a:lower() < b:lower()
  end)
  for _, key in ipairs(keys) do
    lines[#lines + 1] = { { "  - ", "@punctuation.special.markdown" }, { key, "Special" }, { " " .. (KEYS[key] and key_desc(key) or key) } }
  end
  local width = 0
  for _, line in ipairs(lines) do
    local cells = 0
    for _, segment in ipairs(line) do
      cells = cells + #segment[1]
    end
    width = math.max(width, cells)
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "weld_trouble"
  local win = open_float(buf, { size = { width = width + 2, height = #lines }, border = "rounded" }, { width = vim.o.columns, height = vim.o.lines })
  set_wo(win, vim.tbl_extend("force", PANEL_WO, { cursorline = false }))
  draw_segments(buf, lines, 1)
  api.nvim_set_current_win(win)
  for _, key in ipairs({ "q", "<esc>" }) do
    vim.keymap.set("n", key, function()
      api.nvim_win_close(win, true)
    end, { buffer = buf, nowait = true })
  end
end

function View:action(name, opts)
  if self:valid() and self.rendered then
    local at = self:at()
    actions[name](self, { item = at.item, node = at.node, opts = opts or {} })
  elseif not self.closed then
    self.queued = self.queued or {}
    table.insert(self.queued, function()
      self:action(name, opts)
    end)
  end
end

--- Another buffer was opened in the panel: give it to the main window instead.
function View:check_alien()
  if self.closed or not self.win or not api.nvim_win_is_valid(self.win) then
    return
  end
  local buf = api.nvim_win_get_buf(self.win)
  if buf ~= self.buf then
    local main = get_main(self)
    local opts = self.opts
    if main.win ~= self.win then
      api.nvim_win_set_buf(main.win, buf)
      self:close()
      M.open(opts)
    end
  end
end

function View:mount()
  self.buf = api.nvim_create_buf(false, true)
  vim.bo[self.buf].bufhidden = "wipe"
  vim.bo[self.buf].filetype = "weld_trouble"
  local opts, anchor = self.opts.win, api.nvim_get_current_win()
  if opts.type == "float" then
    self.win = open_float(self.buf, opts, { width = vim.o.columns, height = vim.o.lines })
  else
    self.win = open_split(self.buf, opts, anchor)
  end
  vim.w[self.win].trouble = { mode = self.opts.mode, type = opts.type or "split", relative = opts.relative or "editor", position = opts.position or "bottom" }
  set_wo(self.win, vim.tbl_extend("force", PANEL_WO, FOLDS, opts.wo or {}))
  for _, section in ipairs(self.sections) do
    section:listen()
  end

  self.augroup = api.nvim_create_augroup("weld_trouble_view_" .. self.win, { clear = true })
  local function on(event, callback, extra)
    api.nvim_create_autocmd(event, vim.tbl_extend("force", { group = self.augroup, callback = callback }, extra or { buffer = self.buf }))
  end
  on("BufWinLeave", vim.schedule_wrap(function()
    self:check_alien()
  end))
  on("WinClosed", function()
    self:dispose()
  end, { pattern = tostring(self.win) })
  on("WinLeave", function()
    -- A click on the preview lands in the main window at the previewed spot.
    if self.opts.preview.type == "main" and preview and uv.now() < (self.clicked_until or 0) then
      local main, view = get_main(self).win, api.nvim_win_call(preview.win, fn.winsaveview)
      api.nvim_win_call(main, function()
        fn.winrestview(view)
      end)
      api.nvim_set_current_win(main)
    end
    close_preview()
  end)
  local moves = 0
  on("CursorMoved", function()
    last_location[self.opts.mode] = self:at().node
    moves = moves + 1
    local move = moves
    if self.opts.auto_preview and self:at().item then
      vim.defer_fn(function()
        local item = move == moves and not self.closed and api.nvim_get_current_win() == self.win and self:at().item
        if item then
          open_preview(self, item)
        end
      end, 100)
    end
  end)
  if self.opts.follow then
    local follow = throttle(100, function()
      if not self.closed then
        self:follow()
      end
    end)
    on("CursorMoved", follow, { pattern = "*" })
  end
  on("OptionSet", function()
    if self:valid() and api.nvim_get_current_win() == self.win and vim.wo[self.win].foldlevel ~= self.foldlevel then
      self:fold_level(vim.wo[self.win].foldlevel)
    end
  end, { pattern = "foldlevel" })

  for key, name in pairs(KEYS) do
    vim.keymap.set(key == "d" and "x" or "n", key, function()
      self:action(name)
    end, { buffer = self.buf, nowait = true, desc = key_desc(key) })
  end
  vim.keymap.set("n", "<leftmouse>", function()
    self.clicked_until = uv.now() + 100
    return "<leftmouse>"
  end, { buffer = self.buf, nowait = true, expr = true })
end

function View:open()
  views[#views + 1] = self
  self:refresh(function()
    if self.closed then
      return
    end
    local count = self:count()
    if count == 0 and not self.opts.open_no_results then
      self:dispose()
      if self.opts.warn_no_results then
        notify({ "No results for **" .. self.opts.mode .. "**", "Buffer: " .. api.nvim_buf_get_name(get_main(self).buf) })
      end
      return
    elseif count == 1 and self.opts.auto_jump then
      for _, section in ipairs(self.sections) do
        local item = section.node and section.node:first_item()
        if item then
          self:jump(item)
        end
      end
      return self:dispose()
    end
    self:mount()
    self:render()
    for _, callback in ipairs(self.queued or {}) do
      callback()
    end
    self.queued = nil
  end)
end

local function new_view(opts)
  local self = setmetatable({ opts = opts, sections = {}, filters = {}, folded = {}, foldenable = true, locations = {}, roots = {}, max_depth = 0 }, View)
  local render = throttle(10, function()
    if self:valid() then
      if self.opts.auto_close and self:count() == 0 then
        self:close()
      else
        self:render()
      end
    end
  end)
  for _, name in ipairs(opts.sections or { false }) do
    local mode = name and resolve(opts, { sections = false }, name) or opts
    self.sections[#self.sections + 1] = new_section(mode, self, render)
  end
  return self
end

---------------------------------------------------------------------------------------------------
-- Highlights
---------------------------------------------------------------------------------------------------

local LINKS = {
  Normal = "NormalFloat",
  NormalNC = "NormalFloat",
  Text = "Normal",
  Preview = "Visual",
  Filename = "Directory",
  Basename = "TroubleFilename",
  IconDirectory = "Special",
  Source = "Comment",
  Code = "Special",
  Pos = "LineNr",
  Count = "TabLineSel",
  Indent = "LineNr",
  IndentFoldClosed = "CursorLineNr",
  IndentFoldOpen = "TroubleIndent",
  IndentTop = "TroubleIndent",
  IndentMiddle = "TroubleIndent",
  IndentLast = "TroubleIndent",
  IndentWs = "TroubleIndent",
  Directory = "Directory",
  DiagnosticsMessage = "TroubleText",
  DiagnosticsItemSource = "Comment",
  IconArray = "@punctuation.bracket",
  IconBoolean = "@boolean",
  IconClass = "@type",
  IconConstant = "@constant",
  IconConstructor = "@constructor",
  IconEnum = "@lsp.type.enum",
  IconEnumMember = "@lsp.type.enumMember",
  IconEvent = "Special",
  IconField = "@variable.member",
  IconFile = "Normal",
  IconFunction = "@function",
  IconInterface = "@lsp.type.interface",
  IconKey = "@lsp.type.keyword",
  IconMethod = "@function.method",
  IconModule = "@module",
  IconNamespace = "@module",
  IconNull = "@constant.builtin",
  IconNumber = "@number",
  IconObject = "@constant",
  IconOperator = "@operator",
  IconPackage = "@module",
  IconProperty = "@property",
  IconString = "@string",
  IconStruct = "@lsp.type.struct",
  IconTypeParameter = "@lsp.type.typeParameter",
  IconVariable = "@variable",
}

local status_groups = {}
local breadcrumbs

local function setup_highlights()
  status_groups = {}
  if breadcrumbs then
    breadcrumbs.stale = true
  end
  local specs = {}
  for name, link in pairs(LINKS) do
    specs[name] = { link = link }
  end
  for _, source in ipairs({ "Fs", "Diagnostics", "Lsp", "Qf", "Todo", "Picker" }) do
    for _, field in ipairs({ "Filename", "Basename", "Source", "Pos", "Count" }) do
      specs[source .. field] = { link = "Trouble" .. field }
    end
  end
  for name, spec in pairs(specs) do
    spec.default = true
    api.nvim_set_hl(0, "Trouble" .. name, spec)
  end
end

--- First use: highlights, the main-window tracker and LSP cache invalidation.
local initialised = false
local function init()
  if initialised then
    return
  end
  initialised = true
  setup_highlights()
  local group = api.nvim_create_augroup("weld_trouble", { clear = true })
  api.nvim_create_autocmd("ColorScheme", { group = group, callback = setup_highlights })
  api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, {
    group = group,
    callback = function()
      local win = api.nvim_get_current_win()
      if is_main(win) then
        last_main = win
      end
    end,
  })
  last_main = is_main(api.nvim_get_current_win()) and api.nvim_get_current_win() or nil
  api.nvim_create_autocmd({ "LspAttach", "LspDetach" }, {
    group = group,
    callback = function()
      symbols_cache, locations_cache = {}, {}
    end,
  })
  api.nvim_create_autocmd({ "BufDelete", "TextChanged", "TextChangedI" }, {
    group = group,
    callback = function(args)
      symbols_cache[args.buf] = nil
      locations_cache = {}
    end,
  })
end

---------------------------------------------------------------------------------------------------
-- API
---------------------------------------------------------------------------------------------------

local function find(opts)
  local mode = resolve(opts).mode
  for i = #views, 1, -1 do
    if not mode or views[i].opts.mode == mode then
      return views[i]
    end
  end
end

function M.is_open(opts)
  return find(opts) ~= nil
end

function M.open(opts)
  init()
  opts = type(opts) == "string" and { mode = opts } or opts or {}
  local resolved = resolve(opts)
  local view = not opts.new and find(opts)
  if view then
    if opts.refresh ~= false then
      view:refresh(nil, true)
    end
  elseif not resolved.mode then
    return notify("No mode specified", "ERROR")
  elseif not modes[resolved.mode] then
    return notify("Invalid mode `" .. resolved.mode .. "`", "ERROR")
  else
    view = new_view(resolved)
    view:open()
  end
  if resolved.focus then
    view:action("focus")
  end
  return view
end

function M.close(opts)
  local view = find(opts)
  if view then
    view:close()
  end
  return view
end

function M.toggle(opts)
  return (M.is_open(opts) and M.close or M.open)(opts)
end

for name in pairs(actions) do
  if not M[name] then
    M[name] = function(opts)
      opts = type(opts) == "string" and { mode = opts } or opts or {}
      local view = M.open(vim.tbl_extend("force", { refresh = name == "refresh" }, opts))
      if view and name ~= "refresh" then
        view:action(name, opts)
      end
      return view
    end
  end
end

--- Show picker results: { filename, lnum, col, text, severity? }.
function M.open_items(items)
  local has_text = false
  picker_items = vim.tbl_map(function(entry)
    has_text = has_text or entry.text ~= nil
    return new_item({
      source = "picker",
      buf = entry.bufnr,
      filename = entry.filename,
      pos = { entry.lnum or 1, (entry.col or 1) - 1 },
      item = entry,
    })
  end, items)
  return M.open(has_text and "picker" or "picker_files")
end

--- Symbols around the cursor of the main window, as statusline text on `hl_group`'s background.
function M.statusline(hl_group)
  if not breadcrumbs then
    init()
    local opts = resolve("symbols", { groups = {}, title = false, filter = { range = true }, format = "{kind_icon}{symbol.name:Normal}" })
    breadcrumbs = { text = "" }
    breadcrumbs.section = new_section(opts, nil, function()
      breadcrumbs.stale = true
      -- Later: this can run inside nvim_win_call, where a redraw paints a window of another tab.
      vim.schedule(vim.cmd.redrawstatus)
    end)
    breadcrumbs.section:listen()
    vim.schedule(function()
      breadcrumbs.section:refresh()
    end)
  end
  if vim.b.trouble_lualine == false then
    return ""
  end
  if breadcrumbs.stale or breadcrumbs.hl ~= hl_group then
    breadcrumbs.stale, breadcrumbs.hl = false, hl_group
    local parts = {}
    local function walk(node)
      if node.item then
        local out = {}
        for _, segment in ipairs(format(breadcrumbs.section.format, { item = node.item, node = node })) do
          local group = segment[2] or "Normal"
          if not status_groups[group] then
            local hl = api.nvim_get_hl(0, { name = group, link = false })
            hl.bg = api.nvim_get_hl(0, { name = hl_group or "StatusLine", link = false }).bg
            status_groups[group] = "TroubleStatusline" .. vim.tbl_count(status_groups)
            api.nvim_set_hl(0, status_groups[group], hl)
          end
          out[#out + 1] = ("%%#%s#%s%%*"):format(status_groups[group], (segment[1]:gsub("%%", "%%%%")))
        end
        parts[#parts + 1] = table.concat(out)
      end
      vim.tbl_map(walk, node.children)
    end
    walk(breadcrumbs.section.node)
    breadcrumbs.text = table.concat(parts, " ")
  end
  return breadcrumbs.text
end

---------------------------------------------------------------------------------------------------
-- :Trouble [mode] [action] [opts]
---------------------------------------------------------------------------------------------------

--- Lua-ish options ("filter.buf=0 win = { position = left }"): bare names are strings.
local function parse_options(input, opts)
  local parser = vim.treesitter.get_string_parser(input, "lua")
  local query = vim.treesitter.query.parse(
    "lua",
    [[
      (ERROR) @error
      (assignment_statement (variable_list name: (_)) @name)
      (assignment_statement (expression_list value: (_)) @value)
      (_ value: (identifier) @global (#has-ancestor? @global expression_list))
    ]]
  )
  local env, code, name, err = { vim = vim }, {}, "", nil
  function env.set(key, value)
    local keys = vim.split(key, ".", { plain = true })
    local target = opts
    for i = 1, #keys - 1 do
      target[keys[i]] = type(target[keys[i]]) == "table" and target[keys[i]] or {}
      target = target[keys[i]]
    end
    target[keys[#keys]] = value
  end
  for id, node in query:iter_captures(parser:parse()[1]:root(), input) do
    local capture, text = query.captures[id], vim.treesitter.get_node_text(node, input)
    if capture == "name" then
      name = text
    elseif capture == "value" then
      code[#code + 1] = ("set(%q, %s)"):format(name, text)
    elseif capture == "global" then
      env[text] = text
    else
      err = text
    end
  end
  local chunk, load_err = load(table.concat(code, "\n"), "trouble", "t", env)
  if err or not chunk then
    return err or load_err
  end
  local ok, run_err = pcall(chunk)
  return not ok and run_err or nil
end

local COMMANDS = { "open", "close", "toggle", "is_open" }
vim.list_extend(COMMANDS, vim.tbl_keys(actions))

local function parse_command(input)
  local positional, options = input:match("^%s*(.-)%s*([a-z%._]+%s*=.*)$")
  local ret, errors = { opts = {} }, {}
  for word in (positional or input):gmatch("%S+") do
    if modes[word] then
      ret.opts.mode = word
    elseif vim.tbl_contains(COMMANDS, word) then
      ret.action = word
    else
      errors[#errors + 1] = "Unknown argument: " .. word
    end
  end
  errors[#errors + 1] = options and parse_options(options, ret.opts)
  return ret, errors
end

function M.complete(prefix, line, col)
  local parsed = parse_command(line:sub(1, col):match("Trouble%s*(.*)$") or "")
  local out = {}
  if not parsed.opts.mode then
    out = mode_names()
  else
    if not parsed.action then
      out = vim.deepcopy(COMMANDS)
    end
    for name in pairs(DEFAULTS) do
      out[#out + 1] = name .. "="
    end
    vim.list_extend(out, { "new=true", "filter.buf=0", "filter.severity=" })
    for _, win in ipairs({ "win", "preview" }) do
      for _, option in ipairs({ "type=float", "type=split", "position=top", "position=bottom", "position=left", "position=right", "relative=editor", "relative=win", "size=" }) do
        out[#out + 1] = win .. "." .. option
      end
    end
  end
  out = vim.tbl_filter(function(candidate)
    return vim.startswith(candidate, prefix)
  end, out)
  table.sort(out)
  return out
end

function M.execute(input)
  if input:match("^%s*$") then
    vim.ui.select(mode_names(), {
      prompt = "Select Trouble Mode:",
      format_item = function(name)
        return ("%s (%s)"):format(camel(modes[name].desc or name, " "), name)
      end,
    }, function(name)
      if name then
        M.open(name)
      end
    end)
    return
  end
  local parsed, errors = parse_command(input)
  if #errors > 0 then
    return notify({ "Error parsing command:", "- input: `" .. input .. "`", "Errors:", unpack(errors) }, "ERROR")
  end
  M[parsed.action or "open"](parsed.opts)
end

M._internal = { resolve = resolve, parse_command = parse_command, build_tree = build_tree, new_item = new_item, matches = matches }

return M
