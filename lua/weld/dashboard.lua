-- Derived from snacks.nvim's dashboard (Apache-2.0, folke), with LazyVim's items.
local panel = require("weld.panel")
local round = require("weld.round")
local M = {}

local api = vim.api
local NS = api.nvim_create_namespace("weld_dashboard")
local PILL = api.nvim_create_namespace("weld_dashboard_pill")
local WIDTH = 36

local function pick(source, opts)
  return function()
    require("weld.picker")[source](opts and opts())
  end
end

local ITEMS = {
  { key = "f", desc = "Find File", action = pick("files") },
  {
    key = "n",
    desc = "New File",
    action = function()
      vim.cmd("ene | startinsert")
    end,
  },
  { key = "p", desc = "Projects", action = pick("projects") },
  { key = "g", desc = "Find Text", action = pick("grep") },
  { key = "r", desc = "Recent Files", action = pick("recent") },
  {
    key = "c",
    desc = "Config",
    action = pick("files", function()
      return { cwd = vim.fn.stdpath("config") }
    end),
  },
  {
    key = "s",
    desc = "Restore Session",
    action = function()
      require("weld.sessions").load()
    end,
  },
  {
    key = "q",
    desc = "Quit",
    action = function()
      vim.cmd("qa")
    end,
  },
}

local startup_ms = 0

local function size(win)
  return { api.nvim_win_get_width(win), api.nvim_win_get_height(win) + (vim.o.laststatus > 0 and 1 or 0) }
end

-- Each row is a list of { text, highlight } chunks, at most WIDTH columns wide. `gap`: free rows between the actions.
local function rows(gap)
  local ret = { { { "  ", nil }, { "\u{25cf} ", "WeldAccent" }, { "weld", "WeldPanelName" } }, {} }
  for i, item in ipairs(ITEMS) do
    if gap and i > 1 then
      ret[#ret + 1] = {}
    end
    ret[#ret + 1] = {
      { "  " },
      { item.key, "WeldAccent" },
      { "   " .. item.desc .. (" "):rep(WIDTH - 6 - #item.desc) },
      item = item,
    }
  end
  ret[#ret + 1] = {}
  ret[#ret + 1] = { { ("  %.0f ms"):format(startup_ms), "WeldFaint" } }
  if gap then
    table.insert(ret, 2, {})
    table.insert(ret, #ret, {})
  end
  return ret
end

--- Draws the dashboard and returns the cursor position of every item, in order.
local function render(buf, win)
  local dims = size(win)
  local content = rows(dims[2] > 2 * #ITEMS + 8)
  local indent = (" "):rep(math.max(math.floor((dims[1] - WIDTH) / 2), 0))
  local top = math.max(math.floor((dims[2] - #content) / 2), 0)
  local lines, marks, stops = {}, {}, {}
  for _ = 1, top do
    lines[#lines + 1] = ""
  end
  for _, row in ipairs(content) do
    local line = #row > 0 and indent or ""
    if row.item then
      stops[#stops + 1] = { #lines + 1, #line, action = row.item.action }
    end
    for _, chunk in ipairs(row) do
      if chunk[2] then
        marks[#marks + 1] = { #lines, #line, { end_col = #line + #chunk[1], hl_group = chunk[2] } }
      end
      line = line .. chunk[1]
    end
    lines[#lines + 1] = line
  end

  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, NS, unpack(mark))
  end
  return stops
end

--- Fills `buf` with the dashboard and shows it in `win`; `on_close` runs when the buffer goes away.
local function attach(buf, win, on_close)
  local group = api.nvim_create_augroup("weld_dashboard_buf", { clear = true })
  local eventignore = vim.o.eventignore
  vim.o.eventignore = "all"
  api.nvim_win_set_buf(win, buf)
  vim.o.eventignore = eventignore
  for name, value in pairs({
    colorcolumn = "",
    cursorcolumn = false,
    cursorline = false,
    foldmethod = "manual",
    list = false,
    number = false,
    relativenumber = false,
    sidescrolloff = 0,
    signcolumn = "no",
    spell = false,
    statuscolumn = "",
    winbar = "",
    wrap = false,
  }) do
    api.nvim_set_option_value(name, value, { scope = "local", win = win })
  end
  for name, value in pairs({
    bufhidden = "wipe",
    buftype = "nofile",
    buflisted = false,
    swapfile = false,
    undofile = false,
    filetype = "weld_dashboard",
  }) do
    vim.bo[buf][name] = value
  end

  local stops, dims, last

  -- The cursor only ever rests on an item: the next one in the direction of travel.
  local function snap()
    local lnum = api.nvim_win_get_cursor(win)[1]
    local target
    for _, stop in ipairs(stops) do
      if target and lnum < last[1] and stop[1] > lnum then
        break
      end
      target = stop
      if lnum >= last[1] and stop[1] >= lnum then
        break
      end
    end
    last = target
    api.nvim_win_set_cursor(win, { last[1], last[2] })
    local function pill(id, col, opts)
      opts.id = id
      api.nvim_buf_set_extmark(buf, PILL, last[1] - 1, last[2] + col, opts)
    end
    -- With a blank row on each side the pill takes half of them.
    local around = api.nvim_buf_get_lines(buf, last[1] - 2, last[1] + 1, false)
    local tall = around[1] == "" and around[3] == "" and round.tall(WIDTH, "WeldPanelPick")
    local left = tall and tall.left or { round.LEFT, "WeldPillEdgeLoose" }
    local right = tall and tall.right or { round.RIGHT, "WeldPillEdgeLoose" }
    pill(1, 0, { virt_text = { left }, virt_text_pos = "overlay" })
    pill(2, 1, { end_col = last[2] + WIDTH - 1, hl_group = "WeldPanelPick", priority = 1 })
    pill(3, WIDTH - 1, { virt_text = { right }, virt_text_pos = "overlay" })
    for id, half in pairs({ [4] = { -2, "top" }, [5] = { 0, "bottom" } }) do
      api.nvim_buf_del_extmark(buf, PILL, id)
      if tall then
        local opts = { id = id, virt_text = tall[half[2]], virt_text_win_col = last[2] }
        api.nvim_buf_set_extmark(buf, PILL, last[1] + half[1], 0, opts)
      end
    end
  end

  local function update()
    dims, stops = size(win), render(buf, win)
    last = { 1, 0 }
    snap()
  end
  update()

  api.nvim_create_autocmd("CursorMoved", {
    group = group,
    buffer = buf,
    callback = function()
      if api.nvim_get_current_win() == win then
        snap()
      end
    end,
  })
  -- other tones, or the terminal is known by now
  api.nvim_create_autocmd("User", {
    group = group,
    pattern = "WeldRound",
    callback = function()
      if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
        snap()
      end
    end,
  })
  panel.hide_cursor(true)
  api.nvim_create_autocmd({ "BufEnter", "WinEnter", "BufLeave", "WinLeave" }, {
    group = group,
    buffer = buf,
    callback = function(ev)
      panel.hide_cursor(ev.event:find("Enter") ~= nil)
    end,
  })
  api.nvim_create_autocmd({ "WinResized", "VimResized", "WinEnter" }, {
    group = group,
    callback = function()
      if not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= buf then
        win = vim.fn.bufwinid(buf)
      end
      if win ~= -1 and not vim.deep_equal(dims, size(win)) then
        update()
      end
    end,
  })
  api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
    group = group,
    buffer = buf,
    callback = function()
      api.nvim_del_augroup_by_id(group)
      panel.hide_cursor(false)
      if on_close then
        on_close()
      end
    end,
  })

  local map_opts = { buffer = buf, nowait = true, desc = "Dashboard action" }
  for _, item in ipairs(ITEMS) do
    vim.keymap.set("n", item.key, item.action, map_opts)
  end
  vim.keymap.set("n", "<cr>", function()
    last.action()
  end, map_opts)
  return group
end

--- Opens the dashboard in the current window.
function M.open()
  if vim.bo.filetype ~= "weld_dashboard" then
    attach(api.nvim_create_buf(false, true), api.nvim_get_current_win())
  end
  return api.nvim_get_current_buf()
end

--- Whether Neovim was started with nothing to show: no arguments, no piped input, an untouched first buffer.
local function should_open()
  local wins = vim.tbl_filter(function(win)
    return api.nvim_win_get_config(win).relative == ""
  end, api.nvim_list_wins())
  local ui = api.nvim_list_uis()[1]
  return ui
    and not (ui.stdout_tty and not ui.stdin_tty)
    and vim.fn.argc(-1) == 0
    and #wins == 1
    and api.nvim_win_get_buf(wins[1]) == 1
    and api.nvim_buf_get_name(1) == ""
    and not vim.bo[1].modified
    and api.nvim_buf_line_count(1) == 1
    and api.nvim_buf_get_lines(1, 0, 1, false)[1] == ""
end

function M.setup()
  local group = api.nvim_create_augroup("WeldDashboard", { clear = true })
  api.nvim_create_autocmd("UIEnter", {
    group = group,
    once = true,
    nested = true,
    callback = function()
      startup_ms = os.clock() * 1000
      if not should_open() then
        return
      end
      -- Full screen while the dashboard is up, back to normal as soon as another window or buffer is used.
      local saved = { showtabline = vim.o.showtabline, laststatus = vim.o.laststatus }
      vim.o.showtabline, vim.o.laststatus = 0, 0
      local restore = vim.schedule_wrap(function()
        local view = vim.fn.winsaveview()
        for name, value in pairs(saved) do
          if vim.o[name] == 0 then
            vim.o[name] = value
          end
        end
        saved = {}
        vim.fn.winrestview(view)
      end)
      local win = api.nvim_get_current_win()
      api.nvim_create_autocmd("WinEnter", {
        group = attach(1, win, restore),
        callback = function()
          local cur = api.nvim_get_current_win()
          if cur ~= win and api.nvim_win_get_config(cur).relative == "" then
            restore()
          end
        end,
      })
    end,
  })
  api.nvim_create_user_command("WeldDashboard", M.open, { desc = "Open the start screen" })
end

return M
