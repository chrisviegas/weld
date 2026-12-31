-- Derived from which-key.nvim v3 (Apache-2.0, folke): helix preset with LazyVim's options and spec.
local M = {}

local api = vim.api
local NS = api.nvim_create_namespace("weld_whichkey")
local TRIGGER_DESC = "which-key-trigger"
local AUTO_MODES = { n = true, x = true, s = true, o = true }
local SCROLL_DOWN, SCROLL_UP = "<C-D>", "<C-U>"

local mappings = {} ---@type table[] virtual mappings (descriptions, groups, plugins, proxies)
local plugins = {} ---@type table<string, {cols?: table[], expand: fun(): table[]}>
local bufs = {} ---@type table<integer, table<string, table>> per-buffer modes
local state ---@type table?

-- Keys --------------------------------------------------------------------------------------------

local KEY_ICONS = {
  Up = "\u{f062} ",
  Down = "\u{f063} ",
  Left = "\u{f060} ",
  Right = "\u{f061} ",
  C = "\u{f0634} ",
  M = "\u{f0635} ",
  D = "\u{f0633} ",
  S = "\u{f0636} ",
  CR = "\u{f0311} ",
  Esc = "\u{f12b7} ",
  ScrollWheelDown = "\u{f1550} ",
  ScrollWheelUp = "\u{f1551} ",
  NL = "\u{f0311} ",
  BS = "\u{f006e}",
  Space = "\u{f1050} ",
  Tab = "\u{f0312} ",
}
for i = 1, 12 do
  KEY_ICONS["F" .. i] = vim.fn.nr2char(0xf12ab + i - 1)
end

local function termcodes(str)
  return api.nvim_replace_termcodes(str, true, true, true)
end

local norm_cache, keys_cache = {}, {}

local function norm(lhs)
  norm_cache[lhs] = norm_cache[lhs] or vim.fn.keytrans(termcodes(lhs))
  return norm_cache[lhs]
end

--- Split a lhs into its keys, keeping <special> and multibyte keys whole.
local function split_keys(lhs)
  lhs = norm(lhs)
  if keys_cache[lhs] then
    return keys_cache[lhs]
  end
  local ret, special = {}, nil
  for _, char in ipairs(vim.fn.split(lhs, "\\zs")) do
    if char == "<" then
      special = "<"
    elseif special then
      special = special .. char
      if char == ">" then
        ret[#ret + 1] = special == "<lt>" and "<" or special
        special = nil
      end
    else
      ret[#ret + 1] = char
    end
  end
  keys_cache[lhs] = ret
  return ret
end

local function mapmode()
  local mode = api.nvim_get_mode().mode:gsub("\22", "v"):gsub("\19", "s"):lower()
  if mode:sub(1, 2) == "no" then
    return "o"
  elseif mode:sub(1, 1) == "v" then
    return "x"
  end
  return mode:sub(1, 1):match("[ncitsxo]") or "n"
end

local function in_macro()
  return vim.fn.reg_recording() ~= "" or vim.fn.reg_executing() ~= ""
end

local function is_nop(rhs)
  return type(rhs) == "string" and (rhs == "" or rhs:lower() == "<nop>")
end

local function default_register()
  if vim.g.loaded_clipboard_provider ~= 2 then
    return '"'
  end
  local cb = vim.o.clipboard
  return cb:find("unnamedplus") and "+" or cb:find("unnamed") and "*" or '"'
end

local function warn(msg)
  vim.notify(msg, vim.log.levels.WARN, { title = "which-key" })
end

-- Spec --------------------------------------------------------------------------------------------

local INHERIT = { "mode", "plugin", "preset", "icon", "buffer" }

--- Flatten a (nested) which-key spec into virtual mappings, one per mode.
local function parse(spec, ret, base)
  ret = ret or {}
  local opts = {}
  for _, field in ipairs(INHERIT) do
    opts[field] = spec[field] == nil and base and base[field] or spec[field]
  end
  if type(spec[1]) ~= "string" then
    for _, child in ipairs(spec) do
      parse(child, ret, opts)
    end
    return ret
  end
  local modes = opts.mode or "n"
  for _, mode in ipairs(type(modes) == "table" and modes or { modes }) do
    for _, m in ipairs(mode == "v" and { "x", "s" } or { mode }) do
      ret[#ret + 1] = {
        lhs = spec[1],
        rhs = spec[2],
        mode = m,
        desc = spec.desc or spec.group,
        group = spec.group ~= nil,
        proxy = spec.proxy,
        expand = spec.expand,
        buffer = opts.buffer,
        plugin = opts.plugin,
        preset = opts.preset,
        icon = opts.icon,
      }
    end
  end
  return ret
end

-- Tree --------------------------------------------------------------------------------------------

local Node = {}
Node.__index = Node

function Node.new(parent, key)
  local path = vim.list_extend({}, parent and parent.path or {})
  path[#path + 1] = key
  return setmetatable({
    parent = parent,
    key = key or "",
    path = path,
    keys = (parent and parent.keys or "") .. (key == "<" and "<lt>" or key or ""),
    kids = {},
  }, Node)
end

function Node:desc()
  if self.item then
    return self.item.desc
  end
  return self.mapping and self.mapping.desc or self.keymap and self.keymap.desc
end

function Node:special()
  return self.plugin or (self.mapping and self.mapping.proxy)
end

function Node:can_expand()
  return self.plugin or (self.mapping and (self.mapping.proxy or self.mapping.expand))
end

function Node:count()
  return vim.tbl_count(self:can_expand() and self:expand() or self.kids)
end

function Node:is_group()
  return self:can_expand() or next(self.kids) ~= nil
end

function Node:is_local()
  if self.path[1] == norm("<localleader>") or (self.keymap and self.keymap.buffer > 0) then
    return true
  end
  for _, child in pairs(self.kids) do
    if child:is_local() then
      return true
    end
  end
  return false
end

function Node:expand()
  if not self:can_expand() then
    return self.kids
  end
  local ret = {}
  if self.plugin then
    for i, item in ipairs(plugins[self.plugin].expand()) do
      local child = Node.new(self, item.key)
      child.item, child.order, child.action = item, i, item.action
      ret[item.key] = child
    end
  end
  local mapping = self.mapping
  if mapping and mapping.proxy then
    local root = self
    while root.parent do
      root = root.parent
    end
    local target = root:find(split_keys(mapping.proxy))
    for key, child in pairs(target and target:expand() or {}) do
      ret[key] = child
    end
  end
  if mapping and mapping.expand then
    for _, m in ipairs(parse(mapping.expand())) do
      local child = Node.new(self, m.lhs)
      child.mapping, child.action = m, m.rhs
      ret[m.lhs] = child
    end
  end
  for key, child in pairs(self.kids) do
    ret[key] = child
  end
  return ret
end

function Node:find(path, create)
  local node = self
  for _, key in ipairs(path) do
    local child = (create and node.kids or node:expand())[key]
    if not child then
      if not create then
        return
      end
      child = Node.new(node, key)
      node.kids[key] = child
    end
    node = child
  end
  return node
end

--- Breadth-first walk; `fn` returning false stops descending.
function Node:walk(fn)
  local queue, head = { self }, 1
  while queue[head] do
    local node = queue[head]
    head = head + 1
    if node == self or fn(node) ~= false then
      for _, child in pairs(node.kids) do
        queue[#queue + 1] = child
      end
    end
  end
end

local function add_mapping(root, keymap, virtual)
  local node = root:find(split_keys(keymap.lhs), true)
  node.plugin = node.plugin or keymap.plugin
  if not virtual then
    node.keymap = keymap
  elseif not (keymap.preset and node.keymap and node.keymap.desc) then
    node.mapping = keymap
  end
end

--- Drop ignored maps and groups that have nothing below them.
local function prune(node)
  for key, child in pairs(node.kids) do
    prune(child)
    local keep = child.keymap or (child.mapping and not child.mapping.group) or child:is_group()
    if not keep or (child.keymap and child.keymap.desc == "which_key_ignore") then
      node.kids[key] = nil
    end
  end
end

-- Triggers ----------------------------------------------------------------------------------------

local suspended = {} ---@type table<table, boolean>
local attach_timer = assert(vim.uv.new_timer())

local function is_mapped(mode, keys)
  local km
  pcall(api.nvim_buf_call, mode.buf, function()
    km = vim.fn.maparg(keys, mode.mode, false, true)
  end)
  return km and not vim.tbl_isempty(km) and not is_nop(km.rhs) and not vim.startswith(km.desc or "", TRIGGER_DESC)
end

local function set_triggers(mode, nodes)
  if not api.nvim_buf_is_valid(mode.buf) then
    return
  end
  local keep = {}
  for _, node in ipairs(nodes) do
    local keys = node.keys
    keep[keys] = true
    if not mode.triggers[keys] and not is_mapped(mode, keys) then
      vim.keymap.set(mode.mode, keys, function()
        M.start({ keys = keys })
      end, {
        buffer = mode.buf,
        nowait = true,
        desc = TRIGGER_DESC .. (node.plugin and " " .. node.plugin or ""),
      })
      mode.triggers[keys] = true
    end
  end
  for keys in pairs(mode.triggers) do
    if not keep[keys] then
      mode.triggers[keys] = nil
      if not is_mapped(mode, keys) then
        pcall(vim.keymap.del, mode.mode, keys, { buffer = mode.buf })
      end
    end
  end
end

--- Re-attach suspended triggers on the next tick, but never while a macro runs.
local function schedule_attach(mode)
  if mode then
    suspended[mode] = true
  end
  attach_timer:start(
    0,
    0,
    vim.schedule_wrap(function()
      if in_macro() then
        return vim.defer_fn(schedule_attach, 100)
      end
      for m in pairs(suspended) do
        suspended[m] = nil
        if not m.dead then
          set_triggers(m, m.nodes)
        end
      end
    end)
  )
end

local function suspend(mode)
  set_triggers(mode, {})
  schedule_attach(mode)
end

--- Single letters are only safe as triggers when Vim itself treats them as a pure prefix.
local function is_safe(node)
  if node.keymap or node:special() or next(node.kids) == nil then
    return false
  end
  return #node.path > 1 or not node.key:match("^%a$") or node.key:match("^[gzZ]$") ~= nil
end

local function update_mode(mode)
  mode.root = Node.new()
  local maps = api.nvim_get_keymap(mode.mode)
  vim.list_extend(maps, api.nvim_buf_get_keymap(mode.buf, mode.mode))
  for _, map in ipairs(maps) do
    if
      not vim.startswith(map.desc or "", TRIGGER_DESC)
      and not vim.startswith(map.lhs, "<Plug>")
      and not vim.startswith(map.lhs, "<SNR>")
    then
      add_mapping(mode.root, map, is_nop(map.rhs))
    end
  end
  for _, map in ipairs(mappings) do
    if map.mode == mode.mode and (not map.buffer or map.buffer == mode.buf) then
      add_mapping(mode.root, map, true)
    end
  end
  prune(mode.root)

  -- plugin and proxy triggers go first, so that their nowait wins
  mode.nodes = {}
  mode.root:walk(function(node)
    if node.keymap then
      return false
    elseif node:special() then
      mode.nodes[#mode.nodes + 1] = node
      return false
    end
  end)
  if AUTO_MODES[mode.mode] then
    mode.root:walk(function(node)
      if node.keymap then
        return false
      elseif is_safe(node) then
        mode.nodes[#mode.nodes + 1] = node
        return false
      end
    end)
  end
  schedule_attach(mode)
  vim.schedule(function()
    M.refresh()
  end)
end

local function clear(buf)
  for b, modes in pairs(bufs) do
    if not api.nvim_buf_is_valid(b) then
      bufs[b] = nil
    elseif not buf or b == buf then
      for _, mode in pairs(modes) do
        set_triggers(mode, {})
        mode.dead = true
      end
      bufs[b] = nil
    end
  end
end

--- The key tree for a buffer and mode, created (and its triggers attached) on first use.
local function get_mode(opts)
  opts = opts or {}
  local buf = opts.buf or api.nvim_get_current_buf()
  if not api.nvim_buf_is_valid(buf) then
    return
  end
  bufs[buf] = bufs[buf] or {}
  local name = opts.mode or mapmode()
  local mode = bufs[buf][name]
  if not mode then
    mode = { buf = buf, mode = name, triggers = {}, xo = name == "x" or name == "o" }
    bufs[buf][name] = mode
    update_mode(mode)
  elseif opts.update then
    update_mode(mode)
  end
  return mode
end

-- Icons -------------------------------------------------------------------------------------------

local GIT = { "\u{f02a2}", "Orange" }
local TEST = { "\u{f0c51}", "Red" }
local SEARCH = { "\u{f002} ", "Green" }
local FILE = { "\u{f0214}", "Cyan" }
local QUIT = { "\u{f0206} ", "Red" }

-- First match on the lower-cased description wins.
local ICON_RULES = {
  { "grug", { "\u{f06d4} ", "Blue" } },
  { "noice", { "\u{f0238}", "Orange" } },
  { "refactor", { "\u{f021} ", "Cyan" } },
  { "profiler", { "\u{26a1}", "Orange" } },
  { "%f[%a]git", GIT },
  { "terminal", { "\u{e795} ", "Red" } },
  { "find", SEARCH },
  { "search", SEARCH },
  { "test", TEST },
  { "lazy", { "\u{f04b2}", "Blue" } },
  { "buffer", FILE },
  { "file", FILE },
  { "window", { "\u{eb7f} ", "Blue" } },
  { "diagnostic", { "\u{f15ab} ", "Green" } },
  { "format", { "\u{e64e} ", "Cyan" } },
  { "debug", { "\u{f00e4} ", "Red" } },
  { "code", { "\u{f121} ", "Orange" } },
  { "notif", { "\u{f0d45} ", "Blue" } },
  { "toggle", { "\u{f204} ", "Yellow" } },
  { "session", { "\u{f0c7} ", "Azure" } },
  { "exit", QUIT },
  { "quit", QUIT },
  { "tab", { "\u{f04e9} ", "Purple" } },
  { "%f[%a]ai", { "\u{ee0d} ", "Green" } },
  { "ui", { "\u{f0675} ", "Cyan" } },
}

-- which-key shows the icon of the plugin that owns a key; these are the owners in the replaced config.
local OWNER_ICONS = {}
for _, owner in ipairs({
  {
    { "\u{f1970} ", "Purple" }, -- snacks.nvim
    '<Space> , . / : S dps fB fF fR fb fc ff fg fp fr gD gI gP gS gd gi gp gs n s" s/ sB sC sD sG sH sM sR sW sa sb'
      .. " sc sd sg sh si sj sk sl sm sp sq su sw uC un",
  },
  { { "\u{f1840}", "Cyan" }, "1 2 3 4 5 6 7 8 9 h H" }, -- harpoon
  { { "\u{f0645}", "Yellow" }, "E be e fE fe ge" }, -- neo-tree.nvim
  { { "\u{f0238}", "Orange" }, "sn sna snd snh snl snt" }, -- noice.nvim
  { { "\u{f0c7} ", "Azure" }, "qS qd ql qs" }, -- persistence.nvim
  { { "\u{f0756}", "Purple" }, "sT st xT xt" }, -- todo-comments.nvim
  { { "\u{f0645}", "Red" }, "cS cs xL xQ xX xx" }, -- trouble.nvim
  { { "\u{f06d4} ", "Blue" }, "sr" }, -- grug-far.nvim
  { { "\u{f1322}", "Grey" }, "cm" }, -- mason.nvim
}) do
  for key in owner[2]:gmatch("%S+") do
    OWNER_ICONS["<Space>" .. key] = owner[1]
  end
end
for _, key in ipairs({ "[t", "]t" }) do
  OWNER_ICONS[key] = { "\u{f0756}", "Purple" }
end
for _, key in ipairs({ "[q", "]q" }) do
  OWNER_ICONS[key] = { "\u{f0645}", "Red" }
end
for _, key in ipairs({ "<C-B>", "<C-F>" }) do
  OWNER_ICONS[key] = { "\u{f0238}", "Orange" }
end

--- The live state of a `weld.toggles` mapping.
---@return {name: string, get: fun(): boolean}?
local function toggle_of(node)
  if node.keymap and vim.startswith(node.keymap.desc or "", "Toggle ") then
    for lhs, toggle in pairs(require("weld.toggles").by_lhs) do
      if norm(lhs) == node.keys then
        return toggle
      end
    end
  end
end

local function desc_icon(desc)
  desc = desc:lower()
  for _, rule in ipairs(ICON_RULES) do
    if desc:find(rule[1]) then
      return rule[2][1], "WhichKeyIcon" .. rule[2][2]
    end
  end
end

--- The icon of a key map, from what owns it, the filetype of its buffer or its description.
function M.keymap_icon(keymap, desc)
  local icon = OWNER_ICONS[norm(keymap.lhs)]
  if icon then
    return icon[1], "WhichKeyIcon" .. icon[2]
  end
  if keymap.buffer > 0 and api.nvim_buf_is_valid(keymap.buffer) then
    local icons = require("weld.icons")
    local glyph, hl = icons.file(nil, vim.bo[keymap.buffer].filetype)
    if glyph ~= icons.file() then
      return glyph, hl
    end
  end
  return desc_icon(desc or keymap.desc or "")
end

local function icon_for(node)
  if node.parent and node.parent.plugin then
    return
  end
  local toggle = toggle_of(node)
  if toggle then
    return toggle.get() and "\u{f205} " or "\u{f204} ", toggle.get() and "WhichKeyIconGreen" or "WhichKeyIconYellow"
  end
  local icon = node.mapping and node.mapping.icon
  if icon then
    if icon.cat == "file" then
      return require("weld.icons").file(icon.name)
    end
    return icon[1], "WhichKeyIcon" .. icon[2]
  end
  local desc = node:desc() or ""
  local glyph, hl
  if node.keymap then
    glyph, hl = M.keymap_icon(node.keymap, desc)
  else
    glyph, hl = desc_icon(desc)
  end
  if glyph then
    return glyph, hl
  end
  if node.parent then
    return icon_for(node.parent)
  end
end

-- View --------------------------------------------------------------------------------------------

local view ---@type {buf: integer, win: integer, footer_buf: integer, footer_win: integer}?
local show_timer = assert(vim.uv.new_timer())
local redraw_timer = assert(vim.uv.new_timer())
local dw = vim.fn.strdisplaywidth

local function format_key(lhs)
  local ret = {}
  for i, key in ipairs(split_keys(lhs)) do
    local inner = key:match("^<(.+)>$")
    if inner then
      local parts = vim.split(inner == "NL" and "C-J" or inner, "-", { plain = true })
      for p, part in ipairs(parts) do
        if p == 1 or p ~= #parts or not part:match("^%w$") then
          parts[p] = KEY_ICONS[part] or part
        end
      end
      key = table.concat(parts)
    end
    ret[i] = key
  end
  return table.concat(ret)
end

local DESC_CLEANUP = {
  { "<Plug>%(?(.*)%)?", "%1" },
  { "^%+", "" },
  { "<[cC]md>", "" },
  { "<[cC][rR]>", "" },
  { "<[sS]ilent>", "" },
  { "^lua%s+", "" },
  { "^call%s+", "" },
  { "^:%s*", "" },
}

local function format_desc(desc)
  for _, repl in ipairs(DESC_CLEANUP) do
    desc = desc:gsub(repl[1], repl[2])
  end
  return desc
end

local function make_item(node, parent, as_leaf)
  local desc = node:desc()
  if not desc and node.keymap and (node.keymap.rhs or "") ~= "" then
    desc = node.keymap.rhs
  end
  local toggle = toggle_of(node)
  if toggle then
    desc = (toggle.get() and "Disable " or "Enable ") .. toggle.name
  end
  local count = (node:can_expand() or as_leaf) and 0 or vim.tbl_count(node.kids)
  if not desc and count > 0 then
    desc = count .. " keymap" .. (count > 1 and "s" or "")
  end
  local raw = node.key
  if parent ~= node and vim.startswith(node.keys, parent.keys) then
    raw = node.keys:sub(#parent.keys + 1)
  end
  local icon, icon_hl = icon_for(node)
  local group = node:is_group() and true or false
  local item = node.item or {}
  local key = format_key(raw)
  return {
    raw = raw,
    key = key,
    sep = "\u{279c}",
    icon = icon or "",
    icon_hl = icon_hl,
    lnum = item.lnum,
    value = item.value,
    desc = (group and "+" or "") .. format_desc(desc or ""),
    group = group,
    -- buffer-local first, plugin order, groups last, alphanumeric first, then natural order
    rank = {
      node.keymap and node.keymap.buffer ~= 0 and 0 or 1000,
      node.order or 1000,
      group and 1 or 0,
      key:find("^%w+$") and 0 or 1,
      key
        :gsub("%d+", function(d)
          return ("%09d"):format(tonumber(d))
        end)
        :lower(),
      key:lower() == key and 0 or 1,
    },
  }
end

local function sort_items(items)
  table.sort(items, function(a, b)
    for i, rank in ipairs(a.rank) do
      if rank ~= b.rank[i] then
        return rank < b.rank[i]
      end
    end
    return a.raw < b.raw
  end)
end

--- Lay the items out as one column of aligned cells that fits in `width`.
local function layout(items, cols, width)
  local widths, rows = {}, {}
  for r = 1, #items do
    rows[r] = {}
  end
  local free = width
  for c, col in ipairs(cols) do
    widths[c] = 0
    local blank = true
    for r, item in ipairs(items) do
      local value = tostring(item[col.key] or ""):gsub("%s*$", ""):gsub("\n", KEY_ICONS.NL)
      value = vim.fn.strtrans(value)
      blank = blank and not value:find("%S")
      rows[r][c] = value .. (c < #cols and " " or "")
      widths[c] = math.max(widths[c], dw(rows[r][c]))
    end
    if blank then
      widths[c] = 0
      for _, row in ipairs(rows) do
        row[c] = ""
      end
    end
    if not col.width then
      free = math.max(free - widths[c], 0)
    end
  end
  for c, col in ipairs(cols) do
    if col.width then
      widths[c] = math.min(widths[c], math.floor(free * col.width + 0.5))
      free = free - widths[c]
    end
    for _, row in ipairs(rows) do
      local value, w = row[c], dw(row[c])
      if w > widths[c] then
        local short = ""
        for i = 0, vim.fn.strchars(value) do
          short = short .. vim.fn.strcharpart(value, i, 1)
          if dw(short) >= widths[c] - 2 then
            break
          end
        end
        row[c] = short .. "\u{2026} "
      elseif col.right then
        row[c] = (" "):rep(widths[c] - w) .. value
      else
        row[c] = value .. (" "):rep(widths[c] - w)
      end
    end
  end
  return rows
end

--- Breadcrumb of the pressed keys, starting at the pending operator or visual mode.
local function title(node)
  local trail, did_op = {}, false
  while node do
    local desc = node:desc()
    desc = desc and "+" .. format_desc(desc) or format_key(node.key)
    node = node.parent
    if desc ~= "" then
      table.insert(trail, 1, desc)
    end
    if not node and not did_op and state.mode.xo then
      did_op = true
      local normal = get_mode({ buf = state.mode.buf, mode = "n" })
      node = normal and normal.root:find(split_keys(state.mode.mode == "x" and "v" or vim.v.operator))
    end
  end
  return #trail > 0 and " " .. table.concat(trail, " \u{bb} ") .. " " or ""
end

local function render(buf, lines, marks)
  vim.bo[buf].modifiable = true
  api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, NS, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
  vim.bo[buf].modifiable = false
end

local function open_float(config)
  local eventignore = vim.go.eventignore
  vim.go.eventignore = "all"
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "weld_whichkey"
  config.noautocmd = true
  local ok, win = pcall(api.nvim_open_win, buf, false, config)
  vim.go.eventignore = eventignore
  if not ok then
    pcall(api.nvim_buf_delete, buf, { force = true })
    error(win, 0)
  end
  for name, value in pairs({
    scrolloff = 0,
    foldenable = false,
    wrap = false,
    winbar = "",
    statusline = "",
    winhighlight = "Normal:WhichKeyNormal,FloatBorder:WhichKeyBorder,FloatTitle:WhichKeyTitle",
  }) do
    api.nvim_set_option_value(name, value, { scope = "local", win = win })
  end
  return buf, win
end

local function visible()
  return view ~= nil and api.nvim_win_is_valid(view.win) and api.nvim_win_is_valid(view.footer_win)
end

local function hide()
  show_timer:stop()
  local old = view
  view = nil
  local function close()
    for _, win in ipairs({ old.footer_win, old.win }) do
      if api.nvim_win_is_valid(win) and not pcall(api.nvim_win_close, win, true) then
        return vim.schedule(close)
      end
    end
  end
  if old then
    close()
  end
end

local function wanted(node)
  if state.filter.global == false then
    return node:is_local()
  end
  return true
end

local function collect(root, node, ret)
  if not wanted(node) then
    return
  end
  if state.filter.global == false and not node.plugin then
    if node.keymap then
      ret[#ret + 1] = make_item(node, root, true)
    end
    for _, child in pairs(node:expand()) do
      collect(root, child, ret)
    end
  else
    ret[#ret + 1] = make_item(node, root)
  end
end

local function show()
  if not (state and state.show and state.node:is_group()) then
    return hide()
  end
  local node, items = state.node, {}
  for _, child in pairs(node:expand()) do
    collect(node, child, items)
  end
  sort_items(items)

  local cols = {
    { key = "key", hl = "WhichKey", right = true },
    { key = "sep", hl = "WhichKeySeparator" },
    { key = "icon" },
  }
  if node.plugin then
    vim.list_extend(cols, plugins[node.plugin].cols or {})
    cols[#cols + 1] = { key = "value", hl = "WhichKeyValue", width = 0.5 }
  end
  cols[#cols + 1] = { key = "desc", width = 1 }

  local rows = layout(items, cols, math.min(60, vim.o.columns) - 3)
  local lines, marks, text_width = {}, {}, 0
  for r = 1, math.max(#items, 2) do
    local line = " "
    for c, value in ipairs(rows[r] or {}) do
      local key = cols[c].key
      local hl = cols[c].hl
      if key == "desc" then
        hl = items[r].group and "WhichKeyGroup" or "WhichKeyDesc"
      elseif key == "icon" then
        hl = items[r].icon_hl
      end
      if hl and value ~= "" then
        marks[#marks + 1] = { r - 1, #line, #line + #value, hl }
      end
      line = line .. value
    end
    lines[r] = line .. " "
    text_width = math.max(text_width, dw(lines[r]))
  end

  -- helix placement: bottom right, one cell away from the edges, the help line inside the border
  local columns, screen = vim.o.columns, vim.o.lines
  local width = math.min(columns, math.max(30, math.min(60, text_width + 2)))
  local height = math.min(screen, math.max(4, math.min(math.floor(screen * 0.75 + 0.5), #lines + 2))) + 1
  local config = {
    relative = "editor",
    style = "minimal",
    focusable = false,
    border = "rounded",
    title = { { title(node), "WhichKeyTitle" } },
    title_pos = "left",
    zindex = 1000,
    width = width - 2,
    height = height - 2,
    col = math.max(0, columns - width - 1),
    row = math.max(0, screen - height - vim.o.cmdheight - 1),
  }
  local crow, ccol = vim.fn.screenrow(), vim.fn.screencol()
  if
    crow >= config.row
    and crow <= config.row + config.height
    and ccol >= config.col
    and ccol <= config.col + config.width
  then
    config.row = crow + 1
    config.height = math.max(screen - config.row, 4)
  end

  local help = { { KEY_ICONS.Esc, " close" } }
  if node.parent then
    help[#help + 1] = { KEY_ICONS.BS, " back" }
  end
  if config.height < #lines + 1 then
    help[#help + 1] = { format_key(SCROLL_DOWN) .. "/" .. format_key(SCROLL_UP), " scroll" }
  end
  local foot, foot_marks = "", {}
  for i, segment in ipairs(help) do
    foot = foot .. (i > 1 and "  " or "")
    foot_marks[#foot_marks + 1] = { 0, #foot, #foot + #segment[1], "WhichKey" }
    foot = foot .. segment[1]
    foot_marks[#foot_marks + 1] = { 0, #foot, #foot + #segment[2], "WhichKeySeparator" }
    foot = foot .. segment[2]
  end
  local pad = math.max(0, math.floor((config.width - dw(foot)) / 2))
  for _, mark in ipairs(foot_marks) do
    mark[2], mark[3] = mark[2] + pad, mark[3] + pad
  end
  lines[#lines + 1] = ""

  local foot_config = {
    relative = "win",
    col = 0,
    row = config.height - 1,
    width = config.width,
    height = 1,
    zindex = 1001,
    border = "none",
    style = "minimal",
    focusable = false,
  }
  if visible() then
    foot_config.win = view.win
    api.nvim_win_set_config(view.win, config)
    api.nvim_win_set_config(view.footer_win, foot_config)
  else
    hide()
    local buf, win = open_float(config)
    foot_config.win = win
    local footer_buf, footer_win = open_float(foot_config)
    view = { buf = buf, win = win, footer_buf = footer_buf, footer_win = footer_win }
  end
  render(view.footer_buf, { (" "):rep(pad) .. foot }, foot_marks)
  render(view.buf, lines, marks)
  api.nvim_win_call(view.win, function()
    vim.fn.winrestview({ topline = 1 })
  end)
  vim.cmd.redraw()
end

local function safe_show()
  local ok, err = pcall(show)
  if not ok then
    hide()
    warn("Something went wrong:\n" .. err)
  end
end

local function update_view(opts)
  if visible() then
    return safe_show()
  end
  local delay = opts.delay or (state.node.plugin and 0 or 200)
  show_timer:start(math.max(0, delay - (opts.waited or 0)), 0, vim.schedule_wrap(safe_show))
end

local function scroll(up)
  local height = api.nvim_win_get_height(view.win)
  api.nvim_win_call(view.win, function()
    local top = vim.fn.winsaveview().topline + math.ceil((up and -1 or 1) * height / 2)
    top = math.max(1, math.min(top, api.nvim_buf_line_count(view.buf) - height + 1))
    vim.fn.winrestview({ topline = top, lnum = top })
  end)
end

-- State machine -----------------------------------------------------------------------------------

local function stop()
  if state then
    state = nil
    vim.schedule(function()
      if not state then
        hide()
      end
    end)
  end
end

--- Cancel a pending operator or visual mode.
local function cancel_pending()
  api.nvim_feedkeys(termcodes("<C-\\><C-n>"), "n", false)
  api.nvim_feedkeys(termcodes("<Esc>"), "n", false)
end

local function execute(node, key)
  local mode = state.mode
  if not node then
    -- An unknown <leader> key does nothing: feeding it would run its raw motions and edits.
    local first = state.node.path[1]
    if first and (first == norm("<leader>") or first == norm("<localleader>")) then
      local proxy = state.node.mapping and state.node.mapping.proxy
      if not proxy then
        return mode.mode == "o" and cancel_pending()
      end
      node = { keys = norm(proxy) .. (key == "<" and "<lt>" or key) }
    end
  end
  suspend(mode)
  if node and node.action then
    return node.action()
  end
  local keys = node and node.keys or (state.node.keys .. (key == "<" and "<lt>" or key or ""))
  if not mode.xo and mode.mode ~= "i" and mode.mode ~= "c" then
    if vim.v.count > 0 then
      keys = vim.v.count .. keys
    end
    if vim.v.register ~= default_register() then
      keys = '"' .. vim.v.register .. keys
    end
  end
  api.nvim_feedkeys(termcodes(keys), "mit", false)
end

--- Resolve `key` from the current node: returns the node to show next, or runs it and returns nil.
local function check(key)
  local node = state.node
  if key then
    node = node:expand()[key]
  end
  if node then
    local timedout = vim.o.timeout and vim.uv.hrtime() / 1e6 - state.started > vim.o.timeoutlen
    -- a node can be both a keymap and a group: timeoutlen and nowait decide
    local run = node.action or (node.keymap and (node.keymap.nowait == 1 or not timedout))
    if not run and node:count() > 0 then
      return node
    end
  elseif key == "<Esc>" then
    if state.mode.xo then
      cancel_pending()
    end
    return
  elseif key == "<BS>" then
    return state.node.parent or state.mode.root
  elseif visible() and (key == SCROLL_DOWN or key == SCROLL_UP) then
    scroll(key == SCROLL_UP)
    return state.node
  end
  execute(node, key)
end

--- Read keys until one leads to another node, runs something or cancels.
local function step()
  while true do
    redraw_timer:start(
      50,
      0,
      vim.schedule_wrap(function()
        api.nvim__redraw({ cursor = true, valid = true, flush = true })
      end)
    )
    local ok, char = pcall(vim.fn.getcharstr)
    if not ok or not state then
      return nil, true
    end
    local key = vim.fn.keytrans(char)
    if key == "<lt>" then
      key = "<"
    end
    -- <Esc> and a quick next key arrive as one Alt chord; split it unless mapped, as Neovim does
    local after_esc = key:match("^<M%-(.)>$")
    if after_esc and not state.node:expand()[key] and vim.fn.maparg(key, vim.fn.mode()) == "" then
      api.nvim_feedkeys(after_esc, "mit", false)
      key = "<Esc>"
    end
    local node = check(key)
    if not state or node ~= state.node then
      return node, key == "<Esc>"
    end
  end
end

local recursion = 0
local recursion_timer = assert(vim.uv.new_timer())

---@param opts? {keys?: string, mode?: string, buf?: integer, global?: boolean, loop?: boolean, defer?: boolean, delay?: number, waited?: number}
function M.start(opts)
  opts = opts or {}
  local mode = get_mode({ buf = opts.buf, mode = opts.mode, update = true })
  local node = mode and mode.root:find(split_keys(opts.keys or ""))
  if not mode or not node then
    return false
  end

  recursion = recursion + 1
  if not recursion_timer:is_active() then
    recursion_timer:start(500, 0, function()
      recursion = 0
    end)
  end
  if recursion > 50 then
    warn("Recursion detected.\nIs a keymap opening which-key itself?")
    return false
  end

  state = {
    mode = mode,
    node = node,
    filter = opts,
    started = vim.uv.hrtime() / 1e6 - (opts.waited or 0),
    show = opts.defer ~= true,
  }
  if not check() then
    state = nil
    return true
  end

  local exit = false
  while state do
    local current = get_mode({ buf = opts.buf, mode = opts.mode })
    if not current or current.mode ~= mode.mode then
      break
    end
    if state.show then
      update_view(opts)
    end
    local child, cancelled = step()
    if not child or not state then
      exit = cancelled
      break
    end
    state.node, state.show = child, true
  end
  redraw_timer:stop()

  if opts.loop and not exit then
    api.nvim_feedkeys("", "x", false) -- run what was fed before opening the popup again
    vim.schedule(function()
      M.start(opts)
    end)
  else
    state = nil
    hide()
  end
  return true
end

--- Re-render the open popup after its tree changed (e.g. an LSP attached).
function M.refresh()
  local mode = state and get_mode()
  if not mode or mode.mode ~= state.mode.mode then
    return
  end
  local node = mode.root:find(state.node.path)
  if node then
    state.node = node
    if visible() then
      safe_show()
    end
  end
end

---@param opts? table|string same options as `start`; a string is the keys
function M.show(opts)
  opts = type(opts) == "string" and { keys = opts } or opts or {}
  opts.delay = opts.delay or 0
  opts.waited = vim.o.timeoutlen
  if not M.start(opts) then
    warn(("No mappings found for mode `%s` and keys `%s`"):format(opts.mode or "n", opts.keys or ""))
  end
end

function M.add(spec)
  parse(spec, mappings)
  clear()
end

--- Whether a popup may start on this mode change without swallowing keys.
local function safe_change(match)
  if vim.startswith(match, "c:") or in_macro() or match:lower() == "v:v" then
    return false
  end
  return vim.fn.getcharstr(1) == ""
end

-- Plugins -----------------------------------------------------------------------------------------

local MARK_LABELS = {
  ["^"] = "Last position of cursor in insert mode",
  ["."] = "Last change in current buffer",
  ['"'] = "Last exited current buffer",
  ["0"] = "In last file edited",
  ["'"] = "Back to line in current buffer where jumped from",
  ["`"] = "Back to position in current buffer where jumped from",
  ["["] = "To beginning of previously changed or yanked text",
  ["]"] = "To end of previously changed or yanked text",
  ["<"] = "To beginning of last visual selection",
  [">"] = "To end of last visual selection",
}

plugins.marks = {
  cols = { { key = "lnum", hl = "Number", right = true } },
  expand = function()
    local items = {}
    local marks = vim.fn.getmarklist(api.nvim_get_current_buf())
    for _, mark in ipairs(vim.list_extend(marks, vim.fn.getmarklist())) do
      local key, buf, lnum = mark.mark:sub(2, 2), mark.pos[1], mark.pos[2]
      local line = buf ~= 0 and api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or nil
      local file = mark.file and vim.fn.fnamemodify(mark.file, ":p:~:.")
      items[#items + 1] = {
        key = key,
        desc = MARK_LABELS[key] or file and "file: " .. file or "",
        value = vim.trim(line or file or ""),
        lnum = lnum,
      }
    end
    return items
  end,
}

local REGISTERS = '*+"-:.%/#=_abcdefghijklmnopqrstuvwxyz0123456789'
local REGISTER_LABELS = {
  ['"'] = "last deleted, changed, or yanked content",
  ["0"] = "last yank",
  ["-"] = "deleted or changed content smaller than one line",
  ["."] = "last inserted text",
  ["%"] = "name of the current file",
  [":"] = "most recent executed command",
  ["#"] = "alternate buffer",
  ["="] = "result of an expression",
  ["+"] = "synchronized with the system clipboard",
  ["*"] = "synchronized with the selection clipboard",
  ["_"] = "black hole",
  ["/"] = "last search pattern",
}

plugins.registers = {
  expand = function()
    local items = {}
    -- without a display the clipboard is an OSC 52 query, which blocks until the terminal answers
    local clipboard = vim.g.clipboard and vim.g.clipboard.name
    local osc52 = clipboard == "OSC 52" or (clipboard == "WeldRemoteClipboard" and not vim.env.WAYLAND_DISPLAY)
    for key in REGISTERS:gmatch(".") do
      local value = ""
      if key:match("[%+%*]") and osc52 then
        value = "OSC 52 detected, register not checked to maintain compatibility"
      elseif not key:match("[%+%*]") or vim.g.loaded_clipboard_provider == 2 then
        local ok, content = pcall(vim.fn.getreg, key, 1)
        value = ok and content or ""
      end
      if value ~= "" then
        value = vim.fn.keytrans(value):gsub("<Space>", " "):gsub("<lt>", "<"):gsub("<NL>", "\n")
        items[#items + 1] = { key = key, desc = REGISTER_LABELS[key] or "", value = value }
      end
    end
    return items
  end,
}

plugins.spelling = {
  expand = function()
    if vim.v.count > 0 then
      return {}
    end
    local cword = vim.fn.expand("<cword>")
    local bad = vim.fn.spellbadword(cword)
    local word = bad[1] == "" and cword or bad[1]
    local items = {}
    for i, suggestion in ipairs(vim.fn.spellsuggest(word, 20, bad[2] == "caps")) do
      items[i] = {
        key = ("1234567890abcdefghij"):sub(i, i),
        desc = suggestion,
        action = function()
          vim.cmd("norm! " .. i .. "z=")
        end,
      }
    end
    return items
  end,
}

-- Dynamic groups ----------------------------------------------------------------------------------

local function numbered(items)
  table.sort(items, function(a, b)
    return a.desc < b.desc
  end)
  items = vim.list_slice(items, 1, 10)
  for i, item in ipairs(items) do
    item[1] = tostring(i - 1)
  end
  return items
end

local function buf_item(buf, action)
  local name = api.nvim_buf_get_name(buf)
  name = name == "" and "[No Name]" or vim.fn.fnamemodify(name, ":~:.")
  return { "", action, desc = name, icon = { cat = "file", name = name } }
end

local function expand_buffers()
  local items = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if buf ~= api.nvim_get_current_buf() and vim.bo[buf].buflisted then
      items[#items + 1] = buf_item(buf, function()
        api.nvim_set_current_buf(buf)
      end)
    end
  end
  return numbered(items)
end

local function expand_windows()
  local items = {}
  for _, win in ipairs(api.nvim_list_wins()) do
    if win ~= api.nvim_get_current_win() and api.nvim_win_get_config(win).relative == "" then
      items[#items + 1] = buf_item(api.nvim_win_get_buf(win), function()
        api.nvim_set_current_win(win)
      end)
    end
  end
  return numbered(items)
end

-- Descriptions of built-in keys -------------------------------------------------------------------

--- "key description" lines to a preset spec.
local function preset(mode, prefix, text)
  local spec = { mode = mode, preset = true }
  for key, desc in text:gmatch("(%S+) ([^\n]+)") do
    spec[#spec + 1] = { prefix .. key, desc = desc }
  end
  return spec
end

local PLUGIN_SPEC = {
  {
    plugin = "marks",
    icon = { "\u{f0e15} ", "Orange" },
    { "`", desc = "marks" },
    { "'", desc = "marks" },
    { "g`", desc = "marks" },
    { "g'", desc = "marks" },
  },
  {
    plugin = "registers",
    icon = { "\u{f014d} ", "Blue" },
    { '"', mode = { "n", "x" }, desc = "registers" },
    { "<c-r>", mode = { "i", "c" }, desc = "registers" },
  },
  { "z=", plugin = "spelling", icon = { "\u{efb3} ", "Red" }, desc = "Spelling Suggestions" },
}

local PRESETS = {
  preset(
    { "n", "x" },
    "",
    [[
! Run program
< Indent left
> Indent right
V Visual Line
c Change
d Delete
gU Uppercase
gu Lowercase
g~ Toggle case
gw Format
r Replace
v Visual
y Yank
zf Create fold
~ Toggle case]]
  ),
  preset(
    { "o", "x", "n" },
    "",
    [[
$ End of line
% Matching (){}[]
0 Start of line
F Move to prev char
G Last line
T Move before prev char
^ Start of line (non ws)
b Prev word
e Next end of word
f Move to next char
ge Prev end of word
gg First line
h Left
j Down
k Up
l Right
t Move before next char
w Next word
{ Prev empty line
} Next empty line
; Next ftFT
, Prev ftFT
/ Search forward
? Search backward
B Prev WORD
E Next end of WORD
W Next WORD]]
  ),
  { mode = { "o", "x" }, preset = true, { "a", group = "around" }, { "i", group = "inside" } },
  preset(
    { "o", "x" },
    "a",
    [[
" " string
' ' string
( [(]) block
) [(]) block
< <> block
> <> block
B [{]} block
W WORD with ws
[ [] block
] [] block
` ` string
b [(]) block
p paragraph
s sentence
t tag block
w word with ws
{ [{]} block
} [{]} block]]
  ),
  preset(
    { "o", "x" },
    "i",
    [[
" inner " string
' inner ' string
( inner [(])
) inner [(])
< inner <>
> inner <>
B inner [{]}
W inner WORD
[ inner []
] inner []
` inner ` string
b inner [(])
p inner paragraph
s inner sentence
t inner tag block
w inner word
{ inner [{]}
} inner [{]}]]
  ),
  { "<c-w>", mode = { "n", "x" }, preset = true, group = "window" },
  preset(
    { "n", "x" },
    "<c-w>",
    [[
+ Increase height
- Decrease height
< Decrease width
= Equally high and wide
> Increase width
T Break out into a new tab
_ Max out the height
h Go to the left window
j Go to the down window
k Go to the up window
l Go to the right window
o Close all other windows
q Quit a window
s Split window
v Split window vertically
w Switch windows
x Swap current with next
| Max out the width
H Move window to far left
J Move window to far bottom
K Move window to far top
L Move window to far right]]
  ),
  preset(
    "n",
    "",
    [[
H Home line of window (top)
L Last line of window
M Middle line of window
[% Previous unmatched group
[( Previous (
[< Previous <
[M Previous method end
[m Previous method start
[s Previous misspelled word
[{ Previous {
]% Next unmatched group
]( Next (
]< Next <
]M Next method end
]m Next method start
]s Next misspelled word
]{ Next {]]
  ),
  preset(
    "n",
    "z",
    [[
<CR> Top this line
= Spelling suggestions
A Toggle all folds under cursor
C Close all folds under cursor
D Delete all folds under cursor
E Delete all folds in file
H Half screen to the left
L Half screen to the right
M Close all folds
O Open all folds under cursor
R Open all folds
a Toggle fold under cursor
b Bottom this line
c Close fold under cursor
d Delete fold under cursor
e Right this line
g Add word to spell list
i Toggle folding
m Fold more
o Open fold under cursor
r Fold less
s Left this line
t Top this line
v Show cursor line
w Mark word as bad/misspelling
x Update folds
z Center this line]]
  ),
  preset(
    "n",
    "g",
    [[
% Cycle backwards through results
, Go to [count] newer position in change list
; Go to [count] older position in change list
N Search backwards and select
T Go to previous tab page
f Go to file under cursor
i Go to last insert
n Search forwards and select
t Go to next tab page
v Last visual selection
x Open file with system app]]
  ),
}

local LAZYVIM_SPEC = {
  mode = { "n", "x" },
  { "<leader><tab>", group = "tabs" },
  { "<leader>c", group = "code" },
  { "<leader>d", group = "debug" },
  { "<leader>dp", group = "profiler" },
  { "<leader>f", group = "file/find" },
  { "<leader>g", group = "git" },
  { "<leader>gh", group = "hunks" },
  { "<leader>q", group = "quit/session" },
  { "<leader>s", group = "search" },
  { "<leader>u", group = "ui" },
  { "<leader>x", group = "diagnostics/quickfix" },
  { "[", group = "prev" },
  { "]", group = "next" },
  { "g", group = "goto" },
  { "gs", group = "surround" },
  { "z", group = "fold" },
  { "<leader>b", group = "buffer", expand = expand_buffers },
  { "<leader>w", group = "windows", proxy = "<c-w>", expand = expand_windows },
  { "gx", desc = "Open with system app" },
}

-- Setup -------------------------------------------------------------------------------------------

local HIGHLIGHTS = {
  WhichKey = "Function",
  WhichKeyGroup = "Keyword",
  WhichKeyDesc = "Identifier",
  WhichKeySeparator = "Comment",
  WhichKeyValue = "Comment",
  WhichKeyIcon = "@markup.link",
  WhichKeyNormal = "NormalFloat",
  WhichKeyTitle = "FloatTitle",
  WhichKeyBorder = "FloatBorder",
  WhichKeyIconAzure = "Function",
  WhichKeyIconBlue = "DiagnosticInfo",
  WhichKeyIconCyan = "DiagnosticHint",
  WhichKeyIconGreen = "DiagnosticOk",
  WhichKeyIconGrey = "Normal",
  WhichKeyIconOrange = "DiagnosticWarn",
  WhichKeyIconPurple = "Constant",
  WhichKeyIconRed = "DiagnosticError",
  WhichKeyIconYellow = "DiagnosticWarn",
}

local function load()
  for _, spec in ipairs({ PLUGIN_SPEC, PRESETS, LAZYVIM_SPEC }) do
    parse(spec, mappings)
  end
  local ok, textobjects = pcall(function()
    return require("weld.textobjects").wk_spec()
  end)
  for _, item in ipairs(ok and textobjects or {}) do
    parse({ item.lhs, mode = item.mode, [item.group and "group" or "desc"] = item.desc }, mappings)
  end

  require("weld.hl").set("", HIGHLIGHTS)
  -- The icon colours of the first theme; another colorscheme brings back the links above, as in which-key.
  for name in pairs(HIGHLIGHTS) do
    local color = name:match("^WhichKeyIcon(.+)")
    local mini = color and api.nvim_get_hl(0, { name = "MiniIcons" .. color })
    if mini and (mini.link or mini.fg) and api.nvim_get_hl(0, { name = name }).default then
      api.nvim_set_hl(0, name, { link = "MiniIcons" .. color })
    end
  end

  local group = api.nvim_create_augroup("WeldWhichKey", { clear = true })
  api.nvim_create_autocmd("RecordingEnter", {
    group = group,
    callback = function(ev)
      clear(ev.buf)
      stop()
    end,
  })

  local hide_timer = assert(vim.uv.new_timer())
  api.nvim_create_autocmd({ "FocusLost", "FocusGained" }, {
    group = group,
    callback = function(ev)
      hide_timer:stop()
      if ev.event == "FocusLost" and state then
        hide_timer:start(
          5000,
          0,
          vim.schedule_wrap(function()
            if state then
              api.nvim_input("<esc>")
            end
          end)
        )
      end
    end,
  })

  local cooling = false -- never restart within the tick that was found unsafe
  api.nvim_create_autocmd("ModeChanged", {
    group = group,
    callback = function(ev)
      local mode = get_mode()
      if cooling then
        return
      end
      if not safe_change(ev.match) then
        if mode then
          suspend(mode)
        end
        cooling = true
        vim.defer_fn(function()
          cooling = false
        end, 0)
        stop()
      elseif mode and mode.xo then
        if not state then
          local raw = api.nvim_get_mode().mode
          M.start({ defer = raw == "V" or raw == "\22" })
        end
      elseif not ev.match:find("c") then
        stop()
      end
    end,
  })
  api.nvim_create_autocmd({ "LspAttach", "LspDetach", "BufReadPost", "BufNew" }, {
    group = group,
    callback = function(ev)
      clear(ev.buf)
    end,
  })

  local current_buf = api.nvim_get_current_buf()
  api.nvim_create_autocmd("BufEnter", {
    group = group,
    callback = function(ev)
      current_buf = ev.buf
      get_mode()
    end,
  })
  -- ModeChanged does not fire for every change (e.g. `:norm` in autocommands)
  assert(vim.uv.new_timer()):start(0, 50, function()
    local modes = bufs[current_buf]
    if not (modes and modes[mapmode()]) then
      vim.schedule(get_mode)
    end
  end)
end

function M.setup()
  if vim.v.vim_did_enter == 1 then
    vim.schedule(load)
  else
    api.nvim_create_autocmd("VimEnter", { once = true, callback = vim.schedule_wrap(load) })
  end

  api.nvim_create_user_command("WhichKey", function(cmd)
    local mode, keys = cmd.args:match("^([nixsotc]?)%s*(.*)$")
    M.show({ mode = mode ~= "" and mode or "n", keys = keys })
  end, { nargs = "*", desc = "Show keymaps" })
  vim.keymap.set("n", "<leader>?", function()
    M.show({ global = false })
  end, { desc = "Buffer Keymaps (which-key)" })
  vim.keymap.set("n", "<c-w><space>", function()
    M.show({ keys = "<c-w>", loop = true })
  end, { desc = "Window Hydra Mode (which-key)" })
end

return M
