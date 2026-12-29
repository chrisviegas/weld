-- The bar at the bottom of the screen: the sections of LazyVim's lualine, in its order, on the flat tone of the tree.
-- A dot and the name of the mode in the mode's color, the branch, the file; at the right the position and the clock.
local M = {}
local api, fn = vim.api, vim.fn
local round = require("weld.round")

local BRANCH, TAB = 32, 24 -- longest names
local GAP = "   " -- between two things

local MODES = { -- by the first letters; the second name is that of the lualine themes
  n = { "NORMAL", "normal" },
  no = { "O-PENDING", "normal" },
  v = { "VISUAL", "visual" },
  V = { "V-LINE", "visual" },
  ["\22"] = { "V-BLOCK", "visual" },
  s = { "SELECT", "visual" },
  S = { "S-LINE", "visual" },
  ["\19"] = { "S-BLOCK", "visual" },
  i = { "INSERT", "insert" },
  R = { "REPLACE", "replace" },
  Rv = { "V-REPLACE", "replace" },
  c = { "COMMAND", "command" },
  cv = { "EX", "command" },
  r = { "REPLACE", "replace" },
  rm = { "MORE", "command" },
  ["r?"] = { "CONFIRM", "command" },
  ["!"] = { "SHELL", "normal" },
  t = { "TERMINAL", "terminal" },
}

-- Highlights --------------------------------------------------------------------------------------

local icon_groups = {} ---@type table<string, string> group of an icon -> the same on the bar

--- First color that one of the groups has.
local function color_of(...)
  for _, name in ipairs({ ... }) do
    local color = api.nvim_get_hl(0, { name = name, link = false }).fg
    if color then
      return color
    end
  end
end

local function define()
  icon_groups = {}
  local c = round.colors()
  local theme = require("weld.theme.lualine")()
  local special = color_of("Special")
  if not special or round.contrast(special, c.panel) < 2 then
    special = c.accent
  end
  local groups = {
    [""] = { fg = c.text },
    Name = { fg = c.text, bold = true },
    Muted = { fg = c.muted },
    Special = { fg = special },
    Error = { fg = c.error },
    Warn = { fg = c.warn },
    Info = { fg = color_of("DiagnosticInfo") or c.muted },
    Hint = { fg = color_of("DiagnosticHint") or c.muted },
    Command = { fg = color_of("Statement") or c.text },
    Recording = { fg = color_of("Constant") or c.text },
    Added = { fg = color_of("GitSignsAdd", "Added") or c.muted },
    Changed = { fg = color_of("GitSignsChange", "Changed") or c.muted },
    Removed = { fg = color_of("GitSignsDelete", "Removed") or c.muted },
  }
  for _, mode in ipairs({ "normal", "visual", "insert", "replace", "command", "terminal" }) do
    local a = (theme[mode] or theme.normal).a
    local color = type(a) == "table" and a.bg or -1
    color = type(color) == "string" and api.nvim_get_color_by_name(color) or color
    if color < 0 or round.contrast(color, c.panel) < 2 then
      color = c.accent -- it has to be read
    end
    groups[mode] = { fg = color, bold = true }
  end
  for name, spec in pairs(groups) do
    spec.bg = c.panel
    api.nvim_set_hl(0, "WeldBar" .. name, spec)
  end
  local line = color_of("WinSeparator")
  if not line or round.contrast(line, c.bg) < 1.1 then
    line = c.faint
  end
  api.nvim_set_hl(0, "WinSeparator", { fg = line }) -- a line, not a bar
  for _, name in ipairs({ "StatusLine", "StatusLineNC", "StatusLineTerm", "StatusLineTermNC", "WinBar", "WinBarNC", "TabLineFill" }) do
    api.nvim_set_hl(0, name, {}) -- the bar has its own groups, and window bars the tone of their window
  end
end

--- Markup that starts the color of an icon on the tone of the bar.
local function icon_group(name)
  if not icon_groups[name] then
    icon_groups[name] = "WeldBarIcon" .. vim.tbl_count(icon_groups)
    local bg = api.nvim_get_hl(0, { name = "WeldBar" }).bg
    api.nvim_set_hl(0, icon_groups[name], { fg = color_of(name, "WeldBar"), bg = bg })
  end
  return "%#" .. icon_groups[name] .. "#"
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

---@type table<integer, {tool:boolean, dir:string, text:string}>
local names = {}

local function name_of(win)
  local buf = api.nvim_win_get_buf(win)
  if names[buf] then
    return names[buf]
  end
  local tool, dir, text = label(win, buf), "", nil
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
      dir = path:find("^[%w-]+://") and "" or trail(buf, path, shared(buf, path))
    end
  end
  text = tool or text ~= "" and text or "Untitled"
  names[buf] = { tool = tool ~= nil, dir = dir, text = text }
  return names[buf]
end

local shown ---@type integer?

--- The window the bar is about: small floats do not take it from the file they were opened on.
local function window()
  local win = api.nvim_get_current_win()
  local buf = api.nvim_win_get_buf(win)
  local aside = vim.bo[buf].filetype == "weld_noice" -- it carries its own name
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

local counts = {} ---@type table<integer, table> diagnostics do not change the bar while inserting

local function diagnostics(buf, mode)
  if mode ~= "insert" then
    counts[buf] = vim.diagnostic.count(buf)
  end
  return counts[buf] or {}
end

--- Name of the project, only when it is not the working directory.
local function project(buf)
  local root, cwd = require("weld.root").get({ buf = buf }), vim.fs.normalize(vim.uv.cwd() or ".")
  return root ~= cwd and vim.fs.basename(root) or nil
end

local function noice(name)
  local loaded = package.loaded["weld.noice"]
  return loaded and loaded.status[name]()
end

local function short(text, width)
  return api.nvim_strwidth(text) > width and fn.strcharpart(text, 0, math.max(width, 1) - 1) .. "\u{2026}" or text
end

--- Text as markup, in the group of the bar called `group`.
local function part(text, group)
  return "%#WeldBar" .. (group or "") .. "#" .. text:gsub("%%", "%%%%")
end

--- { icon, count, group } of those that count something, as one part.
local function tally(specs)
  local ret = {}
  for _, spec in ipairs(specs) do
    if (spec[2] or 0) > 0 then
      ret[#ret + 1] = part(spec[1] .. " " .. spec[2], spec[3])
    end
  end
  return ret[1] and table.concat(ret, " ") or nil
end

--- The symbols the cursor is in, when a server knows them.
local function symbols()
  local trouble = package.loaded["weld.trouble"]
  if not trouble or vim.g.trouble_lualine == false or vim.b.trouble_lualine == false then
    return
  end
  local ok, text = pcall(trouble.statusline, "WeldBar")
  return ok and text ~= "" and text or nil
end

local function branch_part(text)
  return part("\u{f418} " .. short(text, BRANCH), "Muted")
end

--- On the git page the bar names its rooms, and what there is to push and pull.
local function git_page(add)
  local home = package.loaded["weld.git.home"]
  local page = home and home.bar()
  if not page then
    return false
  end
  local track = (page.ahead > 0 and " \u{2191}" .. page.ahead or "") .. (page.behind > 0 and " \u{2193}" .. page.behind or "")
  add(branch_part(page.branch) .. part(track, "normal"))
  for _, name in ipairs(page.rooms) do
    add(part(name, name == page.room and "Name" or "Muted"))
  end
  return true
end

local function file(add, win, buf, mode)
  local bo, name = vim.bo[buf], name_of(win)
  local head = branch(buf)
  if head then
    add(branch_part(head))
  end
  local root = not name.tool and project(buf)
  if root then
    add(part("\u{f126d}  " .. root, "Special"))
  end
  local count = diagnostics(buf, mode)
  add(tally({
    { "\u{f057}", count[1], "Error" },
    { "\u{f071}", count[2], "Warn" },
    { "\u{f05a}", count[3], "Info" },
    { "\u{f0eb}", count[4], "Hint" },
  }))
  local text = part(name.dir, "Muted") .. part(name.text, "Name")
  if not name.tool then
    if bo.filetype ~= "" and bo.buftype == "" then
      local icon, group = require("weld.icons").file(api.nvim_buf_get_name(buf), bo.filetype)
      text = icon_group(group or "WeldBar") .. icon .. " " .. text
    end
    if bo.modified then
      text = text .. part(" \u{2022}", "Warn")
    end
    if bo.readonly and bo.buftype == "" then
      text = text .. part(" \u{f033e}", "Muted")
    end
  end
  add("%<" .. text)
  return not name.tool and symbols() or nil
end

--- Cells that the parts take, with what is between them.
local function measure(...)
  local text = table.concat(vim.iter({ ... }):flatten():totable(), GAP)
  return api.nvim_strwidth((text:gsub("%%#.-#", ""):gsub("%%<", ""):gsub("%%%%", "%%")))
end

function M.render()
  local code = api.nvim_get_mode().mode
  local label, mode = unpack(MODES[code] or MODES[code:sub(1, 2)] or MODES[code:sub(1, 1)] or MODES.n)
  local win = window()
  local buf = api.nvim_win_get_buf(win)
  local filetype = vim.bo[buf].filetype
  if filetype == "weld_dashboard" then
    return ""
  elseif filetype == "weld_explorer" then
    return part("   \u{25cf} ", mode) .. part(fn.fnamemodify(fn.getcwd(), ":~"), "Name") .. part("")
  end

  local left, right = {}, {}
  local function adder(list)
    return function(text)
      list[#list + 1] = text -- nothing when nil
    end
  end
  local add = adder(left)
  add(part("   \u{25cf} " .. label, mode))
  local page = git_page(add)
  local inside = not page and file(add, win, buf, mode) or nil

  add = adder(right)
  if package.loaded["weld.profiler"] and package.loaded["weld.profiler"].is_enabled() then
    add(part("\u{f0238} profiler", "Error"))
  end
  local copilot = package.loaded["weld.copilot"] and package.loaded["weld.copilot"].status(buf)
  if copilot then
    add(part("\u{f4b8}", copilot == "error" and "Error" or copilot == "pending" and "Warn" or "Special"))
  end
  local keys, recording = noice("command"), noice("mode")
  if keys then
    add(part(keys, "Command"))
  end
  if recording then
    add(part(recording, "Recording"))
  end
  if not page then
    local hunks = vim.b[buf].gitsigns_status_dict or {}
    add(tally({
      { "\u{f0fe}", hunks.added, "Added" },
      { "\u{f14b}", hunks.changed, "Changed" },
      { "\u{f146}", hunks.removed, "Removed" },
    }))
    local line, last = fn.line(".", win), api.nvim_buf_line_count(buf)
    local progress = line == 1 and "Top" or line == last and "Bot" or ("%2d%%"):format(line / last * 100)
    add(part(("%s %3d:%-2d"):format(progress, line, fn.charcol(".", win)), "Muted"))
  end
  add(part(os.date("\u{f43a} %H:%M   "), "Muted"))
  -- The name of the file matters more than these two.
  if inside and measure(left, inside, right) <= vim.o.columns then
    left[#left + 1] = inside
  end
  if measure(left, right) > vim.o.columns then
    right[#right] = nil
    right[#right] = right[#right] and right[#right] .. part(GAP)
  end

  local gap = part(GAP)
  return table.concat(left, gap) .. gap .. "%=" .. table.concat(right, gap)
end

--- The tabs, on a row that is there only when there is more than one.
function M.tabs()
  local ret, current = {}, api.nvim_get_current_tabpage()
  for i, tab in ipairs(api.nvim_list_tabpages()) do
    local win = tab == current and window() or api.nvim_tabpage_get_win(tab)
    local changed = vim.iter(api.nvim_tabpage_list_wins(tab)):any(function(other)
      local bo = vim.bo[api.nvim_win_get_buf(other)]
      return bo.modified and bo.buftype == ""
    end)
    local text = short(name_of(win).text, TAB):gsub("%%", "%%%%")
    local group = tab == current and "WeldBarName" or "WeldMuted"
    ret[i] = ("%%#%s#%%%dT  %s%s  "):format(group, i, text, changed and " \u{2022}" or "")
  end
  return table.concat(ret) .. "%#TabLineFill#%T%=%#WeldMuted#%999X \u{f00d} %X"
end

function M.setup()
  local group = api.nvim_create_augroup("WeldStatusline", { clear = true })
  local function on(events, callback)
    api.nvim_create_autocmd(events, { group = group, callback = callback })
  end
  local redraw = vim.schedule_wrap(function()
    api.nvim__redraw({ statusline = true, tabline = true })
  end)
  on("ColorScheme", define)
  define()
  on({ "BufEnter", "BufFilePost", "BufReadPost", "BufUnload", "DirChanged", "FileType", "TermOpen" }, function()
    names = {}
    redraw()
  end)
  on({ "ModeChanged", "DiagnosticChanged", "BufModifiedSet", "WinEnter", "LspAttach", "LspDetach" }, redraw)
  on("User", function(ev)
    if ev.match:find("^GitSigns") then
      redraw()
    end
  end)
  on("BufWipeout", function(ev)
    counts[ev.buf] = nil
  end)
  api.nvim_create_autocmd("UIEnter", {
    group = group,
    once = true,
    callback = function()
      -- the clock, and branches switched outside
      vim.uv.new_timer():start(1000, 1000, function()
        branches = {}
        redraw()
      end)
    end,
  })
  vim.g.qf_disable_statusline = true
  vim.o.laststatus = 3
  vim.o.statusline = "%!v:lua.require('weld.statusline').render()"
  vim.o.tabline = "%!v:lua.require('weld.statusline').tabs()"
end

return M
