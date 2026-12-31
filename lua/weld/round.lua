-- Rounded shapes and the tones they use, both taken from whatever colorscheme is active.
-- One-row pills are font glyphs. Larger panels get their corners as tiny images (kitty graphics protocol, unicode
-- placeholders: plain cells for Neovim and tmux); terminals without it get a thin rounded outline of the same size.
local api, uv = vim.api, vim.uv
local M = {}

M.LEFT, M.RIGHT = "\u{e0b6}", "\u{e0b4}" -- the ends of a pill

-- Tones -------------------------------------------------------------------------------------------

local function channels(color)
  return math.floor(color / 0x10000), math.floor(color / 0x100) % 0x100, color % 0x100
end

--- `amount` of `b` over `a`.
function M.mix(a, b, amount)
  local ret = 0
  for _, unit in ipairs({ 0x10000, 0x100, 1 }) do
    local from, to = math.floor(a / unit) % 256, math.floor(b / unit) % 256
    ret = ret + math.floor(from + (to - from) * amount + 0.5) * unit
  end
  return ret
end

--- WCAG contrast ratio, 1 to 21.
function M.contrast(a, b)
  local function luminance(color)
    local r, g, b_ = channels(color)
    return 0.2126 * (r / 255) ^ 2.2 + 0.7152 * (g / 255) ^ 2.2 + 0.0722 * (b_ / 255) ^ 2.2
  end
  local x, y = luminance(a), luminance(b)
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05)
end

local function first(attr, names)
  for _, name in ipairs(names) do
    local color = api.nvim_get_hl(0, { name = name, link = false })[attr]
    if color then
      return color
    end
  end
  api.nvim_set_hl(0, "Bold", { bold = true, default = true }) -- few colorschemes have it
end

--- How far two colors are in hue, whatever their brightness: 0 for shades of the same one.
local function tinge(a, b)
  local r, g, b_ = channels(a)
  local x, y, z = channels(b)
  local p, q = math.max(r, g, b_, 1), math.max(x, y, z, 1)
  return math.abs(r / p - x / q) + math.abs(g / p - y / q) + math.abs(b_ / p - z / q)
end

--- The color the colorscheme signs with: its statusline's normal mode, or the next one that is neither a shade of the
--- text nor lost on `bg`.
local function accent(bg, text)
  local ok, theme = pcall(require("weld.theme.lualine"))
  local a = ok and theme.normal and theme.normal.a
  local color = type(a) == "table" and a.bg or -1
  color = type(color) == "string" and api.nvim_get_color_by_name(color) or color
  local info = first("fg", { "DiagnosticInfo" })
  for _, candidate in ipairs({
    color,
    info ~= 0xadd8e6 and info or -1, -- LightBlue: Neovim's own, the colorscheme did not choose it
    first("fg", { "Function" }) or -1,
    first("fg", { "Title" }) or -1,
  }) do
    if candidate >= 0 and tinge(candidate, text) >= 0.2 and M.contrast(candidate, bg) >= 2 then
      return candidate
    end
  end
end

--- Tones of the active colorscheme, as numbers. `bg` stays unpainted when transparency is on.
function M.colors()
  local dark = vim.o.background == "dark"
  local normal = api.nvim_get_hl(0, { name = "Normal", link = false })
  local bg = normal.bg
    or require("weld.theme").background()
    or first("bg", { "NormalFloat", "Pmenu", "StatusLine" })
    or (dark and 0x1e1e1e or 0xfafafa)
  local text = normal.fg or (dark and 0xd0d0d0 or 0x303030)
  local tint = accent(bg, text) or text
  local panel = M.mix(bg, text, 0.075)
  return {
    bg = bg,
    panel = panel,
    pill = M.mix(panel, tint, 0.26), -- the selected row
    text = text,
    muted = M.mix(text, bg, 0.35),
    faint = M.mix(text, bg, 0.6),
    accent = tint,
    error = first("fg", { "DiagnosticError" }) or 0xe05050,
    warn = first("fg", { "DiagnosticWarn" }) or 0xe0a050,
  }
end

function M.apply()
  local c = M.colors()
  for name, spec in pairs({
    WeldPanel = { fg = c.text, bg = c.panel, blend = 0 },
    WeldPanelEdge = { fg = c.panel, blend = 0 }, -- the ends of a pill of the panel's tone
    WeldClear = { bg = c.bg, blend = 100 }, -- what is behind a float with 'winblend' shows through
    WeldPill = { bg = c.pill },
    WeldPillEdge = { fg = c.pill, bg = c.panel }, -- on a panel
    WeldPillEdgeLoose = { fg = c.pill }, -- on the page
    WeldOutline = { fg = c.faint },
    WeldAccent = { fg = c.accent },
    WeldMuted = { fg = c.muted },
    WeldFaint = { fg = c.faint },
  }) do
    api.nvim_set_hl(0, name, spec)
  end
  api.nvim_set_hl(0, "Bold", { bold = true, default = true }) -- few colorschemes have it
end

-- Corners -----------------------------------------------------------------------------------------

local HOLD = vim.fn.nr2char(0x10EEEE)
local MARK = { vim.fn.nr2char(0x305), vim.fn.nr2char(0x30D), vim.fn.nr2char(0x30E), vim.fn.nr2char(0x310) }
local SAMPLES = 4 -- per axis and pixel

local terminal ---@type {width:integer, height:integer, tmux:boolean}? size of a cell; nil without graphics
local signature
local images = {} ---@type table<string, {id:integer, cells:table}>
local count = 0

local function send(text)
  if terminal and terminal.tmux then
    text = "\27Ptmux;" .. text:gsub("\27", "\27\27") .. "\27\\"
  end
  api.nvim_ui_send(text)
end

local function forget()
  for _, image in pairs(images) do
    send(("\27_Ga=d,d=I,q=2,i=%d\27\\"):format(image.id))
  end
  images = {}
end

--- RGBA pixels of the part of a rounded box that starts at a corner ("tl", "br"...) or a side ("l", "r"), "f"
--- being straight. `inset` pixels stay transparent above and below the box.
local function pixels(part, color, width, height, radius, inset)
  local r, g, b = channels(color)
  local out, box = {}, height - 2 * inset
  for y = 0, height - 1 do
    for x = 0, width - 1 do
      local inside = 0
      for i = 0, SAMPLES * SAMPLES - 1 do
        local dx = x + (i % SAMPLES + 0.5) / SAMPLES
        local dy = y + (math.floor(i / SAMPLES) + 0.5) / SAMPLES - inset
        local within = dy >= 0 and dy <= box
        dx = part == "f" and radius or part:find("r") and width - dx or dx
        dy = part:find("b") and box - dy or #part == 1 and math.min(dy, box - dy) or dy
        if within and (dx >= radius or dy >= radius or (radius - dx) ^ 2 + (radius - dy) ^ 2 <= radius * radius) then
          inside = inside + 1
        end
      end
      out[#out + 1] = string.char(r, g, b, math.floor(inside / SAMPLES ^ 2 * 255 + 0.5))
    end
  end
  return table.concat(out)
end

--- Cells that show an image `cols` x `rows` cells large, sent once for each `key`: a list of rows, each a list of
--- { text, group } chunks one cell wide. `draw` gets its size in pixels and returns them as RGBA.
---@return table[]? nil when the terminal has no graphics
local function image(key, cols, rows, draw)
  if not terminal then
    return
  end
  if images[key] then
    return images[key].cells
  end
  count = count % 0xff + 1
  local id = (uv.os_getpid() % 0xffff + 1) * 0x100 + count -- also the color of its cells
  local width, height = cols * terminal.width, rows * terminal.height
  local data = vim.base64.encode(draw(width, height))
  for from = 1, #data, 4096 do
    local head = from == 1
        and ("a=T,U=1,q=2,f=32,s=%d,v=%d,i=%d,c=%d,r=%d,"):format(width, height, id, cols, rows)
      or ""
    send(("\27_G%sm=%d;%s\27\\"):format(head, from + 4096 <= #data and 1 or 0, data:sub(from, from + 4095)))
  end
  local group = "WeldCorner" .. count
  api.nvim_set_hl(0, group, { fg = id, blend = 0 }) -- blending would change the color, which names the image
  local cells = {}
  for row = 1, rows do
    cells[row] = {}
    for col = 1, cols do
      cells[row][col] = { HOLD .. MARK[row] .. MARK[col], group }
    end
  end
  images[key] = { id = id, cells = cells }
  return cells
end

--- Cells of a corner or side, as `image` returns them.
local function piece(part, cols, rows, radius, inset, color)
  if not terminal then
    return
  end
  inset, color = inset or 0, color or api.nvim_get_hl(0, { name = "WeldPanel" }).bg
  local key = ("%s:%d:%d:%g:%g:%d"):format(part, cols, rows, radius, inset, color)
  return image(key, cols, rows, function(width, height)
    return pixels(part, color, width, height, radius * terminal.height, inset * terminal.height)
  end)
end

--- A picture in a line of text, as chunks: up to 4 cells wide.
---@return table[]? nil when the terminal has no graphics
function M.picture(key, cols, draw)
  local cells = image(key, cols, 1, draw)
  return cells and cells[1]
end

--- Whether panels are filled; otherwise they are outlined and `WeldPanel` should not be painted.
function M.filled()
  return terminal ~= nil
end

--- The pill of a chosen row with a blank one above and below: half a row of `group`'s color over each of them, `width`
--- cells wide. `top` and `bottom` go on the blank rows, `left` and `right` are the ends on the row itself.
---@return {top:table[], bottom:table[], left:table, right:table}? nil when the terminal has no graphics
function M.tall(width, group)
  if not terminal or width < 6 then
    return
  end
  local color = api.nvim_get_hl(0, { name = group, link = false }).bg
  local function part(name, cols)
    return piece(name, cols, 3, 1, 0.5, color)
  end
  local left, right, fill = part("l", 3), part("r", 3), part("f", 1)
  local function half(row)
    local chunks = vim.list_extend({}, left[row])
    chunks[#chunks + 1] = { fill[row][1][1]:rep(width - 6), fill[row][1][2] }
    return vim.list_extend(chunks, right[row])
  end
  return { top = half(1), bottom = half(3), left = left[2][1], right = right[2][3] }
end

--- The bubble: `chunks` (`used` cells of them) on a row with round ends and half a row of the panel's color above and
--- below. Three rows of chunks, `width` cells wide; nil without graphics, where a pill of one row has to do.
function M.bubble(chunks, used, width)
  local tall = M.tall(width, "WeldPanel")
  if not tall then
    return
  end
  local middle = vim.list_extend({ tall.left }, chunks)
  vim.list_extend(middle, { { (" "):rep(width - 2 - used), "WeldPanel" }, tall.right })
  return { tall.top, middle, tall.bottom }
end

--- The same as the border of a float of one row, `width` cells wide without it, as keys of its config.
function M.around(width, group)
  local tall = M.tall(width + 2, group or "WeldPanel")
  if not tall then
    return { border = { "", "", "", M.RIGHT, "", "", "", M.LEFT } }
  end
  local top, bottom = tall.top, tall.bottom
  return {
    border = { top[1], " ", top[#top], tall.right, bottom[#bottom], " ", bottom[1], tall.left },
    title = vim.list_slice(top, 2, #top - 1),
    footer = vim.list_slice(bottom, 2, #bottom - 1),
  }
end

--- First and last row of a panel `width` cells wide, as chunks, and the chunk of its sides on the rows in between.
--- group: whose background it has, when it is not the panel's
function M.frame(width, group)
  group = group or "WeldPanel"
  local color = api.nvim_get_hl(0, { name = group, link = false }).bg
  local function corner(name)
    return piece(name, 2, 1, 1, 0, color)
  end
  local tl = corner("tl")
  if not tl then
    local line = ("─"):rep(width - 2)
    return {
      top = { { "╭" .. line .. "╮", "WeldOutline" } },
      bottom = { { "╰" .. line .. "╯", "WeldOutline" } },
      side = { "│", "WeldOutline" },
    }
  end
  local fill = { (" "):rep(width - 4), group }
  local tr, bl, br = corner("tr")[1], corner("bl")[1], corner("br")[1]
  return {
    top = { tl[1][1], tl[1][2], fill, tr[1], tr[2] },
    bottom = { bl[1], bl[2], fill, br[1], br[2] },
    side = { " ", group },
  }
end

--- What makes a float `width` cells wide a rounded panel, as keys of its config, and the group for its text. A corner
--- is two cells and a border one: the others are in the title and the footer. `outlined` as in terminals without images,
--- `group` as in `M.frame`.
function M.border(width, outlined, group)
  if outlined or not terminal then
    return { border = "rounded" }, "Normal"
  end
  local frame = M.frame(width + 2, group)
  local first, last = table.remove(frame.top, 1), table.remove(frame.top)
  local start, stop = table.remove(frame.bottom, 1), table.remove(frame.bottom)
  local side = frame.side
  return {
    border = { first, side, last, side, stop, side, start, side },
    title = frame.top,
    footer = frame.bottom,
  }, group or "WeldPanel"
end

--- Give the corners of a float made with `M.border`, or `M.ends` too, the background that is under each of their cells: a cell has one,
--- and without it the outside of the curve is the page's.
--- shortcut: grid 1 holds only the splits, so a float over a float shows what the splits have there; taken when the
--- float is placed, not when what is under it changes.
function M.behind(win)
  local config = api.nvim_win_get_config(win)
  local border, title, footer = config.border, config.title, config.footer
  if not terminal or type(title) ~= "table" or type(footer) ~= "table" then
    return
  end
  local top, left = unpack(api.nvim_win_get_position(win))
  local function paint(chunk, row, col)
    local group = type(chunk) == "table" and tostring(chunk[2]):match("^WeldCorner%d+")
    if not group or row < 0 or col < 0 or row >= vim.o.lines or col >= vim.o.columns then
      return
    end
    local under = api.nvim__inspect_cell(1, row, col)[2]
    local bg = under and under.background
    chunk[2] = bg and group .. "_" .. bg or group
    if bg then
      api.nvim_set_hl(0, chunk[2], { fg = api.nvim_get_hl(0, { name = group }).fg, bg = bg, blend = 0 })
    end
  end
  local right, bottom = left + config.width + 1, top + config.height + 1
  for _, edge in ipairs({ { title, top, 1, 3 }, { footer, bottom, 7, 5 } }) do
    local row, col = edge[2], left + 1
    paint(border[edge[3]], row, left)
    for _, chunk in ipairs(edge[1]) do
      paint(chunk, row, col)
      col = col + api.nvim_strwidth(chunk[1])
    end
    paint(border[edge[4]], row, right)
  end
  paint(border[8], top + 1, left) -- the ends of a field
  paint(border[4], top + 1, right)
  api.nvim_win_set_config(win, { border = border, title = title, footer = footer })
end

--- The three rows of a field with round ends, as chunks; the middle one leaves `width - 8` cells for text.
function M.field(width)
  local left = piece("l", 4, 3, 1.5)
  if not left then
    local frame = M.frame(width)
    return { frame.top, { { "│", "WeldOutline" }, { (" "):rep(width - 2) }, { "│", "WeldOutline" } }, frame.bottom }
  end
  local right, rows = piece("r", 4, 3, 1.5), {}
  for row = 1, 3 do
    rows[row] = vim.list_extend(vim.list_extend({}, left[row]), { { (" "):rep(width - 8), "WeldPanel" } })
    vim.list_extend(rows[row], right[row])
  end
  return rows
end

--- The same field as the border of a float of one row, `width` cells wide without it: its keys over those of
--- `M.border`. The curve only reaches the first cell of the middle row, so the rest of it is free.
function M.ends(width)
  local left = piece("l", 4, 3, 1.5)
  if not left then
    return {}
  end
  local right = piece("r", 4, 3, 1.5)
  local function edge(row)
    local chunks = vim.list_slice(left[row], 2)
    chunks[4] = { (" "):rep(width - 6), "WeldPanel" }
    return vim.list_extend(chunks, right[row], 1, 3)
  end
  local fill = { " ", "WeldPanel" }
  return {
    border = { left[1][1], fill, right[1][4], right[2][4], right[3][4], fill, left[3][1], left[2][1] },
    title = edge(1),
    footer = edge(3),
  }
end

--- The rows of the screen above the bar at the bottom.
function M.bottom()
  return vim.o.lines - vim.o.cmdheight - (vim.o.laststatus > 0 and 1 or 0)
end

--- The columns left of the tree when it is at the right: a panel over it reads as a single odd shape.
function M.right()
  local right = vim.o.columns
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local col = api.nvim_win_get_position(win)[2]
    local tree = vim.bo[api.nvim_win_get_buf(win)].filetype == "weld_explorer"
    if tree and col > 0 and api.nvim_win_get_config(win).relative == "" then
      right = math.min(right, col - 1)
    end
  end
  return right
end

-- Terminal ----------------------------------------------------------------------------------------

--- Size of a cell in pixels, from the terminal Neovim's UI runs in.
local function cell_size()
  local ffi = require("ffi")
  pcall(ffi.cdef, "int ioctl(int, unsigned long, ...);")
  local fd = uv.fs_open(("/proc/%d/fd/1"):format(uv.os_getppid()), "r", 0)
  if not fd then
    return -- shortcut: Linux only, outlines elsewhere; ask with `CSI 16 t` when weld runs on macOS
  end
  local size = ffi.new("unsigned short[4]")
  local ok = ffi.C.ioctl(fd, 0x5413, size) == 0 -- TIOCGWINSZ: rows, columns, width, height
  uv.fs_close(fd)
  if ok and size[0] > 0 and size[1] > 0 and size[2] > 0 then
    return math.floor(size[2] / size[1]), math.floor(size[3] / size[0])
  end
end

local function update(name, width, height, tmux, client)
  local graphics = name and (name:find("ghostty") or name:find("kitty")) and (width or 0) > 0
  local new = graphics and ("%s %d %d %s"):format(name, width, height, client) or ""
  if new == signature then
    return
  end
  forget()
  signature = new
  terminal = graphics and { width = width, height = height, tmux = tmux } or nil
  if terminal then
    pcall(api.nvim__inspect_cell, 1, 0, 0) -- the first call empties the highlight tables: do it before `M.behind`
    vim.cmd("redraw!")
  end
  api.nvim_exec_autocmds("User", { pattern = "WeldRound", modeline = false })
end

--- Another font size or another terminal attached to tmux needs its own images.
local function detect()
  if not vim.env.TMUX then
    local width, height = cell_size()
    return update(vim.env.TERM, width, height, false, "")
  end
  local format = "#{allow-passthrough} #{client_cell_width} #{client_cell_height} #{client_pid} #{client_termname}"
  local cmd = { "tmux", "display-message", "-p", "-t", vim.env.TMUX_PANE or "", format }
  pcall(vim.system, cmd, { text = true }, vim.schedule_wrap(function(result)
    local pass, width, height, client, name = (result.stdout or ""):match("^(%S+) (%d+) (%d+) (%d+) (%S+)")
    if pass == "on" or pass == "all" then
      update(name, tonumber(width), tonumber(height), true, client)
    else
      update()
    end
  end))
end

function M.setup()
  local group = api.nvim_create_augroup("WeldRound", { clear = true })
  api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = function()
      M.apply()
      forget() -- `:hi clear` took their groups, and the panel has another tone
      api.nvim_exec_autocmds("User", { pattern = "WeldRound", modeline = false })
    end,
  })
  api.nvim_create_autocmd({ "UIEnter", "VimResized", "FocusGained", "VimResume" }, { group = group, callback = detect })
  api.nvim_create_autocmd("VimLeavePre", { group = group, callback = forget })
  M.apply()
  if #api.nvim_list_uis() > 0 then
    detect()
  end
end

return M
