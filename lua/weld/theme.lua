-- Zero-plugin Omarchy palette loader + hot-reload watcher.
local M = {}

local DEFAULT_PATH = vim.fn.expand("~/.local/state/omarchy/current/theme/colors.toml")
local DEBOUNCE_MS = 80

-- ~/.config/nvim/plugin/after/transparency.lua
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
  "WhichKeyFloat",
  "NeoTreeNormal",
  "NeoTreeNormalNC",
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

local function build_highlights()
  local aether = require("weld.theme.aether")
  return vim.tbl_extend("error", aether.groups(aether.colors(vim.fs.dirname(state.path), state.palette)), {
    WeldPickerPrompt = "Special",
    WeldPickerBorder = "FloatBorder",
    WeldPickerMatch = "Special",
    WeldPickerDir = "NonText",
    WeldPickerLineNr = "LineNr",
    WeldPickerPreviewLine = "Visual",
    WeldPickerSelection = "CursorLine",
  })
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

  for group, spec in pairs(build_highlights()) do
    vim.api.nvim_set_hl(0, group, type(spec) == "string" and { link = spec } or spec)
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
