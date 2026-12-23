-- What the git views share of the look: rounded floats, the panel of files (as the tree of the explorer), and tones.
local M = {}

local api, fn = vim.api, vim.fn
local round = require("weld.round")

local ns = api.nvim_create_namespace("weld_git_look")
local group = api.nvim_create_augroup("weld_git_look", {})
local PAD = 3 -- cells between a side of a panel and its text: the edge, the end of the pill, one of air
M.WIDTH = 40 -- of a panel of files

M.OPEN, M.CLOSED = "\u{e5fe}", "\u{e5ff}" -- folders

-- Tones ------------------------------------------------------------------------------------------

-- As in the explorer: only the first foreground found is taken.
local COLORS = {
  Added = { "NeoTreeGitAdded", "GitSignsAdd", "Added" },
  Deleted = { "NeoTreeGitDeleted", "GitSignsDelete", "Removed" },
  Modified = { "NeoTreeGitModified", "GitSignsChange", "Changed" },
  Renamed = { "NeoTreeGitRenamed", "NeoTreeGitModified", "GitSignsChange", "Changed" },
  Untracked = { "NeoTreeGitUntracked", "NeoTreeGitAdded", "GitSignsAdd", "Added" },
  Conflict = { "NeoTreeGitConflict", "DiagnosticError" },
}
local STATUS = { A = "Added", N = "Added", ["?"] = "Untracked", D = "Deleted", R = "Renamed", U = "Conflict", B = "Conflict", X = "Conflict" }

--- The group for a git status letter.
function M.status(letter)
  return "WeldGit" .. (STATUS[letter] or "Modified")
end

local function highlights()
  local tones = round.colors()
  local calm = round.mix(tones.panel, tones.text, 0.08)
  local function set(name, spec)
    api.nvim_set_hl(0, "WeldGit" .. name, spec)
  end
  for name, groups in pairs(COLORS) do
    local color
    for _, group in ipairs(groups) do
      color = color or api.nvim_get_hl(0, { name = group, link = false }).fg
    end
    set(name, { fg = color or tones.text })
  end
  set("Pill", { bg = tones.pill, bold = true })
  set("Calm", { bg = calm })
  set("CalmEdge", { fg = calm, bg = round.filled() and tones.panel or nil })
  set("Row", { bg = tones.panel }) -- the row under the cursor on a page
  set("Title", { fg = tones.text, bold = true })
  set("Open", { fg = tones.accent, bold = true })
  set("Cursor", { blend = 100, nocombine = true })
  -- tints behind the lines of a diff, not blocks
  for name, from in pairs({ DiffAdd = "WeldGitAdded", DiffDelete = "WeldGitDeleted" }) do
    set(name, { bg = round.mix(tones.bg, api.nvim_get_hl(0, { name = from }).fg, 0.16) })
  end
  set("None", {})
end

-- Text -------------------------------------------------------------------------------------------

local function width_of(text)
  return text:find("[\128-\255]") and api.nvim_strwidth(text) or #text
end
M.width_of = width_of

--- `text` in at most `width` cells; `tail` keeps its end instead of its start.
function M.fit(text, width, tail)
  if width_of(text) <= width then
    return text
  elseif width < 1 then
    return ""
  end
  local length = fn.strchars(text)
  local count, cut = math.min(length, width) + 1, nil
  repeat
    count = count - 1
    cut = tail and fn.strcharpart(text, length - count) or fn.strcharpart(text, 0, count)
  until width_of(cut) < width
  return tail and "…" .. cut or cut .. "…"
end

local function total(segs)
  local width = 0
  for _, seg in ipairs(segs) do
    width = width + width_of(seg[1])
  end
  return width
end

--- Segments of a row in exactly `room` cells: what it has at the left, air, and `row.right`. The segments with `cut`
--- ("head" or "tail": the end that may go) give way, the last one first. Also returns where the first one of them starts
--- and ends, in bytes.
function M.layout(row, room)
  local right = row.right or {}
  local space = total(right)
  if space > 0 and space > room - 8 then
    right, space = {}, 0
  end
  local gap = space > 0 and 2 or 0
  local free = room - space - gap
  local over = total(row) - free
  local short = {}
  for i = #row, 1, -1 do
    local seg = row[i]
    if seg.cut and over > 0 then
      local width = width_of(seg[1])
      short[i] = M.fit(seg[1], math.max(width - over, 6), seg.cut == "head")
      over = over - width + width_of(short[i])
    end
  end
  local out, col, from, to = {}, 0, nil, nil
  for i, seg in ipairs(row) do
    local text = M.fit(short[i] or seg[1], free)
    free = free - width_of(text)
    if seg.cut and not from then
      from, to = col, col + #text
    end
    out[#out + 1] = { text, seg[2] }
    col = col + #text
  end
  out[#out + 1] = { (" "):rep(free + gap) }
  return vim.list_extend(out, right), from, to
end

-- Floats -----------------------------------------------------------------------------------------

--- The free columns: not over the tree at the right nor a panel of files at the left.
local function columns()
  local left, right = 0, round.right()
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local sheet = M.sheets[api.nvim_win_get_buf(win)]
    if sheet and sheet.side == "left" then
      left = api.nvim_win_get_width(win)
    end
  end
  if right - left < 60 then
    return 0, vim.o.columns
  end
  return left, right
end

local floats = {} ---@type table<integer, table> window -> what it was opened with

local function winbar(o, width, height)
  local hints, plain = "", 0
  local shown = vim.list_extend(o.height >= height and { { "^d ^u", "scroll" } } or {}, o.hints or {})
  for i, hint in ipairs(shown) do
    hints = hints .. ("%s%%#WeldMuted#%s %%#WeldFaint#%s"):format(i > 1 and "   " or "", hint[1], hint[2])
    plain = plain + width_of(hint[1] .. hint[2]) + (i > 1 and 4 or 1)
  end
  local title = o.title or ""
  if width_of(title) + plain + 8 > width then
    hints = ""
    title = M.fit(title, width - 6)
  end
  return ("  %%#WeldAccent#●%%* %%#WeldGitTitle#%s%%*%%=%s  "):format(title:gsub("%%", "%%%%"), hints)
end

--- Config and tone for `o`. `o.width` and `o.height` are those of the text; the air at the sides and the title are added.
local function config(o)
  local left, right = columns()
  local screen = vim.o.lines - vim.o.cmdheight
  local hints = 0
  for _, hint in ipairs(o.hints or {}) do
    hints = hints + width_of(hint[1] .. hint[2]) + 4
  end
  local width = math.min(math.max(o.width, width_of(o.title or "") + hints + 4, 26) + 4, right - left - 2)
  local height = math.max(1, math.min(o.height + 1, screen - 2))
  local border, tone = round.border(width)
  local ret = vim.tbl_extend("error", border, {
    relative = "editor", style = "minimal", width = width, height = height, zindex = o.zindex or 50, row = 0,
    col = math.max(left, math.min(math.floor((vim.o.columns - width - 2) / 2), right - width - 2)),
  })
  local row, col = unpack(o.cursor)
  if o.at == "cursor" then -- below the cursor, or above it when there is more room
    local below = screen - row - 1
    ret.relative, ret.row = "cursor", 1
    if height + 2 > below and row > below then
      ret.anchor, ret.row = "SW", 0
      ret.height = math.max(1, math.min(height, row - 3))
    else
      ret.height = math.max(1, math.min(height, below - 2))
    end
    ret.col = math.min(0, right - col - width - 2)
  elseif row < height + 2 and col >= ret.col and col < ret.col + width + 2 then
    ret.row = math.max(0, screen - height - 2) -- the cursor stays in sight
  end
  return ret, tone
end

--- Give an open float another size.
function M.resize(win, size)
  local o = vim.tbl_extend("force", floats[win], size or {})
  floats[win] = o
  local c, tone = config(o)
  if o.at == "cursor" then -- it stays where it is
    c.relative, c.row, c.col, c.anchor = nil, nil, nil, nil
  end
  api.nvim_win_set_config(win, c)
  round.behind(win)
  local groups = {}
  for _, name in ipairs({
    "Normal", "NormalFloat", "LineNr", "CursorLineNr", "SignColumn", "FoldColumn", "Folded", "EndOfBuffer", "WinBar", "WinBarNC",
  }) do
    groups[#groups + 1] = name .. ":" .. tone
  end
  local wo = vim.wo[win][0]
  wo.winhighlight = table.concat(groups, ",") .. ",FloatBorder:WeldOutline,CursorLine:WeldGitNone"
  wo.winbar = winbar(o, c.width, c.height)
  wo.statuscolumn = "%{%v:lua.require'weld.git.look'.air()%}"
  if o.pill then
    M.move(win)
  end
end

--- The two cells of air at the left, which stay when the text scrolls, and the start of the pill.
function M.air()
  local o = floats[api.nvim_get_current_win()]
  if o and o.chosen and vim.v.virtnum == 0 and vim.v.lnum == o.chosen then
    return ("%%#%s#%s%%#WeldGitPill# "):format(round.filled() and "WeldPillEdge" or "WeldPillEdgeLoose", round.LEFT)
  end
  return "%#" .. (round.filled() and "WeldPanel" or "Normal") .. "#  "
end

--- Put the pill of a float on the cursor's row, when that is one to choose.
function M.move(win)
  local o, row = floats[win], api.nvim_win_get_cursor(win)[1]
  o.chosen = o.pill(row) and row or nil
  M.pill(api.nvim_win_get_buf(win), o.chosen and row - 1, api.nvim_win_get_width(win) - 2, true)
end

--- Hide the cursor while a buffer is the current one: its pill says where it is.
function M.hide_cursor(buf, group)
  local shown
  local function sync()
    local here = api.nvim_get_current_buf() == buf
    if here and not shown then
      shown = vim.o.guicursor
      vim.o.guicursor = (shown ~= "" and shown .. "," or "") .. "n-v:WeldGitCursor"
    elseif not here and shown then
      vim.o.guicursor, shown = shown, nil
    end
  end
  -- Leaving is followed at once: the next buffer may have a cursor of its own to hide. Entering may be for a moment only.
  api.nvim_create_autocmd("BufEnter", { group = group, buffer = buf, callback = vim.schedule_wrap(sync) })
  api.nvim_create_autocmd({ "BufLeave", "BufWipeout" }, { group = group, buffer = buf, callback = function()
    if shown then
      vim.o.guicursor, shown = shown, nil
    end
    vim.schedule(sync)
  end })
  vim.schedule(sync)
end

--- Open a rounded panel: out of the island, or at = "cursor". o: title, hints {{key, word}}, width, height, zindex,
--- pill(row): whether a row is one to choose; the pill then is the cursor
function M.float(buf, enter, o)
  o.cursor = { fn.screenrow() - 1, fn.screencol() - 1 }
  local win = api.nvim_open_win(buf, enter, (config(o)))
  floats[win] = o
  M.resize(win)
  if o.pill then
    vim.wo[win][0].cursorline = true -- unseen: it makes Neovim draw the rows the cursor leaves and enters
    M.hide_cursor(buf, group)
    api.nvim_create_autocmd("CursorMoved", { group = group, buffer = buf, callback = function()
      if floats[win] and api.nvim_win_get_buf(win) == buf then
        M.move(win)
      end
    end })
  end
  return win
end

--- A row of a list as a pill, `width` cells wide; none without a row. open: its start is in the window's columns
function M.pill(buf, row, width, open)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  if not row or row >= api.nvim_buf_line_count(buf) then
    return
  end
  local edge = round.filled() and "WeldPillEdge" or "WeldPillEdgeLoose"
  api.nvim_buf_set_extmark(buf, ns, row, 0, { end_row = row + 1, hl_group = "WeldGitPill", hl_eol = true, strict = false })
  -- A closed fold is not filled past its text by `hl_eol`.
  local used = width_of(api.nvim_buf_get_lines(buf, row, row + 1, false)[1])
  if open and used < width - 1 then
    api.nvim_buf_set_extmark(buf, ns, row, 0, {
      virt_text = { { (" "):rep(width - 1 - used), "WeldGitPill" } }, virt_text_win_col = used, hl_mode = "replace",
    })
  end
  for col, glyph in pairs({ [0] = not open and round.LEFT or nil, [width - 1] = round.RIGHT }) do
    api.nvim_buf_set_extmark(buf, ns, row, 0, { virt_text = { { glyph, edge } }, virt_text_win_col = col, hl_mode = "replace" })
  end
end

-- Panels of files --------------------------------------------------------------------------------
-- Painted behind the rows as the explorer does it: the first row in the window bar, the last one below the last row,
-- or over the last one of the window when there are more.

---@type table<integer, table> by buffer: {buf, win, side, rows, spans, redraw}
M.sheets = {}

local WINHL = "CursorLine:WeldGitNone,Visual:WeldGitNone,Folded:WeldGitNone"
for _, name in ipairs({ "NormalNC", "WinBar", "WinBarNC", "StatusLine", "StatusLineNC", "EndOfBuffer", "WinSeparator" }) do
  WINHL = WINHL .. "," .. name .. ":Normal"
end

--- Free columns at each side. The separator of a panel at the left or right is one.
local function margins(sheet)
  return sheet.side == "right" and 0 or 1, sheet.side == "left" and 0 or 1
end

--- Room for the text of a row.
function M.room(sheet)
  local left, right = margins(sheet)
  return math.max(1, sheet.width - left - right - 2 * PAD)
end

--- Make a buffer a panel. side: "left", "right" or "below". redraw() draws it again, with M.draw.
function M.sheet(buf, side, redraw)
  local sheet = { buf = buf, side = side, redraw = redraw, rows = {}, spans = {}, width = side == "left" and M.WIDTH or vim.o.columns }
  M.sheets[buf] = sheet
  local group = api.nvim_create_augroup("weld_git_sheet_" .. buf, {})
  local function on(event, callback)
    api.nvim_create_autocmd(event, { group = group, buffer = buf, callback = callback })
  end
  M.hide_cursor(buf, group)
  on("CursorMoved", function()
    M.settle(sheet)
  end)
  on("BufWipeout", function()
    M.sheets[buf] = nil
    vim.schedule(function()
      api.nvim_del_augroup_by_id(group)
    end)
  end)
  return sheet
end

--- Dress the window that shows a panel.
function M.dress(sheet, win)
  sheet.win = win
  sheet.width = api.nvim_win_get_width(win)
  for name, value in pairs({
    number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", statuscolumn = "", colorcolumn = "",
    wrap = false, list = false, spell = false, diff = false, scrollbind = false, cursorbind = false,
    cursorline = true, cursorlineopt = "line", -- unseen: it makes Neovim draw the rows the cursor leaves and enters
    winfixwidth = true, winfixheight = true, winhighlight = WINHL, statusline = " ",
    fillchars = "eob: ,fold: ,stl: ,stlnc: ,vert: ,vertleft: ,vertright: ,verthoriz: ,horiz: ,horizup: ,horizdown: ",
    scrolloff = math.max(vim.o.scrolloff, 1), -- the last row is the end of the panel
  }) do
    api.nvim_set_option_value(name, value, { win = win, scope = "local" })
  end
end

--- Keep the last row off the end of the panel, and no free rows below it.
function M.settle(sheet)
  local win = sheet.win
  if not (win and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == sheet.buf) then
    return
  end
  api.nvim_win_call(win, function()
    local count, height = api.nvim_buf_line_count(sheet.buf), fn.winheight(0)
    local below = api.nvim_win_text_height(win, { start_row = fn.line("w0") - 1 }).all -- with the end of the panel
    if below == height + 1 and fn.line(".") > count - math.max(vim.wo.scrolloff, 1) then
      fn.winrestview({ topline = fn.line("w0") + 1 })
    elseif below < height and fn.line("w0") > 1 then
      vim.cmd("normal! " .. (height - below) .. vim.keycode("<c-y>"))
    end
  end)
end

--- Draw rows of segments {text, group, cut = "head"|"tail"}; see layout(). Rows get `from` and `to`, the bytes of the
--- segment that can be cut. `row.closed` is what a closed fold at that row shows.
function M.draw(sheet, rows)
  local win = sheet.win and api.nvim_win_is_valid(sheet.win) and sheet.win
  if win then
    sheet.width = api.nvim_win_get_width(win)
  end
  local left, right = margins(sheet)
  local room, before, text = M.room(sheet), (" "):rep(left + PAD), {}
  -- The panel of a page: its first row is the top end, under a blank window bar, and it goes down the whole window.
  if sheet.page and win then
    while rows[#rows] and rows[#rows].filler do
      rows[#rows] = nil
    end
    if not (rows[1] and rows[1].rim) then
      table.insert(rows, 1, { plain = true, rim = true })
    end
    local over = round.filled() and 3 or 2 -- the bar, the end below and the air above, under the island's bubble
    for i = #rows + 1, api.nvim_win_get_height(win) - over do
      rows[i] = { plain = true, filler = true }
    end
  end
  sheet.rows, sheet.spans = rows, {}
  for i, row in ipairs(rows) do
    local segs, from, to = M.layout(row, room)
    row.from, row.to = from and from + #before, to and to + #before
    local parts, spans, col = { before }, {}, #before
    for _, seg in ipairs(segs) do
      parts[#parts + 1] = seg[1]
      if seg[2] and seg[1] ~= "" then
        spans[#spans + 1] = { col, col + #seg[1], seg[2] }
      end
      col = col + #seg[1]
    end
    parts[#parts + 1] = (" "):rep(PAD)
    text[i], sheet.spans[i], spans.length = table.concat(parts), spans, col + PAD
  end
  vim.bo[sheet.buf].modifiable = true
  api.nvim_buf_set_lines(sheet.buf, 0, -1, false, text)
  vim.bo[sheet.buf].modifiable = false

  local frame = round.frame(math.max(4, sheet.width - left - right))
  table.insert(frame.bottom, 1, { (" "):rep(left) })
  frame.bottom[#frame.bottom + 1] = { (" "):rep(right) }
  sheet.bottom, sheet.side_chunk = frame.bottom, not round.filled() and frame.side or nil
  api.nvim_buf_set_extmark(sheet.buf, ns, #rows - 1, 0, { id = 1, virt_lines = { frame.bottom } })
  if win then
    local top = (" "):rep(left)
    for _, chunk in ipairs(frame.top) do
      top = top .. "%#" .. chunk[2] .. "#" .. chunk[1]
    end
    if sheet.page then
      sheet.top, top = vim.list_extend({ { (" "):rep(left) } }, frame.top), " "
    end
    if vim.wo[win].winbar ~= top then
      vim.wo[win][0].winbar = top
    end
  end
end

--- Groups of the pill and its ends in the window being drawn.
local function pill_groups(sheet)
  if sheet.calm then
    return "WeldGitCalm", "WeldGitCalmEdge"
  end
  return "WeldGitPill", sheet.side_chunk and "WeldPillEdgeLoose" or "WeldPillEdge"
end

--- 'foldtext' of a panel: the row as a closed one, painted here because marks are not drawn on folds.
function M.foldtext()
  local sheet = M.sheets[api.nvim_get_current_buf()]
  local row = sheet and sheet.rows[vim.v.foldstart]
  if not row then
    return ""
  end
  local left, right = margins(sheet)
  local line = fn.line(".")
  local chosen = line >= vim.v.foldstart and line <= vim.v.foldend
  local tone = not sheet.side_chunk and "WeldPanel" or "Normal"
  local pill, edge = pill_groups(sheet)
  local function group(own)
    local groups = { tone }
    groups[2] = chosen and pill or own
    groups[3] = chosen and own or nil
    return groups
  end
  local side = sheet.side_chunk or { " ", tone }
  local chunks = { { (" "):rep(left), "Normal" }, side, chosen and { round.LEFT, edge } or { " ", tone }, { " ", group() } }
  for _, seg in ipairs((M.layout(row.closed or row, M.room(sheet)))) do
    chunks[#chunks + 1] = { seg[1], group(seg[2]) }
  end
  vim.list_extend(chunks, { { " ", group() }, chosen and { round.RIGHT, edge } or { " ", tone }, side, { (" "):rep(right), "Normal" } })
  return chunks
end

local painted
api.nvim_set_decoration_provider(ns, {
  on_win = function(_, win, buf, top, bottom)
    painted = M.sheets[buf]
    if not painted or painted.win ~= win or #painted.spans == 0 then
      return false
    end
    painted.cursor, painted.toprow = api.nvim_win_get_cursor(win)[1] - 1, top
    local focus = api.nvim_get_current_win()
    painted.calm = focus ~= win and api.nvim_win_get_config(focus).relative == ""
    painted.first, painted.last = painted.cursor, painted.cursor
    if focus == win and fn.mode():find("^[vV\22]") then
      local other = fn.line("v") - 1
      painted.first, painted.last = math.min(painted.cursor, other), math.max(painted.cursor, other)
    end
    -- The row at the end of the window gives its place to the end of the panel while there are more below.
    local height = api.nvim_win_get_height(win) - (vim.wo[win].winbar ~= "" and 1 or 0)
    painted.rim = nil
    if height > 2 and api.nvim_win_text_height(win, { start_row = top }).all > height then
      local last = api.nvim_win_text_height(win, { start_row = top, max_height = height }).end_row
      painted.rim = last ~= painted.cursor and last or nil
    end
    return true
  end,
  on_line = function(_, _, buf, row)
    local sheet = painted
    local spans = sheet.spans[row + 1]
    if not spans then
      return
    end
    local function mark(col, opts)
      opts.ephemeral = true
      api.nvim_buf_set_extmark(buf, ns, row, col, opts)
    end
    if sheet.page and row == sheet.toprow then
      return mark(0, { virt_text = sheet.top, virt_text_pos = "overlay" })
    end
    if row == sheet.rim then
      return mark(0, { virt_text = sheet.bottom, virt_text_pos = "overlay" })
    end
    local from, to = margins(sheet), spans.length
    if sheet.side_chunk then
      mark(from, { virt_text = { sheet.side_chunk }, virt_text_pos = "overlay" })
      mark(to - 1, { virt_text = { sheet.side_chunk }, virt_text_pos = "overlay" })
    else
      mark(from, { end_col = to, hl_group = "WeldPanel", priority = 1 })
    end
    if row >= sheet.first and row <= sheet.last and not (sheet.rows[row + 1] or {}).plain then
      local pill, edge = pill_groups(sheet)
      mark(from + 1, { virt_text = { { round.LEFT, edge } }, virt_text_pos = "overlay" })
      mark(to - 2, { virt_text = { { round.RIGHT, edge } }, virt_text_pos = "overlay" })
      mark(from + 2, { end_col = to - 2, hl_group = pill, priority = 2 })
    end
    for _, span in ipairs(spans) do
      mark(span[1], { end_col = span[2], hl_group = span[3], priority = 3 })
    end
  end,
})

-- Changes around them ----------------------------------------------------------------------------

local function redraw_sheets()
  for _, sheet in pairs(M.sheets) do
    if sheet.win and api.nvim_win_is_valid(sheet.win) then
      sheet.redraw()
    end
  end
end
api.nvim_create_autocmd("User", { -- also after another colorscheme
  group = group,
  pattern = "WeldRound",
  callback = function()
    highlights()
    redraw_sheets()
    for win in pairs(floats) do
      M.resize(win)
    end
  end,
})
api.nvim_create_autocmd("WinResized", {
  group = group,
  callback = function()
    for _, sheet in pairs(M.sheets) do
      if sheet.win and api.nvim_win_is_valid(sheet.win) and api.nvim_win_get_width(sheet.win) ~= sheet.width then
        sheet.redraw()
      end
    end
  end,
})
api.nvim_create_autocmd("WinClosed", {
  group = group,
  callback = function(ev)
    floats[tonumber(ev.match)] = nil
  end,
})
api.nvim_create_autocmd({ "WinEnter", "WinLeave" }, { -- the pill gets calmer or comes back
  group = group,
  callback = vim.schedule_wrap(function()
    for _, sheet in pairs(M.sheets) do
      if sheet.win and api.nvim_win_is_valid(sheet.win) then
        api.nvim__redraw({ win = sheet.win, valid = false })
      end
    end
  end),
})
highlights()

return M
