-- LazyVim's lualine: same sections, icons, separators and per-mode colours, on the Omarchy palette.
local M = {}
local api, fn = vim.api, vim.fn

local MODES = {
  n = { "NORMAL", "Normal" },
  no = { "O-PENDING", "Normal" },
  v = { "VISUAL", "Visual" },
  V = { "V-LINE", "Visual" },
  ["\22"] = { "V-BLOCK", "Visual" },
  s = { "SELECT", "Visual" },
  S = { "S-LINE", "Visual" },
  ["\19"] = { "S-BLOCK", "Visual" },
  i = { "INSERT", "Insert" },
  R = { "REPLACE", "Replace" },
  Rv = { "V-REPLACE", "Replace" },
  c = { "COMMAND", "Command" },
  cv = { "EX", "Command" },
  r = { "REPLACE", "Replace" },
  rm = { "MORE", "Command" },
  ["r?"] = { "CONFIRM", "Command" },
  ["!"] = { "SHELL", "Normal" },
  t = { "TERMINAL", "Normal" },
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

local function hl(name)
  return "%#WeldStatus" .. name .. "#"
end

function M.refresh_highlights()
  local function get(name)
    return api.nvim_get_hl(0, { name = name, link = false })
  end
  local ok, theme = pcall(require, "weld.theme")
  local palette = ok and theme.palette() or {}
  local function color(name, group)
    return palette[name] and tonumber(palette[name]:sub(2), 16) or get(group).fg
  end
  local bar = get("StatusLine")
  local fg = color("foreground", "Normal") or bar.fg or 0xffffff
  local bg = palette.background and tonumber(palette.background:sub(2), 16) or get("Normal").bg or bar.bg or 0
  local function darker(factor)
    local function channel(shift)
      return bit.lshift(math.floor(bit.band(bit.rshift(bg, shift), 0xff) * factor), shift)
    end
    return channel(16) + channel(8) + channel(0)
  end
  local dark = darker(vim.o.background == "light" and 0.94 or 0.75)
  local pill = vim.o.background == "light" and bg or darker(0.5)

  local function define(name, spec)
    api.nvim_set_hl(0, "WeldStatus" .. name, spec)
  end
  define("Bg", { fg = fg, bg = bg })
  define("B2C", { fg = dark, bg = bg })
  for mode, accent in pairs({
    Normal = color("color3", "DiagnosticWarn"),
    Insert = color("color2", "String"),
    Command = color("color3", "DiagnosticWarn"),
    Visual = color("color13", "Statement"),
    Replace = color("color9", "DiagnosticError"),
  }) do
    define("Mode" .. mode, { fg = pill, bg = accent, bold = true })
    define("B" .. mode, { fg = accent, bg = dark })
    define("A2B" .. mode, { fg = accent, bg = dark })
    define("A2C" .. mode, { fg = accent, bg = bg })
  end
  for name, source in pairs({
    Error = "DiagnosticError",
    Warn = "DiagnosticWarn",
    Info = "DiagnosticInfo",
    Hint = "DiagnosticHint",
    Add = { "GitSignsAdd", "Added" },
    Change = { "GitSignsChange", "Changed" },
    Delete = { "GitSignsDelete", "Removed" },
    Root = "Special",
    Command = "Statement",
    Recording = "Constant",
  }) do
    local sources = type(source) == "table" and source or { source }
    define(name, { fg = get(sources[1]).fg or get(sources[2] or sources[1]).fg or fg, bg = bg })
  end
  define("Modified", { fg = get("MatchParen").fg or fg, bg = bg, bold = true })
end

-- Sections ----------------------------------------------------------------------------------------

---@class weld.StatusComponent
---@field text string statusline markup, without padding
---@field hl? string starts in this highlight
---@field sep? false no separator after it

local branches = {} ---@type table<string, string|false> cleared by the timer

local function branch()
  local name = api.nvim_buf_get_name(0)
  local path = name ~= "" and not name:find("^%w+://") and name or vim.uv.cwd() or "."
  if branches[path] == nil then
    local ok, result = pcall(require("weld.bridge").git_branch, path)
    branches[path] = ok and result or false
  end
  return branches[path]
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
      parts[#parts + 1] = hl(spec[1]) .. spec[2] .. count
    end
  end
  return #parts > 0 and { text = table.concat(parts, " ") } or nil
end

local icon_groups = {} ---@type table<string, true>

local function file_icon()
  if vim.bo.filetype == "" then
    return
  end
  local icon, group, is_default = require("weld.icons").file(api.nvim_buf_get_name(0), vim.bo.filetype)
  if is_default then
    return { text = "\u{e612} ", sep = false }
  end
  if not icon_groups[group] then
    icon_groups[group] = true
    api.nvim_set_hl(0, "WeldStatus" .. group, {
      fg = api.nvim_get_hl(0, { name = group, link = false }).fg,
      bg = api.nvim_get_hl(0, { name = "WeldStatusBg" }).bg,
    })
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
  text = text .. (vim.bo.modified and hl("Modified") .. name .. hl("Bg") or name)
  if vim.bo.readonly then
    text = text .. hl("Modified") .. " \u{f033e} " .. hl("Bg")
  end
  return { text = text }
end

local function symbols()
  if vim.g.trouble_lualine == false or vim.b.trouble_lualine == false then
    return
  end
  local trouble = package.loaded["weld.trouble"]
  local ok, text = pcall(trouble and trouble.statusline or function() end, "WeldStatusBg")
  return ok and text and text ~= "" and { text = text } or nil
end

local copilot_status = {} ---@type table<integer, string> client -> highlight

local function copilot()
  local client = vim.lsp.get_clients({ name = "copilot", bufnr = 0 })[1]
  return client and { text = "\u{f4b8} ", hl = copilot_status[client.id] or "Root" } or nil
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
      parts[#parts + 1] = hl(spec[1]) .. spec[2] .. status[spec[3]]
    end
  end
  return #parts > 0 and { text = table.concat(parts, " ") } or nil
end

---@param components table<integer, weld.StatusComponent> may have holes
local function section(components, count, separator)
  local out, last = {}, nil
  for i = 1, count do
    local component = components[i]
    if component then
      if last and last.sep ~= false then
        out[#out + 1] = hl("Bg") .. separator
      end
      out[#out + 1] = hl(component.hl or "Bg") .. " " .. component.text .. (component.sep == false and "" or " ")
      last = component
    end
  end
  return table.concat(out)
end

function M.render()
  local code = api.nvim_get_mode().mode
  local mode = MODES[code] or MODES[code:sub(1, 2)] or MODES[code:sub(1, 1)] or MODES.n
  local name = mode[2]
  if vim.bo.filetype == "weld_explorer" then
    local cwd = escape(fn.fnamemodify(fn.getcwd(), ":~"))
    return hl("Mode" .. name) .. " " .. cwd .. " " .. hl("A2C" .. name) .. LEFT .. hl("Bg")
  end

  local head = branch()
  local left = head
      and hl("A2B" .. name) .. LEFT .. hl("B" .. name) .. " \u{e0a0} " .. escape(head) .. " " .. hl("B2C") .. LEFT
    or hl("A2C" .. name) .. LEFT
  local line, last = fn.line("."), fn.line("$")
  local progress = line == 1 and "Top" or line == last and "Bot" or ("%2d%%%%"):format(line / last * 100)

  return table.concat({
    hl("Mode" .. name) .. " " .. mode[1] .. " ",
    left .. "%<",
    section({ root_dir(), diagnostics(), file_icon(), pretty_path(), symbols() }, 5, THIN_LEFT),
    hl("Bg") .. "%=",
    section({
      profiler(),
      copilot(),
      noice("command", "Command"),
      noice("mode", "Recording"),
      diff(),
    }, 5, THIN_RIGHT),
    hl("B2C") .. RIGHT .. hl("B" .. name),
    (" %s %3d:%-2d "):format(progress, line, fn.charcol(".")),
    hl("A2B" .. name) .. RIGHT .. hl("Mode" .. name),
    os.date(" \u{f43a} %H:%M "),
  })
end

function M.setup()
  M.refresh_highlights()
  local group = api.nvim_create_augroup("WeldStatusline", { clear = true })
  local function on(events, callback)
    api.nvim_create_autocmd(events, { group = group, callback = callback })
  end
  on("ColorScheme", function()
    icon_groups = {}
    M.refresh_highlights()
  end)
  on({ "ModeChanged", "LspAttach", "LspDetach", "DiagnosticChanged", "DirChanged", "FileType" }, function()
    vim.schedule(vim.cmd.redrawstatus)
  end)
  on("User", function(ev)
    if ev.match:find("^GitSigns") then
      vim.schedule(vim.cmd.redrawstatus)
    end
  end)
  on("BufWipeout", function(ev)
    counts[ev.buf] = nil
  end)
  vim.lsp.handlers["didChangeStatus"] = function(_, result, ctx)
    copilot_status[ctx.client_id] = result.kind ~= "Normal" and "Error" or result.busy and "Warn" or "Root"
    vim.cmd.redrawstatus()
  end
  api.nvim_create_autocmd("UIEnter", {
    group = group,
    once = true,
    callback = function()
      -- the clock, and branches switched outside
      vim.uv.new_timer():start(
        1000,
        1000,
        vim.schedule_wrap(function()
          branches = {}
          vim.cmd.redrawstatus()
        end)
      )
    end,
  })
  vim.g.qf_disable_statusline = true
  vim.o.laststatus = 3
  vim.o.statusline = "%!v:lua.require('weld.statusline').render()"
end

return M
