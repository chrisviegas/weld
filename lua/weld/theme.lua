-- Zero-plugin Omarchy palette loader + hot-reload watcher.
local M = {}

local DEFAULT_PATH = vim.fn.expand("~/.local/state/omarchy/current/theme/colors.toml")
local DEBOUNCE_MS = 80

local FALLBACK_PALETTE = {
  accent = "#6e94b2",
  cursor = "#cdcdcd",
  foreground = "#cdcdcd",
  background = "#141415",
  selection_foreground = "#cdcdcd",
  selection_background = "#405065",
  color0 = "#252530",
  color1 = "#d8647e",
  color2 = "#7fa563",
  color3 = "#f3be7c",
  color4 = "#6e94b2",
  color5 = "#bb9dbd",
  color6 = "#aeaed1",
  color7 = "#cdcdcd",
  color8 = "#606079",
  color9 = "#e08398",
  color10 = "#99b782",
  color11 = "#f5cb96",
  color12 = "#8ba9c1",
  color13 = "#c9b1ca",
  color14 = "#bebeda",
  color15 = "#d7d7d7",
}

local TRANSPARENT_GROUPS = {
  "Normal",
  "NormalNC",
  "NormalFloat",
  "FloatBorder",
  "Pmenu",
  "Terminal",
  "EndOfBuffer",
  "FoldColumn",
  "Folded",
  "SignColumn",
  "LineNr",
  "CursorLineNr",
}

local state = {
  path = DEFAULT_PATH,
  transparent = true,
  stopped = false,
  palette = vim.deepcopy(FALLBACK_PALETTE),
  source = "fallback",
  watchers = {},
  timer = nil,
}

local function hex_to_rgb(hex)
  local r, g, b = hex:match("^#(%x%x)(%x%x)(%x%x)$")
  if not r then
    return 0, 0, 0
  end
  return tonumber(r, 16), tonumber(g, 16), tonumber(b, 16)
end

local function rgb_to_hex(r, g, b)
  local clamp = function(v)
    return math.max(0, math.min(255, math.floor(v + 0.5)))
  end
  return string.format("#%02x%02x%02x", clamp(r), clamp(g), clamp(b))
end

local function luminance(hex)
  local r, g, b = hex_to_rgb(hex)
  return 0.299 * r + 0.587 * g + 0.114 * b
end

local function blend(fg, bg, alpha)
  local fr, fg_c, fb = hex_to_rgb(fg)
  local br, bg_c, bb = hex_to_rgb(bg)
  return rgb_to_hex(
    alpha * fr + (1 - alpha) * br,
    alpha * fg_c + (1 - alpha) * bg_c,
    alpha * fb + (1 - alpha) * bb
  )
end

local function parse_toml_colors(path)
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok or type(lines) ~= "table" then
    return nil
  end

  local parsed = {}
  local count = 0
  for _, raw_line in ipairs(lines) do
    local line = raw_line:match("^%s*(.-)%s*$")
    if line ~= "" and not line:match("^#") and not line:match("^%[") then
      local key, quote, val = line:match("^([%w_%-]+)%s*=%s*([\"'])(#[%da-fA-F]+)%2")
      if key and val and #val == 7 then
        parsed[key] = val:lower()
        count = count + 1
      end
    end
  end

  if count == 0 then
    return nil
  end
  return parsed
end

local function load_palette(path)
  local parsed = parse_toml_colors(path)
  if not parsed then
    return vim.deepcopy(FALLBACK_PALETTE), "fallback"
  end

  local merged = vim.deepcopy(FALLBACK_PALETTE)
  for k, v in pairs(parsed) do
    merged[k] = v
  end
  return merged, path
end

local function build_highlights(p, is_light, transparent)
  local bg = p.background
  local fg = p.foreground
  local accent = p.accent
  local sel_bg = p.selection_background
  local sel_fg = p.selection_foreground

  local red = p.color1
  local green = p.color2
  local yellow = p.color3
  local blue = p.color4
  local magenta = p.color5
  local cyan = p.color6
  local muted = p.color8
  local bright_red = p.color9
  local bright_green = p.color10
  local bright_yellow = p.color11
  local bright_blue = p.color12
  local bright_magenta = p.color13
  local bright_cyan = p.color14

  local bg_subtle = blend(fg, bg, is_light and 0.05 or 0.06)
  local bg_surface = blend(fg, bg, is_light and 0.08 or 0.10)
  local bg_float = blend(fg, bg, is_light and 0.04 or 0.05)
  local bg_accent = blend(accent, bg, is_light and 0.18 or 0.24)
  local border = blend(fg, bg, is_light and 0.24 or 0.28)
  local subtle = blend(fg, bg, is_light and 0.32 or 0.34)
  local comment_fg = blend(muted, fg, is_light and 0.15 or 0.10)

  local err_bg = blend(red, bg, is_light and 0.10 or 0.14)
  local warn_bg = blend(yellow, bg, is_light and 0.10 or 0.14)
  local info_bg = blend(blue, bg, is_light and 0.10 or 0.14)
  local hint_bg = blend(cyan, bg, is_light and 0.10 or 0.14)

  local diff_add_bg = blend(green, bg, is_light and 0.14 or 0.16)
  local diff_change_bg = blend(blue, bg, is_light and 0.12 or 0.15)
  local diff_delete_bg = blend(red, bg, is_light and 0.14 or 0.16)
  local diff_text_bg = blend(blue, bg, is_light and 0.24 or 0.30)

  local normal_bg = transparent and nil or bg
  local float_bg = transparent and nil or bg_float

  local groups = {
    -- Editor chrome
    Normal = { fg = fg, bg = normal_bg },
    NormalNC = { fg = fg, bg = normal_bg },
    NormalFloat = { fg = fg, bg = float_bg },
    FloatBorder = { fg = border, bg = float_bg },
    FloatTitle = { fg = accent, bg = float_bg, bold = true },
    CursorLine = { bg = bg_subtle },
    CursorLineNr = { fg = accent, bg = normal_bg, bold = true },
    LineNr = { fg = subtle, bg = normal_bg },
    SignColumn = { fg = subtle, bg = normal_bg },
    EndOfBuffer = { fg = subtle, bg = normal_bg },
    Terminal = { fg = fg, bg = normal_bg },
    ColorColumn = {
      bg = is_light and "#d6d0ca" or "#3b3432",
      ctermbg = is_light and 252 or 237,
    },
    Visual = { fg = sel_fg, bg = sel_bg },
    Search = { fg = bg, bg = yellow },
    IncSearch = { fg = bg, bg = accent, bold = true },
    CurSearch = { fg = bg, bg = bright_yellow, bold = true },
    Pmenu = { fg = fg, bg = float_bg },
    PmenuSel = { fg = fg, bg = bg_accent, bold = true },
    PmenuSbar = { bg = bg_surface },
    PmenuThumb = { bg = border },
    StatusLine = { fg = fg, bg = bg_surface },
    StatusLineNC = { fg = muted, bg = bg_subtle },
    WinSeparator = { fg = border },
    Folded = { fg = muted, bg = transparent and nil or bg_subtle },
    FoldColumn = { fg = subtle, bg = normal_bg },
    MatchParen = { fg = bright_yellow, bg = bg_accent, bold = true },
    NonText = { fg = subtle },
    SpecialKey = { fg = subtle },
    Title = { fg = accent, bold = true },
    Directory = { fg = blue, bold = true },
    ErrorMsg = { fg = red, bold = true },
    WarningMsg = { fg = yellow, bold = true },
    MoreMsg = { fg = green, bold = true },
    Question = { fg = cyan, bold = true },
    ModeMsg = { fg = accent, bold = true },
    ComplHint = { fg = muted, italic = true },
    ComplHintMore = { fg = accent, italic = true },

    -- Classic syntax
    Comment = { fg = comment_fg, italic = true },
    Constant = { fg = bright_yellow },
    String = { fg = green },
    Character = { fg = bright_green },
    Number = { fg = yellow },
    Boolean = { fg = yellow, bold = true },
    Float = { fg = yellow },
    Identifier = { fg = fg },
    Function = { fg = blue },
    Statement = { fg = magenta },
    Conditional = { fg = magenta },
    Repeat = { fg = magenta },
    Label = { fg = magenta },
    Operator = { fg = cyan },
    Keyword = { fg = magenta },
    Exception = { fg = red },
    PreProc = { fg = cyan },
    Include = { fg = magenta },
    Define = { fg = magenta },
    Macro = { fg = bright_cyan },
    PreCondit = { fg = cyan },
    Type = { fg = bright_blue },
    StorageClass = { fg = magenta },
    Structure = { fg = bright_blue },
    Typedef = { fg = bright_blue },
    Special = { fg = bright_cyan },
    SpecialChar = { fg = bright_yellow },
    Tag = { fg = red },
    Delimiter = { fg = blend(fg, muted, 0.5) },
    SpecialComment = { fg = cyan, italic = true },
    Debug = { fg = red },
    Underlined = { fg = accent, underline = true },
    Error = { fg = red, bold = true },
    Todo = { fg = bg, bg = yellow, bold = true },

    -- Tree-sitter groups
    ["@comment"] = { link = "Comment" },
    ["@keyword"] = { fg = magenta },
    ["@function"] = { fg = blue },
    ["@function.builtin"] = { fg = bright_cyan },
    ["@method"] = { fg = blue },
    ["@function.method"] = { fg = blue },
    ["@type"] = { fg = bright_blue },
    ["@type.builtin"] = { fg = cyan },
    ["@variable"] = { fg = fg },
    ["@variable.builtin"] = { fg = red },
    ["@variable.parameter"] = { fg = bright_magenta },
    ["@property"] = { fg = bright_blue },
    ["@field"] = { fg = bright_blue },
    ["@variable.member"] = { fg = bright_blue },
    ["@string"] = { fg = green },
    ["@string.escape"] = { fg = bright_yellow },
    ["@number"] = { fg = yellow },
    ["@boolean"] = { fg = yellow, bold = true },
    ["@constant"] = { fg = bright_yellow },
    ["@constant.builtin"] = { fg = bright_yellow, bold = true },
    ["@operator"] = { fg = cyan },
    ["@punctuation"] = { fg = blend(fg, muted, 0.5) },
    ["@punctuation.bracket"] = { fg = blend(fg, muted, 0.65) },
    ["@punctuation.delimiter"] = { fg = blend(fg, muted, 0.5) },
    ["@punctuation.special"] = { fg = cyan },
    ["@tag"] = { fg = red },
    ["@tag.attribute"] = { fg = yellow },
    ["@tag.delimiter"] = { fg = muted },
    ["@markup.heading"] = { fg = accent, bold = true },
    ["@markup.raw"] = { fg = green },
    ["@markup.link"] = { fg = bright_blue, underline = true },
    ["@markup.link.url"] = { fg = cyan, underline = true },
    ["@diff.plus"] = { fg = green },
    ["@diff.minus"] = { fg = red },
    ["@diff.delta"] = { fg = blue },

    -- Diagnostics & LSP
    DiagnosticError = { fg = red },
    DiagnosticWarn = { fg = yellow },
    DiagnosticInfo = { fg = blue },
    DiagnosticHint = { fg = cyan },
    DiagnosticOk = { fg = green },
    DiagnosticVirtualTextError = { fg = red, bg = err_bg },
    DiagnosticVirtualTextWarn = { fg = yellow, bg = warn_bg },
    DiagnosticVirtualTextInfo = { fg = blue, bg = info_bg },
    DiagnosticVirtualTextHint = { fg = cyan, bg = hint_bg },
    DiagnosticUnderlineError = { sp = red, undercurl = true },
    DiagnosticUnderlineWarn = { sp = yellow, undercurl = true },
    DiagnosticUnderlineInfo = { sp = blue, undercurl = true },
    DiagnosticUnderlineHint = { sp = cyan, undercurl = true },
    DiagnosticSignError = { fg = red, bg = normal_bg },
    DiagnosticSignWarn = { fg = yellow, bg = normal_bg },
    DiagnosticSignInfo = { fg = blue, bg = normal_bg },
    DiagnosticSignHint = { fg = cyan, bg = normal_bg },
    LspInlayHint = { fg = muted, bg = bg_subtle, italic = true },
    LspSignatureActiveParameter = { fg = bright_yellow, bg = bg_accent, bold = true },

    -- Picker
    WeldPickerPrompt = { fg = accent, bold = true },
    WeldPickerBorder = { fg = border, bg = float_bg },
    WeldPickerMatch = { fg = bright_yellow, bold = true },
    WeldPickerDir = { fg = muted },
    WeldPickerLineNr = { fg = subtle },
    WeldPickerPreviewLine = { bg = bg_accent },
    WeldPickerSelection = { fg = fg, bg = bg_accent, bold = true },

    -- Diff
    DiffAdd = { bg = diff_add_bg },
    DiffChange = { bg = diff_change_bg },
    DiffDelete = { fg = bright_red, bg = diff_delete_bg },
    DiffText = { bg = diff_text_bg, bold = true },
  }

  return groups
end

local function close_handle(h)
  if not h then
    return
  end
  pcall(function()
    if not h:is_closing() then
      h:stop()
      h:close()
    end
  end)
end

function M.stop()
  state.stopped = true
  if state.timer then
    close_handle(state.timer)
    state.timer = nil
  end
  for i = #state.watchers, 1, -1 do
    close_handle(state.watchers[i])
    state.watchers[i] = nil
  end
end

local function start_watchers()
  M.stop()
  state.stopped = false

  local theme_dir = vim.fn.fnamemodify(state.path, ":h")
  local parent_dir = vim.fn.fnamemodify(theme_dir, ":h")
  local dirs = {}
  local seen = {}

  local function add_dir(dir)
    if not dir or dir == "" then
      return
    end
    local stat = vim.uv.fs_stat(dir)
    if not stat or stat.type ~= "directory" then
      return
    end
    local real = vim.uv.fs_realpath(dir) or dir
    if not seen[real] then
      seen[real] = true
      dirs[#dirs + 1] = dir
    end
  end

  add_dir(parent_dir)
  add_dir(theme_dir)

  if #dirs == 0 then
    return
  end

  local timer = vim.uv.new_timer()
  state.timer = timer

  local function schedule_reload()
    if not state.timer or state.timer:is_closing() then
      return
    end
    state.timer:stop()
    state.timer:start(DEBOUNCE_MS, 0, function()
      vim.schedule(function()
        if state.stopped then
          return
        end
        M.apply()
        start_watchers()
      end)
    end)
  end

  for _, dir in ipairs(dirs) do
    local fs_event = vim.uv.new_fs_event()
    if fs_event then
      local ok = pcall(fs_event.start, fs_event, dir, {}, function(err)
        if err then
          return
        end
        schedule_reload()
      end)
      if ok then
        state.watchers[#state.watchers + 1] = fs_event
      else
        close_handle(fs_event)
      end
    end
  end
end

function M.apply()
  local palette, source = load_palette(state.path)
  state.palette = palette
  state.source = source

  local is_light = luminance(palette.background) > 128

  if vim.g.colors_name then
    vim.cmd("hi clear")
  end
  if vim.fn.exists("syntax_on") == 1 then
    vim.cmd("syntax reset")
  end

  vim.o.termguicolors = true
  vim.o.background = is_light and "light" or "dark"
  vim.g.colors_name = "weld-omarchy"

  local highlights = build_highlights(palette, is_light, state.transparent)
  for group, spec in pairs(highlights) do
    vim.api.nvim_set_hl(0, group, spec)
  end

  for i = 0, 15 do
    local key = "color" .. i
    if palette[key] then
      vim.g["terminal_color_" .. i] = palette[key]
    end
  end

  if state.transparent then
    for _, name in ipairs(TRANSPARENT_GROUPS) do
      local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
      if ok and type(hl) == "table" and hl.bg ~= nil then
        hl.bg = nil
        pcall(vim.api.nvim_set_hl, 0, name, hl)
      end
    end
  end

  vim.api.nvim_exec_autocmds("ColorScheme", {
    pattern = "weld-omarchy",
    modeline = false,
  })

  return palette
end

function M.palette()
  return vim.deepcopy(state.palette)
end

function M.setup(opts)
  opts = opts or {}
  if opts.path then
    state.path = vim.fn.expand(opts.path)
  end
  if opts.transparent ~= nil then
    state.transparent = opts.transparent
  end

  M.apply()

  if opts.watch ~= false then
    start_watchers()
  end

  local group = vim.api.nvim_create_augroup("weld_theme_watch", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      M.stop()
    end,
  })

  vim.api.nvim_create_user_command("WeldThemeReload", function()
    M.apply()
    vim.notify(
      string.format("Theme reloaded (%s, %s)", vim.o.background, state.source),
      vim.log.levels.INFO,
      { title = "weld.theme" }
    )
  end, { desc = "Reload Omarchy theme palette" })

  vim.api.nvim_create_user_command("WeldThemeInfo", function()
    local p = state.palette
    vim.notify(
      string.format(
        "source=%s | bg=%s (%s) | fg=%s | accent=%s | watchers=%d",
        state.source,
        vim.o.background,
        p.background,
        p.foreground,
        p.accent,
        #state.watchers
      ),
      vim.log.levels.INFO,
      { title = "weld.theme" }
    )
  end, { desc = "Show active Omarchy theme info" })

  return M
end

return M
