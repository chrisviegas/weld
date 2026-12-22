-- Zero-plugin Omarchy palette loader + hot-reload watcher.
local M = {}

local DEFAULT_PATH = vim.fn.expand("~/.local/state/omarchy/current/theme/colors.toml")
local DEBOUNCE_MS = 80

local TRANSPARENT_GROUPS = {
  "Normal",
  "NormalNC",
  "NormalFloat",
  "FloatBorder",
  "FloatTitle",
  "WeldPickerBorder",
  "DiagnosticSignError",
  "DiagnosticSignWarn",
  "DiagnosticSignInfo",
  "DiagnosticSignHint",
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
  palette = {},
  source = "fallback",
  watchers = {},
  timer = nil,
}

local function build_highlights(p, d, is_light, transparent)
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

  local bg_subtle = d.bg_subtle
  local bg_surface = d.bg_surface
  local bg_float = d.bg_float
  local bg_accent = d.bg_accent
  local border = d.border
  local subtle = d.subtle
  local comment_fg = d.comment_fg
  local delimiter_fg = d.delimiter_fg
  local bracket_fg = d.bracket_fg

  local err_bg = d.err_bg
  local warn_bg = d.warn_bg
  local info_bg = d.info_bg
  local hint_bg = d.hint_bg

  local diff_add_bg = d.diff_add_bg
  local diff_change_bg = d.diff_change_bg
  local diff_delete_bg = d.diff_delete_bg
  local diff_text_bg = d.diff_text_bg

  local normal_bg = nil
  local float_bg = nil
  local folded_bg = nil
  if not transparent then
    normal_bg = bg
    float_bg = bg_float
    folded_bg = bg_subtle
  end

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
      bg = d.color_column,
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
    Folded = { fg = muted, bg = folded_bg },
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
    Delimiter = { fg = delimiter_fg },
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
    ["@punctuation"] = { fg = delimiter_fg },
    ["@punctuation.bracket"] = { fg = bracket_fg },
    ["@punctuation.delimiter"] = { fg = delimiter_fg },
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

function M.apply(opts)
  opts = opts or {}
  local loaded = require("weld.bridge").load_theme(state.path)
  local palette = loaded.palette
  state.palette = palette
  state.source = loaded.source

  local is_light = loaded.is_light == true
  if opts.background == "light" then
    is_light = true
  elseif opts.background == "dark" then
    is_light = false
  end

  if vim.g.colors_name then
    vim.cmd("hi clear")
  end
  if vim.fn.exists("syntax_on") == 1 then
    vim.cmd("syntax reset")
  end

  vim.o.termguicolors = true
  vim.o.background = is_light and "light" or "dark"
  vim.g.colors_name = "weld-omarchy"

  local derived = vim.deepcopy(loaded.derived)
  derived.color_column = is_light and "#d6d0ca" or "#3b3432"
  local highlights = build_highlights(palette, derived, is_light, state.transparent)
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
