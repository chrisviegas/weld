-- Derived from snacks.nvim's dashboard (Apache-2.0, folke), with LazyVim's items.
local M = {}

local api = vim.api
local NS = api.nvim_create_namespace("weld_dashboard")
local WIDTH = 60

local LOGO = {
  "██╗      █████╗ ███████╗██╗   ██╗██╗   ██╗██╗███╗   ███╗          Z",
  "██║     ██╔══██╗╚══███╔╝╚██╗ ██╔╝██║   ██║██║████╗ ████║      Z",
  "██║     ███████║  ███╔╝  ╚████╔╝ ██║   ██║██║██╔████╔██║   z",
  "██║     ██╔══██║ ███╔╝    ╚██╔╝  ╚██╗ ██╔╝██║██║╚██╔╝██║ z",
  "███████╗██║  ██║███████╗   ██║    ╚████╔╝ ██║██║ ╚═╝ ██║",
  "╚══════╝╚═╝  ╚═╝╚══════╝   ╚═╝     ╚═══╝  ╚═╝╚═╝     ╚═╝",
}
local LOGO_INDENT = 2 -- of its first column from that of the items

local function pick(source, opts)
  return function()
    require("weld.picker")[source](opts and opts())
  end
end

local ITEMS = {
  { icon = "", key = "f", desc = "Find File", action = pick("files") },
  {
    icon = "",
    key = "n",
    desc = "New File",
    action = function()
      vim.cmd("ene | startinsert")
    end,
  },
  { icon = "", key = "p", desc = "Projects", action = pick("projects") },
  { icon = "", key = "g", desc = "Find Text", action = pick("grep") },
  { icon = "", key = "r", desc = "Recent Files", action = pick("recent") },
  {
    icon = "",
    key = "c",
    desc = "Config",
    action = pick("files", function()
      return { cwd = vim.fn.stdpath("config") }
    end),
  },
  {
    icon = "",
    key = "s",
    desc = "Restore Session",
    action = function()
      require("weld.sessions").load()
    end,
  },
  {
    icon = "",
    key = "q",
    desc = "Quit",
    action = function()
      vim.cmd("qa")
    end,
  },
}

local startup_ms = 0

local function size(win)
  return { api.nvim_win_get_width(win), api.nvim_win_get_height(win) + (vim.o.laststatus >= 2 and 1 or 0) }
end

-- Each row is a list of { text, highlight } chunks, WIDTH columns wide.
local function rows()
  local ret = {}
  local function centered(chunks)
    local len = 0
    for _, chunk in ipairs(chunks) do
      len = len + api.nvim_strwidth(chunk[1])
    end
    table.insert(chunks, 1, { (" "):rep(math.floor((WIDTH - len) / 2)) })
    ret[#ret + 1] = chunks
  end
  for _, line in ipairs(LOGO) do
    ret[#ret + 1] = { { (" "):rep(LOGO_INDENT) }, { line, "SnacksDashboardHeader" } }
  end
  vim.list_extend(ret, { {}, {}, {} })
  for _, item in ipairs(ITEMS) do
    ret[#ret + 1] = {
      { item.icon .. "  ", "SnacksDashboardIcon" },
      { item.desc .. (" "):rep(WIDTH - 5 - #item.desc), "SnacksDashboardDesc" },
      { " " .. item.key, "SnacksDashboardKey" },
      item = item,
    }
    ret[#ret + 1] = {}
  end
  centered({
    { "⚡ Neovim loaded ", "SnacksDashboardFooter" },
    { "1", "SnacksDashboardSpecial" },
    { " plugin in ", "SnacksDashboardFooter" },
    { math.floor(startup_ms * 100 + 0.5) / 100 .. "ms", "SnacksDashboardSpecial" },
  })
  return ret
end

--- Draws the dashboard and returns the cursor position of every item, in order.
local function render(buf, win)
  local content, dims = rows(), size(win)
  local indent = (" "):rep(math.floor((dims[1] - WIDTH) / 2))
  local top = math.max(math.floor((dims[2] - #content) / 2), 0)
  local lines, marks, stops = {}, {}, {}
  for _ = 1, top do
    lines[#lines + 1] = ""
  end
  for _, row in ipairs(content) do
    local line = #row > 0 and indent or ""
    if row.item then
      stops[#stops + 1] = { #lines + 1, #line + #row[1][1], action = row.item.action }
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
  require("weld.hl").set("SnacksDashboard", {
    Desc = "Special",
    Footer = "Title",
    Header = "Title",
    Icon = "Special",
    Key = "Number",
    Normal = "Normal",
    Special = "Special",
  })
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
    winhighlight = "Normal:SnacksDashboardNormal,NormalFloat:SnacksDashboardNormal",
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
