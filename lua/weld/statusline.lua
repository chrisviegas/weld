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

local function branch(path)
  if not path or path == "" then
    return nil
  end
  local ok, b = pcall(require("weld.bridge").git_branch, path)
  return ok and b or nil
end

local SPECIAL_TITLES = {
  weld_dashboard = "WELD",
  weld_explorer = "Explorer",
  weld_picker_prompt = "Picker",
  weld_picker_results = "Picker",
  weld_picker_preview = "Picker",
  weld_replace_form = "Search & Replace",
  weld_replace_preview = "Search & Replace",
  weld_harpoon = "Harpoon",
  weld_trouble = "Trouble",
  weld_whichkey = "Keys",
}

local function refresh()
  local buf = api.nvim_get_current_buf()
  local name = api.nvim_buf_get_name(buf)
  local ft = vim.bo[buf].filetype
  local bt = vim.bo[buf].buftype
  local file = { name = name ~= "" and name or "[No Name]", special = false }

  if SPECIAL_TITLES[ft] then
    file.name = SPECIAL_TITLES[ft]
    file.special = true
  elseif bt == "terminal" then
    file.name = name:find("lazygit", 1, true) and "Lazygit" or "Terminal"
    file.special = true
  elseif bt == "nofile" and name == "" and (api.nvim_win_get_config(0).relative or "") ~= "" then
    file.name = "Prompt"
    file.special = true
  elseif bt == "" then
    local ok, root = pcall(require, "weld.root")
    local base = ok and root.get({ buf = buf }) or vim.fn.getcwd()
    if name ~= "" then
      file.name = vim.fs.relpath(base, name) or vim.fn.fnamemodify(name, ":~:.")
    end
    file.branch = branch(name ~= "" and name or base)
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
  local buf = api.nvim_get_current_buf()
  local ft = vim.bo[buf].filetype
  local file = files[buf]
  if not file then
    refresh()
    file = files[buf]
  end
  if file and file.branch then
    add("Branch", " " .. file.branch)
  end
  parts[#parts + 1] = "%<"
  local display_name = file and file.name or "[No Name]"
  if not (file and file.special) and display_name ~= "[No Name]" then
    local ok_ic, ic = pcall(require, "weld.icons")
    if ok_ic then
      local glyph = ic.file(display_name, ft)
      display_name = glyph .. " " .. display_name
    end
  end
  add("File", display_name)
  if not (file and file.special) then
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
  end
  parts[#parts + 1] = "%#WeldStatusBg#%="
  local reg = vim.fn.reg_recording()
  if reg ~= "" then
    add("Err", "REC @" .. reg)
  end
  if vim.g.copilot_on == true then
    add("Copilot", "")
  end
  if not (file and file.special) then
    local clients = {}
    for _, client in ipairs(vim.lsp.get_clients({ bufnr = 0 })) do
      if client.name ~= "copilot" then
        clients[#clients + 1] = client.name
      end
    end
    if #clients > 0 then
      add("Lsp", " " .. table.concat(clients, ", "))
    end
    if ft ~= "" then
      add("Muted", ft)
    end
    parts[#parts + 1] = "%#WeldStatusBg# %l:%c  %p%% "
  else
    parts[#parts + 1] = "%#WeldStatusBg# "
  end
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
