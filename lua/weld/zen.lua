-- Zen and zoom modes. Derived from snacks.nvim zen (Apache-2.0, Folke Lemaitre).
local M = {}
local api = vim.api
local round = require("weld.round")

local current ---@type {win:integer, close:fun()}?

function M.is_open()
  return current ~= nil and api.nvim_win_is_valid(current.win)
end

function M.close()
  if current then
    current.close()
  end
end

local function main_area(zoom)
  local tabline = zoom
    and (vim.o.showtabline == 2 or (vim.o.showtabline == 1 and #api.nvim_list_tabpages() > 1))
  local statusline = zoom and vim.o.laststatus == 3
  local row = tabline and 1 or 0
  return row, vim.o.lines - row - vim.o.cmdheight - (statusline and 1 or 0)
end

local function overlay(config, winhighlight)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local win = api.nvim_open_win(buf, false, vim.tbl_extend("force", {
    relative = "editor",
    style = "minimal",
    border = "none",
    focusable = false,
    noautocmd = true,
  }, config))
  vim.wo[win].winhighlight = winhighlight
  return win, buf
end

local function open(zoom)
  if M.is_open() then
    return M.close()
  end
  local parent = api.nvim_get_current_win()
  local parent_zindex = api.nvim_win_get_config(parent).zindex
  local zindex = parent_zindex and parent_zindex + 1 or 40
  local view = vim.fn.winsaveview()
  local overlays = {}

  local function layout()
    local row, height = main_area(zoom)
    local width = zoom and vim.o.columns or math.min(120, vim.o.columns)
    return {
      relative = "editor",
      border = "none",
      row = row,
      col = math.floor((vim.o.columns - width) / 2),
      width = width,
      height = height,
      zindex = zindex,
    }
  end

  local cfg = layout()
  if not zoom then
    overlays.backdrop = overlay(
      { row = 0, col = 0, width = vim.o.columns, height = cfg.height, zindex = zindex - 1 },
      "NormalFloat:Normal"
    )
  end
  local win = api.nvim_open_win(api.nvim_get_current_buf(), true, cfg)
  vim.wo[win].winhighlight = "NormalFloat:Normal"
  if zoom or vim.bo.buftype == "terminal" then
    vim.fn.winrestview(view)
  else
    vim.cmd("norm! zz")
  end

  if zoom then
    local text = round.LEFT .. " zoom " .. round.RIGHT
    local indicator, buf = overlay(
      { row = 0, col = vim.o.columns - 9, width = api.nvim_strwidth(text), height = 1, zindex = zindex + 1 },
      "NormalFloat:Normal"
    )
    api.nvim_buf_set_lines(buf, 0, -1, false, { text })
    local function paint(from, to, group)
      api.nvim_buf_set_extmark(buf, api.nvim_create_namespace("weld_zoom"), 0, from, { end_col = to, hl_group = group })
    end
    paint(0, #text, "WeldPanelEdge")
    paint(#round.LEFT, #text - #round.RIGHT, "WeldPanel")
    overlays.indicator = indicator
  end

  local group = api.nvim_create_augroup("weld_zen", { clear = true })
  local restore = {}
  local closed = false
  local function close()
    if closed then
      return
    end
    closed = true
    current = nil
    api.nvim_del_augroup_by_id(group)
    for _, o in pairs(overlays) do
      pcall(api.nvim_win_close, o, true)
    end
    pcall(api.nvim_win_close, win, true)
    for _, fn in ipairs(restore) do
      fn()
    end
  end
  current = { win = win, close = close }

  if not zoom then
    local toggles = require("weld.toggles").toggles
    for id, state in pairs({ dim = true, git_signs = false }) do
      local previous = toggles[id].get()
      toggles[id].set(state)
      restore[#restore + 1] = function()
        toggles[id].set(previous)
      end
    end
  end

  local function on(event, callback, opts)
    api.nvim_create_autocmd(event, vim.tbl_extend("force", { group = group, callback = callback }, opts or {}))
  end
  on("CursorMoved", function()
    if api.nvim_get_current_win() == win and api.nvim_win_is_valid(parent) then
      pcall(api.nvim_win_set_cursor, parent, api.nvim_win_get_cursor(win))
    end
  end)
  on("BufWinEnter", function()
    if api.nvim_get_current_win() == win and api.nvim_win_is_valid(parent) then
      api.nvim_win_set_buf(parent, api.nvim_win_get_buf(win))
    end
  end)
  on("WinClosed", vim.schedule_wrap(close), { pattern = tostring(win) })
  on("WinEnter", function()
    local w = api.nvim_get_current_win()
    if w ~= win and api.nvim_win_get_config(w).relative == "" then
      vim.schedule(close)
    end
  end)
  on("VimResized", function()
    local new = layout()
    api.nvim_win_set_config(win, new)
    if overlays.backdrop then
      api.nvim_win_set_config(overlays.backdrop, { width = vim.o.columns, height = new.height })
    end
    if overlays.indicator then
      api.nvim_win_set_config(overlays.indicator, { relative = "editor", row = 0, col = vim.o.columns - 9 })
    end
  end)
end

function M.zen()
  open(false)
end

function M.zoom()
  open(true)
end

return M
