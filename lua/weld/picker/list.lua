-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/core/list.lua
local api = vim.api
local R = require("weld.round")
local U = require("weld.picker.util")
local H = require("weld.picker.highlight")
local Win = require("weld.picker.win")
local native = require("weld.native").load()

local M = {}
M.__index = M

local ns = api.nvim_create_namespace("weld.picker.list")
local ns_pill = api.nvim_create_namespace("weld.picker.list.pill")

local function minmax(value, min, max)
  return math.max(min, math.min(value, max))
end

local SCROLL_WHEEL_UP = U.keycode("<ScrollWheelUp>")
local SCROLL_WHEEL_DOWN = U.keycode("<ScrollWheelDown>")

local lists = setmetatable({}, { __mode = "v" })

-- track mouse scrolling
vim.on_key(function(key, typed)
  key = typed or key
  if key ~= SCROLL_WHEEL_UP and key ~= SCROLL_WHEEL_DOWN then
    return
  end
  local up = key == SCROLL_WHEEL_UP
  local mouse_win = vim.fn.getmousepos().winid
  local list = lists[mouse_win]
  if list and list.win:valid() then
    vim.schedule(function()
      if list and list.win:valid() then
        list:scroll((up and -1 or 1) * list.state.mousescroll)
      end
    end)
    return "" -- on Neovim 0.11, this will prevent the default scroll
  end
end)

function M.new(picker)
  local self = setmetatable({}, M)
  self.picker = picker
  self.selected = {}
  self.selected_map = {}
  self.win = Win.new(U.merge(picker.opts.win.list, {
    minimal = true,
    on_win = function()
      self:on_show()
      lists[self.win.win] = self
    end,
    bo = { modifiable = false, filetype = "weld_picker_results" },
    wo = {
      foldenable = false,
      foldmethod = "manual",
      cursorline = false,
      winhighlight = "NormalFloat:Normal",
    },
  }))
  self.visible, self.names, self.width = {}, {}, 0
  self.top, self.cursor = 1, 1
  self.state = { rows = 0, height = 0, scrolloff = 0, scroll = 0, mousescroll = 1 }
  self.dirty = true

  self.win:on("CursorMoved", function()
    if not self.win:valid() then
      return
    end
    local row = api.nvim_win_get_cursor(self.win.win)[1]
    if row ~= self:idx2row(self.cursor) then
      self:move(self:row2idx(row), true, true)
    end
  end, { buf = true })

  self.win:on({ "VimResized", "WinResized" }, function()
    if not self.win:win_valid() then
      return
    end
    if api.nvim_win_get_height(self.win.win) ~= self.state.rows then
      self:update({ force = true })
    end
  end)

  local focused = false
  self.win:on({ "WinEnter", "WinLeave" }, function()
    local f = api.nvim_get_current_win() == self.win.win
    if focused ~= f then
      focused = f
      self:update_cursorline()
    end
  end)

  return self
end

-- View the list at the given cursor and top.
function M:view(cursor, top, render)
  if top then
    self:scroll(top, true, false)
  end
  self:move(cursor, true, render)
  if self.cursor < cursor then
    self.target = { cursor = cursor, top = top }
  else
    self.target = nil
  end
end

-- Sets the target cursor/top for the next render.
-- Useful to keep the cursor/top, right before triggering a `find`.
-- If an existing target is set, it will be kept, unless `opts.force` is set.
function M:set_target(cursor, top, opts)
  if self.target and not (opts and opts.force) then
    return
  end
  self.target = { cursor = cursor or self.cursor, top = top or self.top }
end

function M:idx2row(idx)
  return idx - self.top + 1
end

function M:row2idx(row)
  return row + self.top - 1
end

-- `height` counts items: on a page with room there is a blank row between two of them, and one above the first, which
-- is the window bar.
function M:measure()
  local rows, layout = api.nvim_win_get_height(self.win.win), self.picker.layout
  self.airy = rows >= 13 and not layout.panel and not layout.split
  self.wo = nil -- a layout update resets them
  self.state.rows = rows
  self.state.height = self.airy and math.floor((rows - 1) / 2) or rows
  self.state.scroll = math.max(math.floor(self.state.height / 2), 1)
end

function M:on_show()
  self.state.scrolloff = vim.wo[self.win.win].scrolloff
  self.state.mousescroll = tonumber(vim.o.mousescroll:match("ver:(%d+)")) or 1
  U.wo(self.win.win, { scrolloff = 0 })
  self:update({ force = true })
end

function M:count()
  return self.picker.view:count()
end

function M:get(rank)
  return self.picker.view:at(rank)
end

function M:close()
  self.win:destroy()
  for w, l in pairs(lists) do
    if l == self then
      lists[w] = nil
    end
  end
end

function M:update(opts)
  if opts and opts.force and self.win:valid() then
    self.dirty = true
    self:measure()
  end
  self:render()
end

function M:select_all()
  if #self.selected == self:count() then
    return self:set_selected()
  end
  local all = {}
  for i = 1, self:count() do
    all[i] = self:get(i)
  end
  self:set_selected(all)
end

function M:scrolloff()
  local scrolloff = math.min(self.state.scrolloff, math.floor((self:height() - 1) / 2))
  local offset = math.min(self.cursor, self:count() - self.cursor)
  return offset > scrolloff and scrolloff or 0
end

function M:scroll(to, absolute, render)
  local old_top = self.top
  self.top = absolute and to or self.top + to
  local maxtop = self:count() - self:height() + 1
  self.top = minmax(self.top, 1, maxtop)
  if self.top == maxtop or self.top == 1 then
    self.cursor = absolute and to or self.cursor + to
  end
  local scrolloff = self:scrolloff()
  self.cursor = minmax(self.cursor, self.top + scrolloff, self.top + self:height() - 1 - scrolloff)
  self.dirty = self.dirty or self.top ~= old_top
  if render ~= false then
    self:render()
  end
end

function M:move(to, absolute, render)
  local old_top = self.top
  local height = self:height()
  if height <= 1 then
    self.cursor, self.top = 1, 1
  else
    self.cursor = absolute and to or self.cursor + to
    if self.picker.resolved_layout.cycle then
      self.cursor = (self.cursor - 1) % self:count() + 1
    end
    self.cursor = minmax(self.cursor, 1, self:count())
    local scrolloff = self:scrolloff()
    self.top = minmax(self.top, self.cursor - self:height() + scrolloff + 1, self.cursor - scrolloff)
  end
  self.dirty = self.dirty or self.top ~= old_top
  if render ~= false then
    self:render()
  end
end

function M:current()
  return self:get(self.cursor)
end

function M:height()
  return math.min(self.state.height, self:count())
end

-- Toggle selection of current item
function M:select(item)
  if item == nil and vim.fn.mode():find("^[vV]") and api.nvim_get_current_buf() == self.win.buf then
    -- stop visual mode
    vim.cmd("normal! " .. vim.fn.mode():sub(1, 1))
    local from = api.nvim_buf_get_mark(0, "<")
    local to = api.nvim_buf_get_mark(0, ">")
    for i = math.min(from[1], to[1]), math.max(from[1], to[1]) do
      local it = self:get(self:row2idx(i))
      if it then
        self:select(it)
      end
    end
    return
  end
  item = item or self:current()
  if not item then
    return
  end
  if self:unselect(item) then
    return
  end
  local key = self:select_key(item)
  self.selected_map[key] = item
  table.insert(self.selected, item)
  self.picker.input:update()
  self.dirty = true
  self:render()
end

function M:unselect(item)
  item = item or self:current()
  if not item then
    return
  end
  local key = self:select_key(item)
  if not self.selected_map[key] then
    return
  end
  self.selected_map[key] = nil
  self.selected = vim.tbl_filter(function(v)
    return self:select_key(v) ~= key
  end, self.selected)
  self.picker.input:update()
  self.dirty = true
  self:render()
  return true
end

function M:select_key(item)
  item._select_key = item._select_key
    or U.text(item, { "text", "file", "key", "id", "pos", "end_pos" })
  return item._select_key
end

function M:set_selected(items)
  items = items or {}
  self.selected = items
  self.selected_map = {}
  for _, item in ipairs(items) do
    self.selected_map[self:select_key(item)] = item
  end
  self.picker.input:update()
  self.dirty = true
  self:update()
end

function M:is_selected(item)
  return self.selected_map[self:select_key(item)] ~= nil
end

-- Text and extmarks of an item, with selection prefix and match highlights.
function M:format(item)
  U.resolve(item)
  local prefix = { { "  " } }
  if #self.selected > 0 then
    prefix = { { " " }, { self:is_selected(item) and "● " or "  ", "WeldAccent", virtual = true } }
  end
  local text, extmarks = H.to_text(prefix)

  local line = self.picker.format(item, self.picker)
  while #line > 0 and type(line[#line][1]) == "string" and line[#line][1]:find("^%s*$") do
    table.remove(line)
  end
  local line_text, line_extmarks = H.to_text(line, { offset = #text })
  vim.list_extend(extmarks, line_extmarks)
  text = text .. line_text

  local pattern = vim.trim(self.picker.input.filter.pattern)
  if pattern ~= "" then
    -- Highlight match positions for field patterns, then for the text
    local fields = native.picker_pattern(pattern)
    for _, extmark in ipairs(extmarks) do
      if extmark.col and extmark.end_col and extmark.field and vim.tbl_contains(fields, extmark.field) then
        local value = text:sub(extmark.col + 1, extmark.end_col)
        H.matches(extmarks, native.picker_positions(pattern, value, extmark.field, item.file ~= nil), extmark.col + 1)
      end
    end
    H.matches(extmarks, native.picker_positions(pattern, (text:gsub("%s*$", "")), nil, item.file ~= nil), 1)
  end

  local search = U.parse(vim.trim(self.picker.input.filter.search))
  if search ~= "" and not item.positions then
    local ok, re = pcall(vim.regex, search)
    local from, to = 0, nil
    if ok then
      from, to = re:match_str(text)
    end
    if ok and from then
      extmarks[#extmarks + 1] = { col = from, end_col = to, hl_group = "WeldAccent" }
    end
  end
  return text, extmarks
end

-- `text` in its place: what has `side = "right"` ends at the right side and gives way first when there is no room for all
-- of it, `side = "skip"` is only there to be matched. The extmarks move along. Also returns how long the left side is.
function M.arrange(text, extmarks, width)
  local parts, sides = {}, { "", "" } -- parts: from, to, side, where it starts there
  local pos = 0
  local function add(to, side)
    if to > pos then
      parts[#parts + 1] = { pos, to, side, side and #sides[side] or 0 }
      if side then
        sides[side] = sides[side] .. text:sub(pos + 1, to)
      end
      pos = to
    end
  end
  local inline = 0
  for _, extmark in ipairs(extmarks) do
    if extmark.side then
      add(extmark.col, 1)
      add(extmark.end_col, extmark.side == "right" and 2 or nil)
    elseif extmark.virt_text_pos == "inline" then
      inline = inline + H.offset(extmark.virt_text, { char_idx = true })
    end
  end
  add(#text, 1)

  local left, right = sides[1], sides[2]
  if right ~= "" then
    left = left:gsub("%s+$", "")
  end
  local room = width - 2 - inline -- the end of the pill and a blank
  local wide, needed = api.nvim_strwidth(left), api.nvim_strwidth(right)
  local cut = 0 -- bytes taken from the start of the right side
  if needed > 0 and wide + 3 + needed > room then
    local keep = math.max(room - wide - 3, math.min(needed, math.floor(room * 0.45)))
    if keep < math.min(needed, 5) then
      right, needed = "", 0
    elseif keep < needed then
      local short = U.truncate(right, keep, true):gsub("^…[^/]+/", "…/") -- a path loses whole directories
      cut, right, needed = #right - #short + #"…", short, api.nvim_strwidth(short)
    end
  end
  local limit = needed > 0 and room - needed - 3 or room
  local kept = #left
  if wide > limit then
    local short = U.truncate(left, math.max(limit, 1))
    kept, left, wide = #short - #"…", short, limit
  end
  local start = #left
  if needed > 0 then
    local gap = (" "):rep(room - wide - needed)
    start, text = start + #gap, left .. gap .. right
  else
    text = left
  end

  local ret = {}
  for _, extmark in ipairs(extmarks) do
    local col = extmark.col or 0
    for _, part in ipairs(parts) do
      if col < part[2] or part == parts[#parts] then
        local side, delta = part[3], part[4] - part[1]
        local from, to = col + delta, extmark.end_col and math.min(extmark.end_col, part[2]) + delta
        if side == 1 and from < kept then
          extmark.col, extmark.end_col = from, to and (to > kept and #left or to)
          ret[#ret + 1] = extmark
        elseif side == 2 and needed > 0 and (to or from) > cut then
          local shift = start - cut + (cut > 0 and #"…" or 0)
          extmark.col, extmark.end_col = from > cut and from + shift or start, to and to + shift
          ret[#ret + 1] = extmark
        end
        break
      end
    end
  end
  return text, ret, #left
end

function M:_render(item, row)
  local text, extmarks, name = self:format(item)
  text, extmarks, name = M.arrange(text:gsub("[\r\n]", " "), extmarks, self.width)
  self.names[row] = name
  api.nvim_buf_set_lines(self.win.buf, row - 1, row, false, { text })
  for _, extmark in ipairs(extmarks) do
    local col = extmark.col
    extmark.col = nil
    extmark.row = nil
    extmark.field = nil
    extmark.side = nil
    pcall(api.nvim_buf_set_extmark, self.win.buf, ns, row - 1, col, extmark)
  end
end

-- The pill of the chosen row: the cursor line between two round ends. With blank rows around it, it takes half of
-- each: the one above the first item is the window bar.
function M:update_cursorline()
  if not self.win:win_valid() then
    return
  end
  local focused, panel = self.picker:is_focused(), self.picker.layout.panel
  local tone = self.picker.layout:tone("list")
  local color = focused and "WeldPill" or panel and "Visual" or "WeldPanel"
  local buf, row = self.win.buf, self:idx2row(self.cursor) - 1
  local chosen = self:count() > 0 and row >= 0 and row < api.nvim_buf_line_count(buf)
  local tall = self.airy and chosen and R.tall(self.width, color)
  local bar = self.airy and " " or ""
  if tall and row == 0 then
    bar = ""
    for _, chunk in ipairs(tall.top) do
      bar = bar .. "%#" .. chunk[2] .. "#" .. chunk[1]
    end
  end
  local wo = {
    cursorline = self:count() > 0,
    winbar = bar,
    winhighlight = ("NormalFloat:%s,CursorLine:%s,WinBar:Normal,WinBarNC:Normal"):format(tone, color),
  }
  if not vim.deep_equal(wo, self.wo) then
    self.wo = wo
    U.wo(self.win.win, wo)
  end
  api.nvim_buf_clear_namespace(buf, ns_pill, 0, -1)
  for i = 0, (self.airy and #self.visible or 0) - 1 do
    local below = tall and (i == row and tall.bottom or i == row - 1 and tall.top) or { { "" } }
    api.nvim_buf_set_extmark(buf, ns_pill, i, 0, { virt_lines = { below }, strict = false })
  end
  if wo.cursorline and chosen then
    local edge = not focused and "WeldPanelEdge" or tone == "WeldPanel" and "WeldPillEdge" or "WeldPillEdgeLoose"
    local left, right = tall and tall.left or { R.LEFT, edge }, tall and tall.right or { R.RIGHT, edge }
    api.nvim_buf_set_extmark(buf, ns_pill, row, 0, { virt_text = { left }, virt_text_pos = "overlay" })
    api.nvim_buf_set_extmark(buf, ns_pill, row, 0, { virt_text = { right }, virt_text_win_col = self.width - 1 })
    api.nvim_buf_set_extmark(buf, ns_pill, row, 0, { end_col = self.names[row + 1] or 0, hl_group = "SnacksPickerBold", strict = false })
  end
end

function M:render()
  if not self.win:valid() then
    return
  end
  -- the target is meant for the new results, not for the old ones still on screen
  if self.target and self.picker.view == self.picker.run then
    self:view(self.target.cursor, self.target.top, false)
    if not self.picker:is_active() then
      self.target = nil
    end
  else
    self:move(0, false, false)
    self:scroll(0, false, false)
  end

  -- Streaming updates only redraw when a visible row changed.
  local visible = {}
  for i = self.top, math.min(self:count(), self.top + self:height() - 1) do
    visible[#visible + 1] = self:get(i)
    self.dirty = self.dirty or visible[#visible] ~= self.visible[#visible]
  end
  local redraw = self.dirty or #visible ~= #self.visible
  if redraw then
    self.dirty = false
    self.visible = visible
    self.width = api.nvim_win_get_width(self.win.win)
    self.names = {} -- length of what is at the left, by row
    api.nvim_win_call(self.win.win, function()
      vim.fn.winrestview({ topline = 1, leftcol = 0 })
    end)
    api.nvim_buf_clear_namespace(self.win.buf, ns, 0, -1)
    vim.bo[self.win.buf].modifiable = true
    api.nvim_buf_set_lines(self.win.buf, 0, -1, false, vim.split(("\n"):rep(self.state.height), "\n"))
    for row, item in ipairs(visible) do
      self:_render(item, row)
    end
    vim.bo[self.win.buf].modifiable = false
  end

  -- Fix cursor and cursorline
  self:update_cursorline()
  local row = self:idx2row(self.cursor)
  local at = api.nvim_win_get_cursor(self.win.win)
  if at[1] ~= row or at[2] < 2 then
    api.nvim_win_set_cursor(self.win.win, { row, 2 }) -- a block cursor leaves the end of the pill alone
  end
  if redraw then
    self.win:redraw()
  end

  -- check if current item changed
  local current = self:current()
  if not self.target and self._current ~= current then
    self._current = current
    if not self.did_preview then
      -- show first preview instantly
      self.did_preview = true
      self.picker:show_preview()
    else
      vim.schedule(function()
        self.picker:show_preview()
      end)
    end
  end
end

return M
