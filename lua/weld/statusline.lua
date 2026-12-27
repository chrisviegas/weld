-- The island: one pill centred in the top row (the tabline) instead of a statusline. A dot in the mode's color, the
-- file after its path, the branch and the position; anything else is there only while it has something to say.
local M = {}
local api, fn = vim.api, vim.fn
local round = require("weld.round")

local WIDTH = 36 -- of its text at least, so that most files get the same island
local AIR = 9 -- between file and branch; what comes and goes takes from it and moves nothing else
local BRANCH, TAB = 24, 20 -- longest names
local PAGE, PILL = "%#WeldIslandPage#", "%#WeldIsland#"
M.AIR_BAR = "%#WinBar# " -- the blank row between the island and the text

local MODES = { -- by first letter; the names are those of the lualine themes
  v = "visual",
  V = "visual",
  ["\22"] = "visual",
  s = "visual",
  S = "visual",
  ["\19"] = "visual",
  i = "insert",
  R = "replace",
  r = "command",
  c = "command",
  t = "terminal",
}

-- Highlights --------------------------------------------------------------------------------------

local function define()
  local c = round.colors()
  local theme = require("weld.theme.lualine")()
  local special = api.nvim_get_hl(0, { name = "Special", link = false }).fg
  if not special or round.contrast(special, c.panel) < 2 then
    special = c.accent
  end
  local groups = {
    Page = { fg = c.faint },
    [""] = { fg = c.text, bg = c.panel, blend = 0 },
    Name = { fg = c.text, bg = c.panel, bold = true, blend = 0 },
    Muted = { fg = c.muted, bg = c.panel, blend = 0 },
    Special = { fg = special, bg = c.panel, blend = 0 },
    Error = { fg = c.error, bg = c.panel, blend = 0 },
    Warn = { fg = c.warn, bg = c.panel, blend = 0 },
  }
  for _, mode in ipairs({ "normal", "visual", "insert", "replace", "command", "terminal" }) do
    local a = (theme[mode] or theme.normal).a
    local color = type(a) == "table" and a.bg or -1
    color = type(color) == "string" and api.nvim_get_color_by_name(color) or color
    if color < 0 or round.contrast(color, c.panel) < (mode == "normal" and 3 or 1.5) then
      color = c.accent -- the dot has to be seen
    end
    groups[mode] = { fg = color, bg = c.panel, blend = 0 }
  end
  for name, spec in pairs(groups) do
    api.nvim_set_hl(0, "WeldIsland" .. name, spec)
  end
  local line = api.nvim_get_hl(0, { name = "WinSeparator", link = false }).fg
  if not line or round.contrast(line, c.bg) < 1.1 then
    line = c.faint
  end
  api.nvim_set_hl(0, "WinSeparator", { fg = line }) -- a line, not a bar
  -- They would shine through around the island, under it and behind the line between stacked splits.
  local bars = { "TabLineFill", "StatusLine", "StatusLineNC", "StatusLineTerm", "StatusLineTermNC", "WinBar", "WinBarNC" }
  for _, name in ipairs(bars) do
    api.nvim_set_hl(0, name, {})
  end
end

-- What a window is called -------------------------------------------------------------------------

local LABELS = {
  DiffviewFileHistory = "File history",
  DiffviewFiles = "Diffview",
  WeldGit = "Git",
  WeldGitDiff = "Git",
  gitcommit = "Commit message",
  gitrebase = "Rebase",
  ["grug-far"] = "Search and replace",
  weld_explorer = "Files",
  weld_noice = "Messages",
}

--- Name of a window that is not a file: a list, a panel, a terminal.
local function label(win, buf)
  local bo, name = vim.bo[buf], api.nvim_buf_get_name(buf)
  if bo.buftype == "terminal" then
    return vim.fs.basename(name:match("//%d+:(%S+)") or "Terminal")
  elseif bo.buftype == "quickfix" then
    return fn.win_gettype(win) == "loclist" and "Location list" or "Quickfix"
  elseif fn.win_gettype(win) == "command" then
    return "Command line"
  elseif LABELS[bo.filetype] then
    return LABELS[bo.filetype]
  elseif vim.startswith(name, fn.stdpath("data") .. "/scratch/") then
    return "Scratch"
  elseif bo.buftype == "" or bo.buftype == "help" or name:find("^gitsigns://") or name:find("^neogit://") then
    return
  end
  -- NeogitCommitView, weld_trouble, gitsigns-blame
  local text = bo.filetype:gsub("^weld_", ""):gsub("^gitsigns%-", ""):gsub("(%l)(%u)", "%1 %2"):gsub("[_%-]", " ")
  return text == "" and "Scratch" or text:sub(1, 1):upper() .. text:sub(2):lower()
end

--- How many names at the end of the path, its own included, a file shares with a loaded one called the same.
local function shared(buf, path)
  local parts, same = vim.split(path, "/", { plain = true }), 0
  for _, other in ipairs(api.nvim_list_bufs()) do
    if other ~= buf and api.nvim_buf_is_loaded(other) and vim.bo[other].buflisted then
      local theirs, count = vim.split(api.nvim_buf_get_name(other), "/", { plain = true }), 0
      while parts[#parts - count] and parts[#parts - count] == theirs[#theirs - count] do
        count = count + 1
      end
      same = math.max(same, count)
    end
  end
  return same
end

--- The folder that tells a file from the loaded ones with the same name.
local function folder(path, same)
  local parts = vim.split(path, "/", { plain = true })
  return same > 0 and parts[#parts - same] and parts[#parts - same] .. (same > 1 and "/\u{2026}/" or "/") or ""
end

--- The way to a file from the working directory, or from its root: the first folder, the last one and the one that
--- tells it from the others with the same name, like LazyVim's pretty_path.
local function trail(buf, path, same)
  local root = require("weld.root")
  path = vim.fs.normalize(path)
  local relative = vim.fs.relpath(vim.uv.cwd() or "", path)
    or vim.fs.relpath(root.cwd(), path)
    or vim.fs.relpath(root.get({ buf = buf }), path)
  local parts, ret, last = vim.split(relative or path, "/", { plain = true }), "", 0
  for i = 1, #parts - 1 do
    if i == 1 or i == #parts - 1 or i == #parts - same then
      ret, last = ret .. (i > last + 1 and "\u{2026}/" or "") .. parts[i] .. "/", i
    end
  end
  return ret
end

---@type table<integer, {tool:boolean, dir:string, brief:string, text:string}> `brief` where `dir` does not fit
local names = {}

local function name_of(win)
  local buf = api.nvim_win_get_buf(win)
  if names[buf] then
    return names[buf]
  end
  local tool, dir, brief, text = label(win, buf), "", nil, nil
  if not tool then
    local path = api.nvim_buf_get_name(buf)
    local rev, file = path:match("^gitsigns://.-//(:?[^:]+):(.+)$")
    if not rev then
      rev, file = path:match("^neogit://([^/]+)/(.+)$")
    end
    text = vim.fs.basename(file or path)
    if rev then
      dir = (rev == ":0" and "index" or #rev == 40 and rev:sub(1, 7) or rev) .. " "
    elseif vim.bo[buf].buftype == "help" then
      dir, text = "help ", text:gsub("%.txt$", "")
    elseif text ~= "" then
      local same = shared(buf, path)
      brief = folder(path, same)
      dir = path:find("^[%w-]+://") and brief or trail(buf, path, same)
    end
  end
  text = tool or text ~= "" and text or "Untitled"
  names[buf] = { tool = tool ~= nil, dir = dir, brief = brief or dir, text = text }
  return names[buf]
end

local shown ---@type integer?

--- The window the island is about: the tree and small floats do not take it from the file they were opened on.
local function window()
  local win = api.nvim_get_current_win()
  local buf = api.nvim_win_get_buf(win)
  local aside = vim.bo[buf].filetype == "weld_explorer"
    or vim.bo[buf].filetype == "weld_noice" -- these two carry their own name
    or api.nvim_win_get_config(win).relative ~= "" and vim.bo[buf].buftype ~= "terminal" and name_of(win).tool
  local here = shown
    and api.nvim_win_is_valid(shown)
    and api.nvim_win_get_tabpage(shown) == api.nvim_get_current_tabpage()
  if not aside then
    shown = win
  elseif not here or shown == win then
    local last = fn.win_getid(fn.winnr("#"))
    shown = last ~= 0 and last or win
  end
  return shown
end

-- Parts -------------------------------------------------------------------------------------------

local branches = {} ---@type table<string, string|false> cleared by the timer

local function branch(buf)
  local name = api.nvim_buf_get_name(buf)
  if name:find("^term://") then
    name = fn.expand(name:match("^term://(.-)//") or "")
  elseif name:find("^[%w-]+://") then
    return false
  end
  local path = name ~= "" and name or vim.uv.cwd() or "."
  if branches[path] == nil then
    local ok, result = pcall(require("weld.bridge").git_branch, path)
    branches[path] = ok and result and result:gsub("^(%x%x%x%x%x%x)%x%x$", "%1") or false -- a detached HEAD: six digits
  end
  return branches[path]
end

local counts = {} ---@type table<integer, table> diagnostics do not change the island while inserting

local function diagnostics(buf, mode)
  if mode ~= "insert" then
    counts[buf] = vim.diagnostic.count(buf)
  end
  return counts[buf] or {}
end

local function noice(name)
  local loaded = package.loaded["weld.noice"]
  return loaded and loaded.status[name]()
end

local function short(text, width)
  return api.nvim_strwidth(text) > width and fn.strcharpart(text, 0, math.max(width, 1) - 1) .. "\u{2026}" or text
end

---@param chunks string[][] text and the end of a group's name
local function measure(chunks, gap)
  local width = math.max(#chunks - 1, 0) * gap
  for _, chunk in ipairs(chunks) do
    width = width + api.nvim_strwidth(chunk[1])
  end
  return width
end

local function markup(chunks, gap)
  return table.concat(
    vim.tbl_map(function(chunk)
      return "%#WeldIsland" .. chunk[2] .. "#" .. chunk[1]:gsub("%%", "%%%%")
    end, chunks),
    PILL .. (" "):rep(gap)
  )
end

--- Names of the other tabs, from the island outwards, as many as fit.
local function tabs(from, to, step, room)
  local ret, all = {}, api.nvim_list_tabpages()
  for i = from, to, step do
    local text = short(name_of(api.nvim_tabpage_get_win(all[i])).text, TAB)
    local width = api.nvim_strwidth(text) + 3
    local fits = width <= (i == to and room or room - 4)
    if not fits then
      text, width = "\u{2026}", 4
    end
    if width > room then
      break
    end
    room = room - width
    text = ("%%%dT%s%%T"):format(api.nvim_tabpage_get_number(all[i]), text:gsub("%%", "%%%%"))
    table.insert(ret, step > 0 and #ret + 1 or 1, step > 0 and "   " .. text or text .. "   ")
    if not fits then
      break
    end
  end
  return table.concat(ret), room
end

local SPACE = 3 -- between the things at the right

--- On the git page the island names its rooms, and what there is to push and pull.
local function git_page(space)
  local home = package.loaded["weld.git.home"]
  local page = home and home.island()
  if not page then
    return
  end
  local left, right = {}, {}
  for i, name in ipairs(page.rooms) do
    local on = name == page.room
    left[#left + 1] = { (i > 1 and "   " or "") .. (on and "\u{25cf} " or ""), "normal" }
    left[#left + 1] = { name, on and "Name" or "Muted" }
  end
  right[1] = { "\u{f418} " .. short(page.branch, BRANCH), "Muted" }
  local track = (page.ahead > 0 and "\u{2191}" .. page.ahead or "") .. (page.behind > 0 and "\u{2193}" .. page.behind or "")
  if track ~= "" then
    right[2] = { track, "normal" }
  end
  if measure(left, 0) > space then -- only the one that is open
    left = { { "\u{25cf} ", "normal" }, { page.room, "Name" } }
  end
  return left, right
end

-- The bubble --------------------------------------------------------------------------------------

-- Where the terminal draws images the island is a bubble: its upper half is the tabline, the rest a float under it,
-- which lets what is around show through.
local bubble = {} ---@type {win?:integer, shown?:string, next?:table}

local function hang()
  local spec = bubble.next
  bubble.next = nil
  local win = bubble.win and api.nvim_win_is_valid(bubble.win) and bubble.win
  if win and (not spec or vim.o.showtabline == 0 or api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage()) then
    api.nvim_win_close(win, true)
    win, bubble.win = nil, nil
  end
  if not spec or vim.o.showtabline == 0 or (win and bubble.shown == spec.shown) then
    return
  end
  local config = { relative = "editor", row = 1, col = spec.col, width = spec.width, height = 2 }
  local buf = win and api.nvim_win_get_buf(win) or api.nvim_create_buf(false, true)
  if win then
    api.nvim_win_set_config(win, config)
  else
    vim.bo[buf].bufhidden = "wipe"
    config.style, config.focusable, config.zindex, config.noautocmd = "minimal", false, 30, true
    win = api.nvim_open_win(buf, false, config)
    bubble.win = win
    vim.w[win].weld_island = true
    api.nvim_set_option_value("winblend", 1, { win = win, scope = "local" })
  end
  local rest = "NormalFloat:WeldClear,WinBar:WeldClear,WinBarNC:WeldClear"
  api.nvim_set_option_value("winhighlight", rest, { win = win, scope = "local" })
  bubble.shown = spec.shown
  api.nvim_set_option_value("winbar", spec.bar, { win = win, scope = "local" })
  local ns = api.nvim_create_namespace("weld_island")
  api.nvim_buf_set_extmark(buf, ns, 0, 0, { id = 1, virt_text = spec.bottom, virt_text_pos = "overlay" })
end

--- Put the lower part under the tabline, or take it away; not from inside the tabline, which may not touch windows.
local function under(spec)
  local waiting = bubble.next ~= nil
  bubble.next = spec
  if not waiting then
    vim.schedule(hang)
  end
end

--- Column where a pill of `width` starts: the centre, or off it by what keeps it clear of the tree at the right.
local function start(width)
  local centre = math.floor((vim.o.columns - width) / 2)
  local clear = round.right() - width - 1
  return clear > 0 and math.min(centre, clear) or centre
end

-- What takes its place ----------------------------------------------------------------------------

local latest = WIDTH + 4 -- of the whole island
local guests = {} ---@type table<string, {width:integer, bottom:integer}>

local function guest(name, value)
  if not vim.deep_equal(guests[name], value) then
    guests[name] = value
    api.nvim__redraw({ tabline = true })
  end
end

--- The island comes back when the last one leaves.
function M.leave(name)
  guest(name, nil)
end

--- First row free of the prompts and notices that stand on the island, and of the picker's field over the whole screen.
function M.row(name)
  local row = 0
  for other, value in pairs(guests) do
    if other ~= name and other ~= "notice" then -- they make room for a prompt
      row = math.max(row, value.bottom)
    end
  end
  for _, win in ipairs(row == 0 and api.nvim_tabpage_list_wins(0) or {}) do
    local config = api.nvim_win_get_config(win)
    if config.relative ~= "" and config.row == 0 and config.width == vim.o.columns then
      if vim.bo[api.nvim_win_get_buf(win)].filetype == "weld_picker_box" then
        return 3
      end
    end
  end
  return row > 0 and row + 1 or 0
end

--- A float of one row with round ends where the island is, as the keys of its config. It is as wide as the island at
--- least, so that nothing jumps; the island stays away until `leave(name)`.
---@param width integer of the text; a cell of air at each side is not in it
---@param tone? string the group behind the text, when it is not the panel's
function M.pill(name, width, tone)
  local columns = vim.o.columns
  width = math.min(math.max(width + 4, latest), columns)
  local row = M.row(name)
  guest(name, row == 0 and { width = width, bottom = round.filled() and 3 or 1 } or nil)
  return vim.tbl_extend("error", round.around(width - 2, tone), {
    relative = "editor",
    style = "minimal",
    row = row,
    col = start(width),
    width = width - 2,
    height = 1,
  })
end

--- A rounded panel at the top centre, left of the tree, as the keys of its config, and the group for its text.
function M.panel(width, height, row)
  local columns = round.right()
  columns = columns < 50 and vim.o.columns or columns
  width = math.max(math.min(width, columns - 2), 4)
  local frame, tone = round.border(width)
  return vim.tbl_extend("error", frame, {
    relative = "editor",
    style = "minimal",
    row = row,
    col = math.min(math.floor((vim.o.columns - width - 2) / 2), columns - width - 2),
    width = width,
    height = height,
  }),
    tone
end

--- The same over the island, which stays away until `leave(name)`.
function M.cover(name, width, height)
  local row = M.row(name)
  guest(name, row == 0 and { width = vim.o.columns, bottom = height + 2 } or nil)
  return M.panel(width, height, row)
end

M.FIELD = "   \u{25cf} " -- what a field starts with
M.AIR = 3 -- cells between the text of a field and its end
M.SCROLL = fn.strdisplaywidth(M.FIELD) -- never the cursor under what stays in place

--- A field to type in, like the one of the picker, over the island; without a name it is only the shape.
function M.field(name, width)
  local config, tone
  if name then
    config, tone = M.cover(name, width, 1)
  else
    config, tone = M.panel(width, 1, 0)
  end
  return vim.tbl_extend("force", config, round.ends(config.width)), tone
end

--- Keep the dot and the air of a field in place while a text longer than it scrolls. 'sidescrolloff' has to be `M.SCROLL`.
function M.hold(buf, ns, width)
  for id, mark in ipairs({ { 0, M.FIELD, "WeldAccent" }, { width - M.AIR, (" "):rep(M.AIR) } }) do
    api.nvim_buf_set_extmark(buf, ns, 0, 0, {
      id = 1000 + id,
      virt_text = { { mark[2], mark[3] } },
      virt_text_win_col = mark[1],
      right_gravity = false,
    })
  end
end

-- A fold closed on the first line takes no air above it (diffs): its row, only the label of the fold, is painted
-- over instead. The columns of those windows, and no others: the panels beside them start on that row.
local function folded()
  local ret = {}
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local row, col = unpack(api.nvim_win_get_position(win))
    if api.nvim_win_get_config(win).relative == "" and row == 1 then
      if api.nvim_win_call(win, function() return fn.line("w0") == 1 and fn.foldclosed(1) == 1 end) then
        ret[#ret + 1] = { col, col + api.nvim_win_get_width(win) }
      end
    end
  end
  return ret
end

-- Chunks of the screen columns from..to: covered over the `spans`, clear elsewhere.
local function veil(spans, from, to)
  local ret = {}
  for col = from, to - 1 do
    local tone = "WeldClear"
    for _, span in ipairs(spans) do
      tone = col >= span[1] and col < span[2] and "WeldCover" or tone
    end
    if ret[#ret] and ret[#ret][2] == tone then
      ret[#ret][1] = ret[#ret][1] .. " "
    else
      ret[#ret + 1] = { " ", tone }
    end
  end
  return ret
end

--- Cells at the left and at the right of the top row above a tree at that side of the screen, the separator with them.
local function sidebars()
  local left, right = 0, 0
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if vim.bo[api.nvim_win_get_buf(win)].filetype == "weld_explorer" and vim.wo[win].winfixwidth then
      local row, col = unpack(api.nvim_win_get_position(win))
      local width = api.nvim_win_get_width(win)
      if row == 1 and width < vim.o.columns and api.nvim_win_get_config(win).relative == "" then
        if col == 0 then
          left = width + 1
        elseif col + width == vim.o.columns then
          right = width + 1
        end
      end
    end
  end
  return left, right
end

function M.render()
  local mode = MODES[api.nvim_get_mode().mode:sub(1, 1)] or "normal"
  local win = window()
  local buf = api.nvim_win_get_buf(win)
  local bo, name = vim.bo[buf], name_of(win)

  local left = { { "\u{25cf} ", mode }, { name.dir, "Muted" }, { name.text, "Name" } }
  local right = {}
  local head = branch(buf)
  if head then
    right[1] = { "\u{f418} " .. short(head, BRANCH), "Muted" }
  end
  local wanted = measure(left, 0) + AIR + measure(right, SPACE)
  if not name.tool then
    local digits = math.max(3, #tostring(api.nvim_buf_line_count(buf)))
    local position = ("%%%dd:%%-2d"):format(digits):format(fn.line(".", win), fn.charcol(".", win))
    wanted = wanted + SPACE + digits + 3
    right[#right + 1] = { position, "Muted" }
  end
  local room = vim.o.columns - 4
  local function abridge()
    wanted = wanted - api.nvim_strwidth(left[2][1]) + api.nvim_strwidth(name.brief)
    left[2][1] = name.brief
  end
  if wanted > math.min(room, round.right() - 6) then -- it would run into the tree
    abridge()
  end

  local function add(text, group)
    left[#left + 1] = { " " .. text, group }
  end
  if bo.modified and not name.tool then
    add("\u{2022}", "Warn")
  end
  if bo.readonly and bo.buftype == "" and not name.tool then
    add("\u{f033e}", "Muted")
  end
  local count = diagnostics(buf, mode)
  for severity, spec in ipairs({ { " \u{f057} ", "Error" }, { " \u{f071} ", "Warn" } }) do
    if (count[severity] or 0) > 0 then
      add(spec[1] .. count[severity], spec[2])
    end
  end
  local recording = noice("mode")
  if recording then
    add(" " .. recording, "Error")
  end
  if package.loaded["weld.profiler"] and package.loaded["weld.profiler"].is_enabled() then
    add(" profiler", "Error")
  end
  local copilot = package.loaded["weld.copilot"] and package.loaded["weld.copilot"].status(buf)
  if copilot then
    local tone = copilot == "error" and "Error" or copilot == "pending" and "Warn" or "Special"
    table.insert(right, 1, { "\u{f4b8}", tone })
  end
  local keys = noice("command")
  if keys then
    table.insert(right, 1, { keys, "" })
  end

  local rooms, about = git_page(room)
  if rooms then
    left, right = rooms, about
    if keys then
      table.insert(right, { keys, "" })
    end
    wanted = measure(left, 0) + 2 * SPACE + measure(right, SPACE)
  end
  while right[1] and measure(left, 0) + SPACE + measure(right, SPACE) > room do
    table.remove(right, 1)
  end
  if not rooms then
    if measure(left, 0) > room then
      abridge()
    end
    left[3][1] = short(name.text, room - measure(left, 0) + api.nvim_strwidth(name.text))
  end
  local used = measure(left, 0) + measure(right, SPACE)
  local width = math.min(room, math.max(WIDTH, wanted, used + (right[1] and SPACE or 0)))
  latest = width + 4
  local island = table.concat({
    "%#WeldPanelEdge#" .. round.LEFT .. PILL .. " ",
    markup(left, 0),
    PILL .. (" "):rep(width - used),
    markup(right, SPACE),
    PILL .. " %#WeldPanelEdge#" .. round.RIGHT,
  })

  local away = 0
  for _, value in pairs(guests) do
    away = math.max(away, value.width)
  end
  if away > 0 then
    width, island = away - 4, PAGE .. (" "):rep(away)
  end
  local head_room, tail_room = sidebars()
  local before = start(width + 4)
  if away < vim.o.columns then -- a prompt that takes the whole row leaves it blank
    head_room = math.min(head_room, before)
    tail_room = math.min(tail_room, vim.o.columns - before - width - 4)
  end
  --- The top row, with the trees reaching it.
  local function whole(row)
    local head = head_room > 0 and "%#WeldPanel#" .. (" "):rep(head_room - 1) .. PAGE .. " " or ""
    return head .. row .. (tail_room > 0 and "%= %#WeldPanel#" .. (" "):rep(tail_room - 1) or "")
  end
  if away >= vim.o.columns then
    under(nil)
    return whole(PAGE)
  end
  local number = api.nvim_tabpage_get_number(0)
  local last = #api.nvim_list_tabpages()
  -- the git page has its own names in the island: those of the other tabs would crowd it
  local others, free = tabs(rooms and 0 or number - 1, 1, -1, before - head_room)
  local after = tabs(number + 1, rooms and number or last, 1, room - width - before - tail_room)
  local line = PAGE .. (" "):rep(free) .. others .. island .. PAGE .. after
  local tall = away == 0 and round.tall(width + 4, "WeldPanel")
  if not tall then
    if bubble.win or bubble.next then
      under(nil)
    end
    return whole(line)
  end
  local function chunk(part)
    return "%#" .. part[2] .. "#" .. part[1]
  end
  local bar = line:gsub(vim.pesc("%#WeldPanelEdge#" .. round.LEFT), function()
    return chunk(tall.left)
  end):gsub(vim.pesc("%#WeldPanelEdge#" .. round.RIGHT), function()
    return chunk(tall.right)
  end)
  -- as narrow as it can be: what is under a float does not always look the same through it
  local col, span, bottom = head_room, vim.o.columns - head_room - tail_room, tall.bottom
  local cover = folded()
  if others == "" and after == "" and #cover == 0 then
    col, span = before, width + 4
    bar = bar:sub(#PAGE + free + 1)
  else
    bottom = vim.list_extend(vim.list_extend(veil(cover, col, before), tall.bottom), veil(cover, before + width + 4, col + span))
  end
  local shown = bar .. before .. " " .. col .. " " .. span .. tall.bottom[1][2] .. vim.inspect(cover)
  under({ bar = bar, bottom = bottom, col = col, width = span, shown = shown })
  return whole(PAGE .. (" "):rep(before - head_room) .. table.concat(vim.tbl_map(chunk, tall.top)) .. PAGE)
end

-- Air ---------------------------------------------------------------------------------------------

local ns_air = api.nvim_create_namespace("weld_island_air")

--- The half of the bubble that goes past the window bar takes the first row of the text: at the top of a file a blank
--- line goes there, and scrolled text passes under it.
local function lower(win, buf)
  api.nvim_buf_set_extmark(buf, ns_air, 0, 0, { id = 1, virt_lines = { { { "" } } }, virt_lines_above = true })
  api.nvim_win_call(win, function()
    local view = fn.winsaveview()
    local fill = view.topline == 1 and api.nvim_win_text_height(win, { start_row = 0, end_row = 0 }).fill or 0
    if view.topfill < fill then -- diff filler counts too: side by side they stay level
      fn.winrestview({ topfill = fill })
    end
  end)
end

--- A blank window bar on the windows of text under the island, and on what has to stay level with them. Someone
--- else's window bar is left alone.
function M.air()
  if vim.o.showtabline == 0 and bubble.win then
    under(nil)
  end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if api.nvim_win_get_config(win).relative == "" then
      local wo, buf = vim.wo[win], api.nvim_win_get_buf(win)
      local buftype = vim.bo[buf].buftype
      local text = buftype == "" or buftype == "help" or wo.diff or wo.scrollbind
        or vim.bo[buf].filetype == "weld_explorer" and not wo.winfixwidth -- in the place of a file
      local top = vim.o.showtabline > 0 and api.nvim_win_get_position(win)[1] == 1
      local wants = text and top
      local from, to = wants and "" or M.AIR_BAR, wants and M.AIR_BAR or ""
      if wo.winbar == from then
        pcall(api.nvim_set_option_value, "winbar", to, { win = win, scope = "local" }) -- no room in a tiny one
      end
      -- not a panel beside the code: its top end is its window bar, and a blank line would cut it off the rest
      local sheet = ((package.loaded["weld.git.look"] or {}).sheets or {})[buf]
      local side = sheet and not sheet.page
      if top and round.filled() and (text or vim.bo[buf].filetype:find("^WeldGit") and not side) then
        lower(win, buf)
      end
    end
  end
end

function M.setup()
  local group = api.nvim_create_augroup("WeldStatusline", { clear = true })
  local function on(events, callback)
    api.nvim_create_autocmd(events, { group = group, callback = callback })
  end
  local redraw = vim.schedule_wrap(function()
    vim.cmd.redrawtabline()
  end)
  on("ColorScheme", define)
  define()
  on({ "BufEnter", "BufFilePost", "BufReadPost", "BufUnload", "DirChanged", "FileType", "TermOpen" }, function()
    names = {}
    redraw()
  end)
  api.nvim_create_autocmd("User", { group = group, pattern = "WeldRound", callback = redraw })
  on({ "ModeChanged", "DiagnosticChanged", "BufModifiedSet", "WinResized" }, redraw)
  local breathe = vim.schedule_wrap(M.air)
  api.nvim_create_autocmd("User", { group = group, pattern = "WeldRound", callback = breathe })
  on({ "WinScrolled", "CursorMoved", "WinNew", "WinEnter", "WinClosed", "WinResized", "VimResized", "TabEnter", "BufWinEnter", "TermOpen" }, breathe)
  api.nvim_create_autocmd("OptionSet", { group = group, pattern = { "showtabline", "diff", "scrollbind" }, callback = breathe })
  breathe()
  on({ "CursorMoved", "CursorMovedI" }, function()
    vim.o.tabline = vim.o.tabline -- with the next redraw instead of one of its own
  end)
  on("BufWipeout", function(ev)
    counts[ev.buf] = nil
  end)
  api.nvim_create_autocmd("UIEnter", {
    group = group,
    once = true,
    callback = function()
      -- branches switched outside
      vim.uv.new_timer():start(1000, 1000, function()
        branches = {}
        redraw()
      end)
    end,
  })
  vim.g.qf_disable_statusline = true
  vim.o.laststatus = 0
  vim.o.statusline = "%#WinSeparator#%{repeat('─',winwidth(0))}" -- only between stacked splits
  vim.o.showtabline = 2
  vim.o.tabline = "%!v:lua.require('weld.statusline').render()"
end

return M
