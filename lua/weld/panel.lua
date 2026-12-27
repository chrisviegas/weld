-- Rounded panels: any window of a split painted as the tree is, and floats with a title.
local api, fn = vim.api, vim.fn
local round = require("weld.round")
local M = {}

local NS = api.nvim_create_namespace("weld_panel")
local GROUP = api.nvim_create_augroup("weld_panel", { clear = true })
local OPTIONS = {
  colorcolumn = "",
  cursorcolumn = false,
  cursorline = true, -- unseen: it makes Neovim draw the rows the cursor leaves and enters
  cursorlineopt = "line",
  fillchars = "eob: ,stl: ,stlnc: ,vert: ,horiz: ,horizup: ,horizdown: ,vertleft: ,vertright: ,verthoriz: ",
  foldcolumn = "0",
  list = false,
  number = false,
  relativenumber = false,
  signcolumn = "no",
  spell = false,
  statuscolumn = "%!v:lua.require'weld.panel'.column()",
  statusline = " ",
  winfixheight = true,
  winhighlight = "CursorLine:WeldPanelNone,WinBar:Normal,WinBarNC:Normal,StatusLine:Normal,StatusLineNC:Normal",
  wrap = false,
}

local function highlights()
  local tones = round.colors()
  local calm = round.mix(tones.panel, tones.text, 0.08)
  for name, spec in pairs({
    Fill = { bg = tones.panel },
    Pick = { bg = tones.pill, bold = true },
    Calm = { bg = calm }, -- the pill when another window has the focus
    CalmEdge = { fg = calm, bg = round.filled() and tones.panel or nil },
    Cursor = { blend = 100, nocombine = true },
    None = {},
    Name = { fg = tones.text, bold = true },
  }) do
    api.nvim_set_hl(0, "WeldPanel" .. name, spec)
  end
end
highlights()

-- Around a panel ----------------------------------------------------------------------------------

local shown_cursor ---@type string? 'guicursor' while a panel hides the cursor

--- The pill is the cursor of a panel.
function M.hide_cursor(hide)
  if hide and not shown_cursor then
    shown_cursor = vim.o.guicursor
    vim.o.guicursor = (shown_cursor ~= "" and shown_cursor .. "," or "") .. "n-v:WeldPanelCursor"
  elseif not hide and shown_cursor then
    vim.o.guicursor, shown_cursor = shown_cursor, nil
  end
end

local covers = {} ---@type table<integer, table<string, integer>> window of a panel -> its floats

--- The lines at the left of a panel and above it belong to other windows: they are covered, so those windows keep
--- their options. `sides` has the ones to cover, "left" and "above"; nothing takes the covers away.
function M.cover(win, sides)
  local floats = covers[win] or {}
  covers[win] = nil
  local row, col = 0, 0
  if sides and api.nvim_win_is_valid(win) then
    row, col = unpack(api.nvim_win_get_position(win))
    covers[win] = floats
  else
    sides = {}
  end
  for side, wanted in pairs({ left = sides.left and col > 0 or false, above = sides.above and row > 1 or false }) do
    local float = floats[side]
    float = float and api.nvim_win_is_valid(float) and float or nil
    if not wanted then
      floats[side] = nil
      if float then
        api.nvim_win_close(float, true)
      end
    else
      -- Row 0 is the one below the window bar.
      local top = vim.wo[win].winbar ~= "" and -1 or 0
      local height = api.nvim_win_get_height(win)
      local below = row + height + 1 < vim.o.lines - vim.o.cmdheight and 1 or 0 -- where the lines of a stack meet
      local config = { relative = "win", win = win, row = top, col = -1, width = 1, height = height + below }
      if side == "above" then
        config.row, config.col, config.width, config.height = top - 1, 0, api.nvim_win_get_width(win), 1
      end
      if float then
        api.nvim_win_set_config(float, config)
      else
        local buf = api.nvim_create_buf(false, true)
        vim.bo[buf].bufhidden = "wipe"
        floats[side] = api.nvim_open_win(buf, false, vim.tbl_extend("force", config, {
          style = "minimal",
          border = "none",
          focusable = false,
          noautocmd = true,
          zindex = 1,
        }))
        vim.wo[floats[side]].winhighlight = "NormalFloat:Normal"
      end
    end
  end
end

--- Keeps the last line off the end of the panel, and no free rows below it.
function M.settle(win)
  local count, height = api.nvim_buf_line_count(api.nvim_win_get_buf(win)), fn.winheight(win)
  api.nvim_win_call(win, function()
    local top, limit = fn.line("w0"), math.max(1, count + 2 - height)
    if top > limit or top == limit - 1 and fn.line(".") > count - math.max(vim.wo.scrolloff, 1) then
      fn.winrestview({ topline = limit })
    end
  end)
end

--- The tree of this tab, when it stands beside the code.
local function tree()
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if
      vim.bo[api.nvim_win_get_buf(win)].filetype == "weld_explorer"
      and api.nvim_win_get_config(win).relative == ""
      and vim.wo[win].winfixwidth
    then
      return win, api.nvim_win_get_position(win)[2]
    end
  end
end

--- A list at the bottom leaves the tree its height; one at the tree's side goes below it.
function M.arrange(win, position)
  local other, col = tree()
  if not other or api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage() then
    return
  end
  local side = col > 0 and "right" or "left"
  if position == "bottom" and api.nvim_win_get_width(win) == vim.o.columns then
    api.nvim_win_set_config(other, { win = -1, split = side, width = api.nvim_win_get_width(other) })
  elseif position == side and api.nvim_win_get_position(win)[2] ~= col then
    api.nvim_win_set_config(win, { win = other, split = "below", height = math.floor(api.nvim_win_get_height(other) / 2) })
  end
end

-- Panels in splits --------------------------------------------------------------------------------

local panels = {} ---@type table<integer, table>
local floats = {} ---@type table<integer, table>

local function markup(chunks)
  return table.concat(vim.tbl_map(function(chunk)
    return "%#" .. (chunk[2] or "Normal") .. "#" .. chunk[1]
  end, chunks))
end

--- Lays the panel out again: call it when the lines of its buffer changed.
function M.refresh(win)
  local P = panels[win]
  if not P then
    return
  elseif not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= P.buf then
    panels[win] = nil
    return M.cover(win)
  end
  local width, col = api.nvim_win_get_width(win), api.nvim_win_get_position(win)[2]
  local left, right = col == 0 and 1 or 0, col + width >= vim.o.columns and 1 or 0
  local inner = math.max(width - left - right, 8)
  local filled, frame = round.filled(), round.frame(inner)
  local tone = filled and "WeldPanelFill" or "Normal"
  local before, after = { (" "):rep(left) }, { (" "):rep(right) }
  local side = filled and { " ", tone } or frame.side

  local bar = markup(vim.list_extend({ before }, frame.top))
  if vim.wo[win].winbar ~= bar then
    vim.wo[win][0].winbar = bar
  end
  P.at = inner - 6 -- column of the text the right end starts in
  local function row(edge, fill)
    return {
      column = markup({ before, side, { edge and round.LEFT or " ", edge or tone }, { " ", fill } }),
      right = { { " ", fill }, { edge and round.RIGHT or " ", edge or tone }, side, after },
      fill = fill,
    }
  end
  P.plain = row(nil, tone)
  P.picked = row(filled and "WeldPillEdge" or "WeldPillEdgeLoose", "WeldPanelPick")
  P.calm = row("WeldPanelCalmEdge", "WeldPanelCalm")
  if filled then
    local bottom = frame.bottom
    P.rim = {
      column = markup({ before, bottom[1], bottom[2], { " ", tone } }),
      right = { { (" "):rep(inner - 5), tone }, bottom[4], bottom[5], after },
    }
  else
    P.rim = {
      column = markup({ before, { "╰──", "WeldOutline" } }),
      right = { { ("─"):rep(inner - 4) .. "╯", "WeldOutline" }, after },
    }
  end
  api.nvim_buf_set_extmark(P.buf, NS, api.nvim_buf_line_count(P.buf) - 1, 0, {
    id = 1,
    virt_lines = { vim.list_extend({ before }, frame.bottom) },
    virt_lines_leftcol = true,
  })
  M.cover(win, { left = true, above = true })
  M.settle(win)
  api.nvim__redraw({ win = win, valid = false })
end

--- Runs for every row of a panel on screen.
function M.column()
  local P = panels[vim.g.statusline_winid]
  if not P or not P.plain then
    return ""
  end
  return (P.rows[vim.v.lnum - 1] or vim.v.lnum - 1 >= P.first and vim.v.lnum - 1 <= P.last and P.pill or P.plain).column
end

-- Painted at redraw time and only on visible rows, under whatever colors the text has.
api.nvim_set_decoration_provider(NS, {
  on_win = function(_, win, buf, top)
    local P = panels[win]
    if not P or P.buf ~= buf or not P.plain then
      return false
    end
    local cursor, height = api.nvim_win_get_cursor(win)[1] - 1, fn.winheight(win)
    local focus = api.nvim_get_current_win()
    P.pill = (focus == win or api.nvim_win_get_config(focus).relative ~= "") and P.picked or P.calm
    P.first, P.last = cursor, cursor
    if focus == win and api.nvim_get_mode().mode:find("^[vV\22]") then
      local other = fn.line("v") - 1
      P.first, P.last = math.min(cursor, other), math.max(cursor, other)
    end
    local last = top + height - 1
    P.rows = {}
    if height > 2 and last < api.nvim_buf_line_count(buf) and last ~= cursor then
      P.rows[last] = P.rim
    end
    return true
  end,
  on_line = function(_, win, buf, line)
    local P = panels[win]
    local row = P.rows[line] or line >= P.first and line <= P.last and P.pill or P.plain
    if row.fill then
      api.nvim_buf_set_extmark(buf, NS, line, 0, {
        end_row = line + 1,
        end_col = 0,
        hl_group = row.fill,
        hl_eol = true,
        ephemeral = true,
        strict = false,
        priority = 1,
      })
    end
    api.nvim_buf_set_extmark(buf, NS, line, 0, {
      virt_text = row.right,
      virt_text_win_col = row == P.rim and 0 or P.at,
      ephemeral = true,
      priority = 5000,
    })
  end,
})

--- Makes the split `win` a panel for as long as it shows its buffer. `position`: "bottom", "right" or "left".
function M.attach(win, position)
  local buf = api.nvim_win_get_buf(win)
  panels[win] = { buf = buf, position = position }
  for name, value in pairs(OPTIONS) do
    vim.wo[win][0][name] = value
  end
  vim.wo[win][0].scrolloff = math.max(vim.o.scrolloff, 1) -- the last row is the end of the panel
  vim.wo[win][0].winfixwidth = position ~= "bottom"
  M.arrange(win, position)
  M.refresh(win)
  if panels[api.nvim_get_current_win()] then -- otherwise that window decides: the tree has none either
    M.hide_cursor(true)
  end
end

local function each(callback)
  for win in pairs(panels) do
    callback(win)
  end
end

local function on(events, callback, pattern)
  api.nvim_create_autocmd(events, { group = GROUP, pattern = pattern, callback = callback })
end
on("User", function()
  highlights()
  each(M.refresh)
end, "WeldRound")
on("WinResized", function()
  each(M.refresh)
end)
on("WinScrolled", function()
  each(function(win)
    if vim.v.event[tostring(win)] and api.nvim_win_is_valid(win) then
      M.settle(win)
      api.nvim__redraw({ win = win, valid = false })
    end
  end)
end)
on("CursorMoved", function()
  local win = api.nvim_get_current_win()
  if panels[win] then
    M.settle(win)
  end
end)
on("BufWinEnter", function()
  local win = api.nvim_get_current_win()
  if panels[win] then
    M.refresh(win)
  end
end)
local function still(win)
  return panels[win] ~= nil or floats[win] ~= nil and floats[win].still
end
on("WinLeave", function()
  if still(api.nvim_get_current_win()) then
    M.hide_cursor(false)
  end
end)
on("WinEnter", function()
  if still(api.nvim_get_current_win()) then
    M.hide_cursor(true)
  end
end)
-- The pill gets calmer or comes back.
on({ "WinEnter", "WinLeave" }, vim.schedule_wrap(function()
  each(function(win)
    if api.nvim_win_is_valid(win) then
      api.nvim__redraw({ win = win, valid = false })
    end
  end)
end))
on("WinNew", vim.schedule_wrap(function()
  each(function(win)
    if api.nvim_win_is_valid(win) then
      M.arrange(win, panels[win].position)
    end
  end)
end))
on("WinClosed", vim.schedule_wrap(function()
  each(M.refresh)
end))

-- Floats ------------------------------------------------------------------------------------------

local function float_config(opts)
  local columns, lines = round.right(), vim.o.lines - vim.o.cmdheight
  columns = columns < 50 and vim.o.columns or columns
  local width, height = opts.size(columns - 4, lines - 4) -- the island, the rims and one free row stay out of it
  width, height = math.max(math.min(width, columns - 4), 10), math.max(math.min(height, lines - 4), 2)
  local border, tone = round.border(width)
  return vim.tbl_extend("force", {
    relative = "editor",
    width = width,
    height = height,
    row = 1 + math.floor((lines - height - 3) / 2),
    col = math.floor((columns - width - 2) / 2),
    zindex = opts.zindex,
  }, border), tone
end

local function show_float(win)
  local opts = floats[win]
  if not api.nvim_win_is_valid(win) then
    floats[win] = nil
    return
  end
  local config, tone = float_config(opts)
  api.nvim_win_set_config(win, config)
  local wo = vim.wo[win]
  wo.winhighlight = ("Normal:%s,NormalFloat:%s,FloatBorder:WeldOutline,WinBar:%s,WinBarNC:%s,FoldColumn:%s,SignColumn:%s,EndOfBuffer:%s")
    :gsub("%%s", tone)
  wo.foldcolumn = tostring(opts.air or 2)
  wo.winbar = opts.title and M.title(opts.title, opts.hints) or ""
end

--- The first row of a panel: dot, name, and keys as { key, what it does } at the right.
function M.title(text, hints)
  local bar = {}
  for i, hint in ipairs(hints or {}) do
    bar[i] = ("%%#WeldMuted#%s %%#WeldFaint#%s"):format(hint[1]:gsub("%%", "%%%%"), hint[2])
  end
  return ("  %%#WeldAccent#\u{25cf}%%* %%#WeldPanelName#%%<%s%%*%%=%s  "):format(text:gsub("%%", "%%%%"), table.concat(bar, "   "))
end

--- Opens `buf` in a rounded panel, centred in the columns the tree leaves free and below the island.
--- opts: title, hints, size (function: free columns and rows -> width and height), air (cells at the left), zindex,
--- minimal (no numbers and signs), still (a text to read: no cursor), gap (a free row below the title).
function M.float(buf, opts)
  local config = float_config(opts)
  local win = api.nvim_open_win(buf, true, vim.tbl_extend("force", config, { style = opts.minimal and "minimal" or nil }))
  floats[win] = opts
  if opts.minimal then
    vim.wo[win][0].foldenable = false -- its marks would show in the air at the left
  end
  show_float(win)
  if opts.gap then
    api.nvim_buf_clear_namespace(buf, NS, 0, -1)
    api.nvim_buf_set_extmark(buf, NS, 0, 0, { virt_lines = { { { "" } } }, virt_lines_above = true, right_gravity = false })
    fn.winrestview({ topline = 1, topfill = 1 })
  end
  if opts.still then
    M.hide_cursor(true)
  end
  return win
end

on("User", function()
  for win in pairs(floats) do
    show_float(win)
  end
end, "WeldRound")
on("VimResized", function()
  for win in pairs(floats) do
    show_float(win)
  end
end)

return M
