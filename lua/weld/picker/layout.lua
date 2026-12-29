-- Where the windows of a picker go. The rest of the picker only knows their names. Three forms:
--   page   covers the screen above the bar; the prompt is a field, results and preview are loose on the editor's own background
--   split  a page inside a split window (`position`)
--   panel  a rounded panel (`panel`), for menus and for pickers that show their items in the code behind it
-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): layout.lua
local api = vim.api
local R = require("weld.round")
local U = require("weld.picker.util")
local Win = require("weld.picker.win")

local M = {}
M.__index = M

-- Open on top of the floats that are already there, except very high ones (notifications, completion).
local function next_zindex()
  local zindex = 50
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local other = api.nvim_win_get_config(win).zindex or 0
    if other > zindex and other < 100 then
      zindex = other + 2
    end
  end
  return zindex
end

function M.new(opts)
  local self = setmetatable({}, M)
  local spec = opts.layout
  self.opts = opts
  self.win_opts = {}
  self.wins = opts.wins
  self.split = spec.position ~= nil
  self.zindex = self.split and 30 or next_zindex() + 2
  self.root = Win.new({
    minimal = true,
    position = spec.position,
    focusable = false,
    mouse = true, -- a click between the windows of the picker does not reach the code
    resize = false,
    noautocmd = true,
    zindex = self.zindex,
    bo = { filetype = "weld_picker_box", buftype = "nofile" },
    w = { weld_picker_layout = true },
    wo = { winhighlight = "NormalFloat:Normal" },
    width = spec.width,
    height = spec.height,
  })

  for w, win in pairs(self.wins) do
    self.win_opts[w] = vim.deepcopy(win.opts)
    if win.opts.relative == "win" then
      win.layout = false
    end
  end

  -- close layout when any win is closed
  self.root:on("WinClosed", function(_, ev)
    if self.closed then
      return true
    end
    local wid = tonumber(ev.match)
    for _, win in pairs(self:get_wins()) do
      if win.win == wid then
        self:close()
        return true
      end
    end
  end)

  self.root:on("WinResized", function(_, ev)
    if self.closed then
      return true
    end
    if not self.root:on_current_tab() then
      return
    end
    local sp = vim.fn.screenpos(self.root.win, 1, 1)
    if not vim.deep_equal(sp, self.screenpos) then
      self.screenpos = sp
      return self:update()
    else
      if vim.tbl_contains(vim.v.event.windows, self.root.win) then
        return self:update()
      end
      for _, win in pairs(self.wins) do
        if win:win_valid() and vim.tbl_contains(vim.v.event.windows, win.win) then
          local width_diff = api.nvim_win_get_width(win.win) - win.opts.width
          local height_diff = api.nvim_win_get_height(win.win) - win.opts.height
          if width_diff ~= 0 then
            api.nvim_win_set_width(self.root.win, api.nvim_win_get_width(self.root.win) + width_diff)
          end
          if height_diff ~= 0 then
            api.nvim_win_set_height(self.root.win, api.nvim_win_get_height(self.root.win) + height_diff)
          end
          if width_diff ~= 0 or height_diff ~= 0 then
            return self:update()
          end
        end
      end
    end
  end)

  -- update layout on VimResized
  self.root:on("VimResized", function()
    if not self.root:on_current_tab() then
      return
    end
    self:update()
  end)
  return self
end

function M:needs_layout(win)
  return self.wins[win].layout ~= false and not self:is_hidden(win)
end

-- Check if a window is hidden
function M:is_hidden(win)
  return self.opts.hidden and vim.tbl_contains(self.opts.hidden, win)
end

-- Toggle a window
function M:toggle(win, enable, on_update)
  self.opts.hidden = self.opts.hidden or {}
  local enabled = not self:is_hidden(win)
  if enable == nil then
    enable = not enabled
  end
  if enable == enabled then
    return
  end
  if enable then
    self.opts.hidden = vim.tbl_filter(function(w)
      return w ~= win
    end, self.opts.hidden)
  else
    table.insert(self.opts.hidden, win)
  end
  if on_update then
    on_update(enable)
  end
  self:update()
end

local function fit(value, min, max)
  return math.max(min, math.min(value, max))
end

-- A share of the total below 1, else cells.
local function size(value, total)
  return value < 1 and math.floor(total * value) or value
end

-- Rows and columns of the root and, relative to it, of the windows.
function M:measure()
  local spec, at = self.opts.layout, {}
  local columns, lines = vim.o.columns, R.bottom()
  local preview = self:needs_layout("preview")
  self.panel = spec.panel and not self.split and not self.opts.fullscreen

  if self.panel then
    local width = fit(size(spec.width, columns), spec.min_width or 1, math.min(spec.max_width or columns, columns - 2))
    local below = preview and spec.below and math.floor(lines * 0.4) or 0
    local around = 4 + (below > 0 and below + 1 or 0) -- the rims, the prompt and a blank row
    local height = fit(size(spec.height, lines), 1, math.max(lines - around, 1))
    at.root = {
      row = spec.bottom and lines - height - around or spec.top or math.floor((lines - height - around) / 2),
      col = math.floor((columns - width) / 2),
      width = width,
      height = height + around,
    }
    at.input = { row = 1, col = 3, width = width - 6, height = 1 }
    at.list = { row = 3, col = 1, width = width - 2, height = height }
    if below > 0 then
      at.preview = { row = 4 + height, col = 3, width = width - 6, height = below }
    elseif preview then
      at.list.width = math.floor(width * 0.4)
      at.preview = { row = 3, col = at.list.width + 3, width = width - at.list.width - 5, height = height }
    end
    return at
  end

  if self.split then
    columns, lines = api.nvim_win_get_width(self.root.win), api.nvim_win_get_height(self.root.win)
  end
  at.root = { row = 0, col = 0, width = columns, height = lines }
  local full = self.opts.fullscreen
  local margin = full and 0 or columns >= 100 and 4 or 1
  local width = math.min(columns - 2 * margin, full and columns or 200)
  local left = math.floor((columns - width) / 2)
  local field = math.min(fit(math.floor(columns * 0.6), 48, 100), columns - 2)
  self.field = { col = math.floor((columns - field) / 2), width = math.max(field, 9) }
  at.input = { row = 1, col = self.field.col + 4, width = self.field.width - 8, height = 1 }

  local roomy = lines >= 30
  local top = roomy and 5 or 4
  local height = math.max(lines - top - (roomy and 1 or 0), 1)
  at.list = { row = top, col = left, width = width, height = height }
  if preview and spec.below then
    local below = math.floor(lines * 0.4)
    at.list.height = math.max(height - below - 1, 1)
    at.preview = { row = top + at.list.height + 1, col = left, width = width, height = below }
  elseif preview then
    at.list.width = math.min(math.floor(width * 0.45), 90)
    local col = left + at.list.width + 4
    at.preview = { row = top, col = col, width = math.max(left + width - col, 1), height = height }
  elseif not full and margin > 1 then
    at.list.col, at.list.width = self.field.col, self.field.width
  end
  -- a list with room for blank rows between items (`list.lua`) has one above the first too
  if not self.split and at.list.height >= 12 then
    at.list.row, at.list.height = at.list.row - 1, at.list.height + 1
  end
  return at
end

-- Draw the panel, or the field of the prompt.
function M:paint()
  if self.panel then
    local width, height = api.nvim_win_get_width(self.root.win), api.nvim_win_get_height(self.root.win)
    return self.root:paint(Win.panel(width, height))
  end
  self.root:paint(R.field(self.field.width), self.field.col)
end

-- The group behind a window.
function M:tone(win)
  return R.filled() and (self.panel or win == "input") and "WeldPanel" or "Normal"
end

function M:update()
  if self.closed then
    return
  end
  vim.o.lazyredraw = true
  local at = not self.split and self:measure()
  if at then
    self.root.opts = U.merge(self.root.opts, at.root)
  end
  if not self.root:valid() then
    self.root:show()
    self.screenpos = vim.fn.screenpos(self.root.win, 1, 1)
  end
  at = at or self:measure() -- of the split that is there now
  for name, win in pairs(self.wins) do
    win.enabled = at[name] ~= nil
    if win.enabled then
      win.opts = U.merge(vim.deepcopy(self.win_opts[name]), at[name], {
        relative = "win",
        win = self.root.win,
        resize = false,
        zindex = self.zindex + 1,
        w = { weld_picker_layout = true },
      })
    end
  end

  for _, win in ipairs(self:get_wins()) do
    if win:valid() then
      -- update windows with eventignore=all
      -- to fix issues with syntax being reset
      local ei = vim.o.eventignore
      vim.o.eventignore = "all"
      win:update()
      vim.o.eventignore = ei
    else
      win:show()
    end
  end
  self:paint()
  for w, win in pairs(self.wins) do
    if not self:is_enabled(w) and win:win_valid() then
      win:close()
    end
  end
  vim.o.lazyredraw = false
  if self.opts.on_update then
    self.opts.on_update(self)
  end
end

-- The root first, then the visible windows.
function M:get_wins()
  local ret = { self.root }
  for name, win in pairs(self.wins) do
    if self:is_enabled(name) then
      ret[#ret + 1] = win
    end
  end
  return ret
end

-- Toggle fullscreen
function M:maximize()
  self.opts.fullscreen = not self.opts.fullscreen
  self:update()
end

-- Close the layout
function M:close(opts)
  if self.closed then
    return
  end
  opts = opts or {}
  self.closed = true
  for w, win in pairs(self.wins) do
    if opts.wins == false then
      win.opts = self.win_opts[w]
    else
      win:destroy()
    end
  end
  self.root:destroy()
  vim.schedule(function()
    if self.opts.on_close then
      self.opts.on_close(self)
    end
    self.opts = nil
    self.root = nil
    self.wins = nil
    self.win_opts = nil
  end)
end

-- Check if the window has been used in the layout
function M:is_enabled(w)
  return not self:is_hidden(w) and (self.wins[w].enabled or self.wins[w].layout == false)
end

function M:hide()
  for _, win in ipairs(self:get_wins()) do
    if win:valid() then
      api.nvim_win_set_config(win.win, { hide = true })
    end
  end
end

function M:unhide()
  for _, win in ipairs(self:get_wins()) do
    if win:valid() then
      api.nvim_win_set_config(win.win, { hide = false })
    end
  end
end

return M
