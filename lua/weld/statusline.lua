local M = {}
local api = vim.api
local files = {}

local modes = {
  i = { "Insert", "INSERT" },
  R = { "Replace", "REPLACE" },
  v = { "Visual", "VISUAL" },
  V = { "Visual", "V-LINE" },
  ["\22"] = { "Visual", "V-BLOCK" },
  c = { "Command", "COMMAND" },
  t = { "Terminal", "TERM" },
}
modes.s, modes.S, modes["\19"] = modes.v, modes.V, modes["\22"]

function M.refresh_highlights()
  local function hl(name)
    return api.nvim_get_hl(0, { name = name, link = false })
  end
  local ok_theme, theme = pcall(require, "weld.theme")
  local palette = ok_theme and type(theme.palette) == "function" and theme.palette() or nil

  local normal, bar = hl("Normal"), hl("StatusLine")
  local fg, bg = bar.fg or normal.fg, bar.bg or normal.bg
  if bar.reverse then
    fg, bg = bg, fg
  end
  local pill_fg = (palette and palette.background) or normal.bg or bg

  local function define(name, color, background, bold)
    api.nvim_set_hl(0, "WeldStatus" .. name, { fg = color, bg = background, bold = bold })
  end

  local mode_colors = {
    Normal = (palette and palette.accent) or hl("Function").fg or fg,
    Insert = (palette and palette.color2) or hl("String").fg or fg,
    Visual = (palette and palette.color5) or hl("Statement").fg or fg,
    Replace = (palette and palette.color1) or hl("DiagnosticError").fg or fg,
    Command = (palette and palette.color3) or hl("Special").fg or fg,
    Terminal = (palette and palette.color6) or hl("Type").fg or fg,
  }
  for mode, color in pairs(mode_colors) do
    define("Mode" .. mode, pill_fg, color, true)
  end

  define("Bg", fg, bg)
  define("File", fg, bg, true)
  for name, source in pairs({
    Muted = "Comment",
    Branch = "Function",
    Mod = "DiagnosticWarn",
    Lsp = "Type",
    Copilot = "String",
    Err = "DiagnosticError",
    Warn = "DiagnosticWarn",
    Info = "DiagnosticInfo",
    Hint = "DiagnosticHint",
  }) do
    define(name, hl(source).fg or fg, bg)
  end
end

local function first_line(path)
  local file = io.open(path, "r")
  if not file then
    return
  end
  local line = file:read("*l")
  file:close()
  return line
end

local function branch(root)
  if not root then
    return
  end
  local dir = vim.fs.joinpath(root, ".git")
  local stat = vim.uv.fs_stat(dir)
  if stat and stat.type == "file" then
    local path = (first_line(dir) or ""):match("^gitdir:%s*(.-)%s*$")
    if not path then
      return
    end
    dir = path:sub(1, 1) == "/" and path or vim.fs.joinpath(root, path)
  end
  local head = first_line(vim.fs.joinpath(dir, "HEAD"))
  if head then
    return head:match("^ref: refs/heads/(.+)") or head:sub(1, 8)
  end
end

local function refresh()
  local buf = api.nvim_get_current_buf()
  local name = api.nvim_buf_get_name(buf)
  local file = { name = name ~= "" and name or "[No Name]" }
  if vim.bo[buf].buftype == "" then
    local ok, root = pcall(require, "weld.root")
    local base = ok and root.get({ buf = buf }) or vim.fn.getcwd()
    if name ~= "" then
      file.name = vim.fs.relpath(base, name) or vim.fn.fnamemodify(name, ":~:.")
    end
    file.branch = branch(vim.fs.root(buf, ".git"))
  end
  files[buf] = file
end

local diagnostics = { { "Err", "" }, { "Warn", "" }, { "Info", "" }, { "Hint", "" } }

function M.render()
  local mode = modes[api.nvim_get_mode().mode:sub(1, 1)] or { "Normal", "NORMAL" }
  local parts = {}
  local function add(group, value)
    parts[#parts + 1] = "%#WeldStatus" .. group .. "# " .. value:gsub("%%", "%%%%") .. " "
  end
  add("Mode" .. mode[1], mode[2])
  local file = files[api.nvim_get_current_buf()]
  if file and file.branch then
    add("Branch", " " .. file.branch)
  end
  parts[#parts + 1] = "%<"
  add("File", file and file.name or "[No Name]")
  if vim.bo.modified then
    add("Mod", "[+]")
  end
  if vim.bo.readonly then
    add("Muted", "[-]")
  end
  local counts = vim.diagnostic.count(0)
  for severity, spec in ipairs(diagnostics) do
    if (counts[severity] or 0) > 0 then
      add(spec[1], spec[2] .. " " .. counts[severity])
    end
  end
  parts[#parts + 1] = "%#WeldStatusBg#%="
  local reg = vim.fn.reg_recording()
  if reg ~= "" then
    add("Err", "REC @" .. reg)
  end
  if vim.g.copilot_on == true then
    add("Copilot", "")
  end
  local clients = {}
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = 0 })) do
    if client.name ~= "copilot" then
      clients[#clients + 1] = client.name
    end
  end
  if #clients > 0 then
    add("Lsp", " " .. table.concat(clients, ", "))
  end
  if vim.bo.filetype ~= "" then
    add("Muted", vim.bo.filetype)
  end
  parts[#parts + 1] = "%#WeldStatusBg# %l:%c  %p%% "
  return table.concat(parts)
end

function M.setup()
  M.refresh_highlights()
  local group = api.nvim_create_augroup("WeldStatusline", { clear = true })
  local function on(events, callback)
    api.nvim_create_autocmd(events, { group = group, callback = callback })
  end
  on("ColorScheme", M.refresh_highlights)
  on({ "BufEnter", "FocusGained", "DirChanged", "BufWritePost", "BufFilePost" }, refresh)
  on("BufWipeout", function(ev)
    files[ev.buf] = nil
  end)
  on({ "LspAttach", "LspDetach", "DiagnosticChanged", "RecordingEnter", "RecordingLeave" }, function(ev)
    vim.schedule(function()
      if ev.event:match("^Lsp") then
        refresh()
      end
      vim.cmd.redrawstatus()
    end)
  end)
  refresh()
  vim.o.laststatus = 3
  vim.o.statusline = "%!v:lua.require('weld.statusline').render()"
end

return M
