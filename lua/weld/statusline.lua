-- LazyVim's lualine: same sections, icons, separators and per-mode colours, from the same lualine theme.
local M = {}
local api, fn = vim.api, vim.fn

local MODES = {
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

local LEFT, RIGHT = "\u{e0b0}", "\u{e0b2}"
local THIN_LEFT, THIN_RIGHT = "\u{e0b1}", "\u{e0b3}"

local DIAGNOSTICS = {
  { "Error", "\u{f057} " },
  { "Warn", "\u{f071} " },
  { "Info", "\u{f05a} " },
  { "Hint", "\u{f0eb} " },
}
local DIFF =
  { { "Add", "\u{f0fe} ", "added" }, { "Change", "\u{f14b} ", "changed" }, { "Delete", "\u{f146} ", "removed" } }

local function escape(text)
  return (text:gsub("%%", "%%%%"))
end

-- Highlights --------------------------------------------------------------------------------------

-- The first group with a color, as lualine picks them, or the fallback.
local SOURCES = {
  Error = { "DiagnosticError", "DiffDelete", fallback = 0xe32636 },
  Warn = { "DiagnosticWarn", "DiffText", fallback = 0xffa500 },
  Info = { "DiagnosticInfo", "Normal", fallback = 0xffffff },
  Hint = { "DiagnosticHint", "DiffChange", fallback = 0x273faf },
  Add = { "GitSignsAdd", "diffAdded", "DiffAdd", fallback = 0x90ee90 },
  Change = { "GitSignsChange", "diffChanged", "DiffChange", fallback = 0xf0e130 },
  Delete = { "GitSignsDelete", "diffRemoved", "DiffDelete", fallback = 0xff0038 },
  Root = { "Special" },
  Command = { "Statement" },
  Recording = { "Constant" },
  Modified = { "MatchParen", style = true },
  Filename = { "Bold", style = true },
}

-- Sections past the middle take the colors of their mirror image.
local MIRROR = { x = "c", y = "b", z = "a" }

local theme ---@type table? the lualine theme
local defined = {} ---@type table<string, true>
local mode = "normal"

local function number(color)
  local value = type(color) == "string" and api.nvim_get_color_by_name(color) or color
  return value ~= -1 and value or nil
end

--- Colors of a section in the current mode.
local function colors(section)
  theme = theme or require("weld.theme.lualine")()
  local active, normal, mirror = theme[mode] or {}, theme.normal, MIRROR[section]
  local spec = active[section] or active[mirror] or normal[section] or normal[mirror] or {}
  if type(spec) == "string" then
    return api.nvim_get_hl(0, { name = spec, link = false })
  end
  return { fg = number(spec.fg), bg = number(spec.bg), bold = (spec.gui or ""):find("bold") ~= nil }
end

--- Statusline markup that starts a highlight: the section's own, or one of SOURCES (or a group) on its background.
local function hl(section, name)
  local group = "WeldStatus" .. section .. mode .. (name or "")
  if not defined[group] then
    defined[group] = true
    local spec = colors(section)
    if name then
      local source = SOURCES[name] or { name }
      spec.fg, spec.bold = source.fallback or spec.fg, nil
      for _, from in ipairs(source) do
        local found = api.nvim_get_hl(0, { name = from, link = false })
        local fg = found[found.reverse and "bg" or "fg"] or found.sp
        if source.style then
          spec.bold, spec.italic = found.bold, found.italic
        end
        if fg then
          spec.fg = fg
          break
        end
      end
    end
    api.nvim_set_hl(0, group, spec)
  end
  return "%#" .. group .. "#"
end

--- A section separator, drawn in the colors of the sections it joins; nothing when their backgrounds are the same.
local function edge(from, to, char)
  local group = "WeldStatus" .. from .. mode .. "To" .. to
  local fg, bg = colors(from).bg, colors(to).bg
  if fg == bg then
    return ""
  end
  if not defined[group] then
    defined[group] = true
    api.nvim_set_hl(0, group, { fg = fg, bg = bg })
  end
  return "%#" .. group .. "#" .. char
end

-- Sections ----------------------------------------------------------------------------------------

---@class weld.StatusComponent
---@field text string statusline markup, without padding
---@field hl? string starts in this highlight
---@field sep? false no separator after it

local branches = {} ---@type table<string, string|false> cleared by the timer

local function branch()
  local name = api.nvim_buf_get_name(0)
  if name:find("^term://") then
    name = vim.fn.expand(name:match("^term://(.-)//") or "")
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

--- On the git page: the branch with what there is to push and pull, and the room.
local function git_page()
  local home = package.loaded["weld.git.home"]
  local page = home and home.bar and home.bar()
  if page then
    local track = (page.ahead > 0 and " \u{2191}" .. page.ahead or "") .. (page.behind > 0 and " \u{2193}" .. page.behind or "")
    return page.branch .. track, { text = escape(page.room), hl = "Filename" }
  end
end

--- Name of the project, only when it is not the current directory.
local function root_dir()
  local root, cwd = require("weld.root").get(), vim.fs.normalize(vim.uv.cwd() or ".")
  if root ~= cwd then
    return { text = "\u{f126d}  " .. escape(vim.fs.basename(root)), hl = "Root" }
  end
end

local counts = {} ---@type table<integer, table> diagnostics do not change the bar while inserting

local function diagnostics()
  local buf = api.nvim_get_current_buf()
  if api.nvim_get_mode().mode:sub(1, 1) ~= "i" then
    counts[buf] = vim.diagnostic.count(buf)
  end
  local parts = {}
  for severity, spec in ipairs(DIAGNOSTICS) do
    local count = counts[buf] and counts[buf][severity] or 0
    if count > 0 then
      parts[#parts + 1] = hl("c", spec[1]) .. spec[2] .. count
    end
  end
  return #parts > 0 and { text = table.concat(parts, " ") } or nil
end

local function file_icon()
  if vim.bo.filetype == "" then
    return
  end
  local icon, group, is_default = require("weld.icons").file(api.nvim_buf_get_name(0), vim.bo.filetype)
  if is_default then
    return { text = "\u{e612} ", sep = false }
  end
  return { text = icon .. " ", hl = group, sep = false }
end

local function pretty_path()
  local path = fn.expand("%:p")
  if path == "" then
    return
  end
  path = vim.fs.normalize(path)
  for _, base in ipairs({ vim.uv.cwd() or ".", require("weld.root").get() }) do
    base = vim.fs.normalize(base)
    if path:find(base, 1, true) == 1 then
      path = path:sub(#base + 2)
      break
    end
  end
  local parts = vim.split(path, "/", { plain = true })
  if #parts > 3 then
    parts = { parts[1], "\u{2026}", parts[#parts - 1], parts[#parts] }
  end
  local text = escape(table.concat(parts, "/", 1, #parts - 1))
  text = text .. (#parts > 1 and "/" or "")
  local name = escape(parts[#parts])
  text = text .. (vim.bo.modified and hl("c", "Modified") or hl("c", "Filename")) .. name .. hl("c")
  if vim.bo.readonly then
    text = text .. hl("c", "Modified") .. " \u{f033e} " .. hl("c")
  end
  return { text = text }
end

local function symbols()
  if vim.g.trouble_lualine == false or vim.b.trouble_lualine == false then
    return
  end
  local current = mode
  mode = "normal" -- the only background LazyVim gives them
  hl("c")
  mode = current
  local trouble = package.loaded["weld.trouble"]
  local ok, text = pcall(trouble and trouble.statusline or function() end, "WeldStatuscnormal")
  return ok and text and text ~= "" and { text = text } or nil
end

local function copilot()
  local status = package.loaded["weld.copilot"] and package.loaded["weld.copilot"].status()
  return status and { text = "\u{f4b8} ", hl = ({ error = "Error", pending = "Warn" })[status] or "Root" } or nil
end

local function profiler()
  local running = package.loaded["weld.profiler"] and package.loaded["weld.profiler"].is_enabled()
  return running and { text = "\u{f0238} profiler", hl = "Error" } or nil
end

local function noice(name, group)
  local loaded = package.loaded["weld.noice"]
  local text = loaded and loaded.status[name]()
  return text and { text = escape(text), hl = group } or nil
end

local function diff()
  local parts, status = {}, vim.b.gitsigns_status_dict or {}
  for _, spec in ipairs(DIFF) do
    if (status[spec[3]] or 0) > 0 then
      parts[#parts + 1] = hl("x", spec[1]) .. spec[2] .. status[spec[3]]
    end
  end
  return #parts > 0 and { text = table.concat(parts, " ") } or nil
end

---@param name string
---@param components table<integer, weld.StatusComponent> may have holes
local function section(name, components, count, separator)
  local out, last = {}, nil
  for i = 1, count do
    local component = components[i]
    if component then
      if last and last.sep ~= false then
        out[#out + 1] = hl(name) .. separator
      end
      out[#out + 1] = hl(name, component.hl) .. " " .. component.text .. (component.sep == false and "" or " ")
      last = component
    end
  end
  return table.concat(out)
end

function M.render()
  local code = api.nvim_get_mode().mode
  local label
  label, mode = unpack(MODES[code] or MODES[code:sub(1, 2)] or MODES[code:sub(1, 1)] or MODES.n)
  if vim.bo.filetype == "weld_explorer" then
    local cwd = escape(fn.fnamemodify(fn.getcwd(), ":~"))
    return hl("a") .. " " .. cwd .. " " .. edge("a", "c", LEFT) .. hl("c")
  end

  local head, room = git_page()
  head = head or branch()
  local left = head and edge("a", "b", LEFT) .. hl("b") .. " \u{e0a0} " .. escape(head) .. " " .. edge("b", "c", LEFT)
    or edge("a", "c", LEFT)
  local line, last = fn.line("."), fn.line("$")
  local progress = line == 1 and "Top" or line == last and "Bot" or ("%2d%%%%"):format(line / last * 100)

  return table.concat({
    hl("a") .. " " .. label .. " ",
    left .. "%<",
    section("c", room and { room } or { root_dir(), diagnostics(), file_icon(), pretty_path(), symbols() }, 5, THIN_LEFT),
    hl("c") .. "%=",
    section("x", {
      profiler(),
      copilot(),
      noice("command", "Command"),
      noice("mode", "Recording"),
      diff(),
    }, 5, THIN_RIGHT),
    edge("y", "x", RIGHT) .. hl("y"),
    (" %s %3d:%-2d "):format(progress, line, fn.charcol(".")),
    edge("z", "y", RIGHT) .. hl("z"),
    os.date(" \u{f43a} %H:%M "),
  })
end

function M.setup()
  local group = api.nvim_create_augroup("WeldStatusline", { clear = true })
  local function on(events, callback)
    api.nvim_create_autocmd(events, { group = group, callback = callback })
  end
  on("ColorScheme", function()
    theme, defined = nil, {}
  end)
  local redraw = vim.schedule_wrap(function()
    api.nvim__redraw({ statusline = true })
  end)
  on({ "ModeChanged", "LspAttach", "LspDetach", "DiagnosticChanged", "DirChanged", "FileType" }, redraw)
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
end

return M
