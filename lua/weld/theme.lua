-- The colorscheme the Omarchy theme names: its plugin from disk (cloned when missing), or weld's own aether.
local M = {}
local api, fn, uv = vim.api, vim.fn, vim.uv

local DEBOUNCE_MS = 80
local FALLBACK = "weld-omarchy" -- aether's rules on the theme's palette, until its plugin is on disk

-- ~/.config/nvim/plugin/after/transparency.lua
local TRANSPARENT_GROUPS = {
  "Normal",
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
  "NormalNC",
  "WhichKeyFloat",
  "NeoTreeNormal",
  "NeoTreeNormalNC",
  "NeoTreeVertSplit",
  "NeoTreeWinSeparator",
  "NeoTreeEndOfBuffer",
}

-- LazyVim's own specs, which the theme's `opts` are merged into.
local UNDERCURL = { "undercurl" }
local BASE_OPTS = {
  ["tokyonight.nvim"] = { style = "moon" },
  catppuccin = {
    lsp_styles = {
      underlines = { errors = UNDERCURL, hints = UNDERCURL, warnings = UNDERCURL, information = UNDERCURL },
    },
    -- LazyVim's list, plus what catppuccin detects among the installed plugins
    integrations = {
      aerial = true,
      alpha = true,
      blink_cmp = { enabled = true, style = "bordered" },
      cmp = true,
      dashboard = true,
      diffview = true,
      flash = true,
      fzf = true,
      grug_far = true,
      gitsigns = true,
      harpoon = true,
      headlines = true,
      illuminate = true,
      indent_blankline = { enabled = true },
      leap = true,
      lsp_trouble = true,
      mason = true,
      mini = true,
      navic = { enabled = true, custom_bg = "lualine" },
      neogit = true,
      neotest = true,
      neotree = true,
      noice = true,
      notify = true,
      render_markdown = true,
      snacks = true,
      telescope = true,
      treesitter_context = true,
      which_key = true,
    },
  },
}

local state = {
  path = fn.expand("~/.local/state/omarchy/current/theme/colors.toml"),
  transparent = true,
  watchers = {},
  timer = nil,
  spec = { plugins = {} }, ---@type { colorscheme?: string, plugins: table<string, weld.ThemePlugin> }
  signature = nil,
}

local loaded = {} ---@type table<string, string> plugin -> directory
local cloning = {} ---@type table<string, true>

-- Plugins -----------------------------------------------------------------------------------------

---@class weld.ThemePlugin the lazy.nvim fields a theme uses
---@field [1]? string owner/repository
---@field name string
---@field url? string
---@field branch? string
---@field main? string
---@field opts? table|fun(plugin: table, opts: table): table?
---@field config? true|fun(plugin: table, opts: table)
---@field dependencies? weld.ThemePlugin[]

---@return weld.ThemePlugin
local function normalize(plugin)
  plugin = type(plugin) == "string" and { plugin } or vim.deepcopy(plugin)
  local source = plugin[1] or plugin.url or plugin.dir or ""
  plugin.name = plugin.name or source:gsub("/+$", ""):gsub("%.git$", ""):match("[^/]*$")
  local dependencies = plugin.dependencies or {}
  plugin.dependencies = vim.tbl_map(normalize, type(dependencies) == "string" and { dependencies } or dependencies)
  return plugin
end

local function read_spec()
  local ok, spec = pcall(dofile, vim.fs.joinpath(vim.fs.dirname(state.path), "neovim.lua"))
  local ret = { plugins = {} }
  for _, plugin in ipairs(ok and type(spec) == "table" and spec or {}) do
    if plugin[1] == "LazyVim/LazyVim" then
      ret.colorscheme = vim.tbl_get(plugin, "opts", "colorscheme")
    else
      plugin = normalize(plugin)
      ret.plugins[plugin.name] = plugin
    end
  end
  return ret
end

-- weld's own clones first, then the ones LazyVim left behind (read only).
local function roots()
  local data = fn.stdpath("data")
  return { data .. "/weld/themes", vim.fs.dirname(data) .. "/nvim/lazy" }
end

local function url(plugin)
  return plugin.url or plugin[1] and "https://github.com/" .. plugin[1] .. ".git"
end

local function read(path)
  local file = io.open(path)
  if file then
    return file:read("*a"), file:close()
  end
end

--- Different repositories share a name, so the origin has to match.
local function is_clone_of(dir, plugin)
  local origin = (read(dir .. "/.git/config") or ""):match("url%s*=%s*(%S+)")
  return origin and url(plugin) and origin:gsub("%.git$", ""):lower() == url(plugin):gsub("%.git$", ""):lower()
end

local function find(plugin)
  if plugin.dir then
    return plugin.dir
  end
  for _, root in ipairs(roots()) do
    local dir = root .. "/" .. plugin.name
    if is_clone_of(dir, plugin) then
      return dir
    end
  end
end

---@return weld.ThemePlugin[]
local function missing(plugin)
  local ret = find(plugin) and {} or { plugin }
  for _, dependency in ipairs(plugin.dependencies) do
    vim.list_extend(ret, missing(dependency))
  end
  return ret
end

local function main_module(plugin, dir)
  local function plain(name)
    return name:lower():gsub("^n?vim%-", ""):gsub("%.n?vim$", ""):gsub("[%.%-]lua", ""):gsub("[^a-z]+", "")
  end
  local modules = {}
  for name, kind in vim.fs.dir(dir .. "/lua") do
    local module = kind == "directory" and name or name:match("^(.*)%.lua$")
    if module and plain(module) == plain(plugin.name) then
      return module
    end
    modules[#modules + 1] = module
  end
  return #modules == 1 and modules[1] or nil
end

local function unload(dir)
  for name in vim.fs.dir(dir .. "/lua") do
    local root = name:gsub("%.lua$", "")
    for module in pairs(package.loaded) do
      if module == root or vim.startswith(module, root .. ".") then
        package.loaded[module] = nil
      end
    end
  end
end

--- What lazy.nvim does to load a plugin, or to load it again with other options.
---@param plugin weld.ThemePlugin
local function load(plugin, dir)
  for _, dependency in ipairs(plugin.dependencies or {}) do
    load(dependency, find(dependency))
  end
  if loaded[plugin.name] then
    unload(loaded[plugin.name])
  end
  if loaded[plugin.name] ~= dir then
    loaded[plugin.name] = dir
    local rtp = vim.opt.rtp:get()
    local own = vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))))
    table.insert(rtp, (vim.iter(ipairs(rtp)):find(function(_, path)
      return path == own
    end) or 0) + 1, dir)
    if uv.fs_stat(dir .. "/after") then
      rtp[#rtp + 1] = dir .. "/after"
    end
    vim.opt.rtp = rtp
    for _, file in ipairs(fn.glob(dir .. "/plugin/**/*.{lua,vim}", true, true)) do
      vim.cmd.source(fn.fnameescape(file))
    end
  end

  -- aether.nvim follows Omarchy by itself, and weld already does
  package.preload["aether.hotreload"] = function()
    return { setup = function() end }
  end

  local opts = vim.deepcopy(BASE_OPTS[plugin.name])
  if type(plugin.opts) == "function" then
    opts = plugin.opts(plugin, opts or {}) or opts
  elseif plugin.opts then
    opts = vim.tbl_deep_extend("force", opts or {}, plugin.opts)
  end
  if type(plugin.config) == "function" then
    plugin.config(plugin, opts or {})
  elseif opts or plugin.config then
    local main = plugin.main or main_module(plugin, dir)
    if main then
      require(main).setup(opts or {})
    end
  end
end

local function available(colorscheme)
  return api.nvim_get_runtime_file("colors/" .. colorscheme .. ".{vim,lua}", false)[1] ~= nil
end

--- Shallow clones in weld's own folder; `on_done` runs once everything is there.
---@param plugins weld.ThemePlugin[]
local function clone(plugins, on_done)
  local pending = #plugins
  for _, plugin in ipairs(plugins) do
    local source = url(plugin)
    if not source or cloning[plugin.name] then
      return
    end
    cloning[plugin.name] = true
    local dir = roots()[1] .. "/" .. plugin.name
    local tmp = ("%s.%d"):format(dir, uv.os_getpid())
    local cmd = { "git", "clone", "--quiet", "--depth=1" }
    if plugin.branch then
      vim.list_extend(cmd, { "--branch", plugin.branch })
    end
    vim.list_extend(cmd, { "--", source, tmp })
    vim.notify("Installing " .. plugin.name, vim.log.levels.INFO, { title = "Theme" })
    local function finish(result)
      cloning[plugin.name] = nil
      if result.code ~= 0 then
        fn.delete(tmp, "rf")
        local message = ("Could not install %s\n%s"):format(plugin.name, vim.trim(result.stderr or ""))
        return vim.notify(message, vim.log.levels.WARN, { title = "Theme" })
      end
      if find(plugin) then
        fn.delete(tmp, "rf") -- another Neovim was faster
      else
        fn.delete(dir, "rf") -- another repository of the same name
        assert(uv.fs_rename(tmp, dir))
      end
      pending = pending - 1
      if pending == 0 then
        on_done()
      end
    end
    fn.mkdir(roots()[1], "p")
    local ok, err = pcall(vim.system, cmd, { env = { GIT_TERMINAL_PROMPT = "0" } }, vim.schedule_wrap(finish))
    if not ok then
      finish({ code = 1, stderr = err })
    end
  end
end

--- Colorscheme files of the theme plugins on disk that are not on the runtimepath yet.
function M.colorschemes()
  local ret = {}
  for _, root in ipairs(roots()) do
    for _, file in ipairs(fn.glob(root .. "/*/colors/*.{vim,lua}", true, true)) do
      local name = file:match("([^/]*)/colors/")
      if not loaded[name] and not name:find("^aether") then
        ret[#ret + 1] = file
      end
    end
  end
  return ret
end

-- Applying ----------------------------------------------------------------------------------------

function M.palette()
  return require("weld.bridge").load_theme(state.path).palette
end

--- colors/aether.lua and colors/weld-omarchy.lua
function M.load_aether(name)
  local aether = require("weld.theme.aether")
  local plugin = state.spec.plugins.aether
  local colors = plugin and vim.tbl_get(plugin, "opts", "colors")
  if name == FALLBACK then
    colors = aether.from_palette(M.palette())
  end
  aether.apply(name, colors)
end

--- The colorscheme's own background, which transparency takes from Normal.
function M.background()
  return state.background and state.background[vim.g.colors_name]
end

local function transparent()
  local bg = api.nvim_get_hl(0, { name = "Normal", link = false }).bg
  if not bg and uv.fs_stat(state.path) then -- a theme that is transparent by itself: the terminal's color shows
    bg = api.nvim_get_color_by_name(M.palette().background)
  end
  state.background = { [vim.g.colors_name or ""] = bg }
  for _, name in ipairs(state.transparent and TRANSPARENT_GROUPS or {}) do
    local hl = api.nvim_get_hl(0, { name = name, link = false })
    hl.bg = nil
    api.nvim_set_hl(0, name, hl)
  end
end

local function stat(name)
  local info = uv.fs_stat(vim.fs.joinpath(vim.fs.dirname(state.path), name))
  return info and ("%d.%d.%d"):format(info.mtime.sec, info.mtime.nsec, info.size) or ""
end

local function signature()
  return stat("neovim.lua") .. "|" .. stat("colors.toml")
end

--- Read the theme and apply it.
---@param live? boolean Neovim is running with another theme
function M.apply(live)
  state.signature = signature()
  state.spec = read_spec()
  local spec = state.spec
  local name = spec.colorscheme or FALLBACK
  local light ---@type boolean? unknown: the colorscheme decides, or else the terminal

  if name == "aether" then
    light = require("weld.theme.aether").is_light(vim.tbl_get(spec.plugins, "aether", "opts", "colors") or {})
  else
    for _, plugin in pairs(spec.plugins) do
      -- a colorscheme that is already there does not load its plugin, unless the plugin itself starts with Neovim
      if plugin.lazy == false or loaded[plugin.name] or not available(name) then
        local absent = missing(plugin)
        if #absent > 0 then
          clone(absent, function()
            if state.spec.colorscheme == spec.colorscheme then
              M.apply(true)
            end
          end)
        else
          local ok, err = pcall(load, plugin, find(plugin))
          if not ok then
            vim.notify(err, vim.log.levels.ERROR, { title = "Theme" })
          end
        end
      end
    end
    if not available(name) then
      name = FALLBACK
      light = require("weld.bridge").load_theme(state.path).is_light
    end
  end

  if live then
    vim.cmd("highlight clear")
    vim.cmd("syntax reset")
  end
  if live or light ~= nil then
    vim.o.background = light and "light" or "dark"
  end
  local ok, err = pcall(vim.cmd.colorscheme, name)
  if not ok then
    vim.notify(err, vim.log.levels.ERROR, { title = "Theme" })
    vim.cmd.colorscheme(FALLBACK)
  end
  transparent()
  if live then
    api.nvim_exec_autocmds("ColorScheme", { modeline = false })
    api.nvim_exec_autocmds("VimEnter", { modeline = false })
    vim.cmd("redraw!")
  end
end

-- Watching ----------------------------------------------------------------------------------------

function M.stop()
  for _, handle in ipairs(state.watchers) do
    handle:close()
  end
  state.watchers = {}
  if state.timer then
    state.timer:close()
    state.timer = nil
  end
end

-- Omarchy replaces the theme directory, so its parent is watched too.
local function watch()
  M.stop()
  local theme = vim.fs.dirname(state.path)
  state.timer = assert(uv.new_timer())
  for _, dir in ipairs({ vim.fs.dirname(theme), theme }) do
    local handle = assert(uv.new_fs_event())
    state.watchers[#state.watchers + 1] = handle
    handle:start(dir, {}, function()
      state.timer:start(
        DEBOUNCE_MS,
        0,
        vim.schedule_wrap(function()
          if state.timer then
            watch()
            if signature() ~= state.signature and signature() ~= "|" then
              M.apply(true)
            end
          end
        end)
      )
    end)
  end
end

function M.setup(opts)
  opts = opts or {}
  if opts.path then
    state.path = fn.expand(opts.path)
  end
  if opts.transparent ~= nil then
    state.transparent = opts.transparent
  end

  local group = api.nvim_create_augroup("weld_theme", { clear = true })
  api.nvim_create_autocmd("ColorSchemePre", {
    group = group,
    callback = function(ev)
      if available(ev.match) then
        return
      end
      for _, file in ipairs(M.colorschemes()) do
        if vim.fs.basename(file):gsub("%.%w+$", "") == ev.match then
          local dir = vim.fs.dirname(vim.fs.dirname(file))
          local name = vim.fs.basename(dir)
          local dependencies = name == "hackerman.nvim" and { "bjarneo/aether.nvim" } or nil
          return load(state.spec.plugins[name] or normalize({ name = name, dependencies = dependencies }), dir)
        end
      end
    end,
  })

  M.apply()
  if opts.watch ~= false then
    watch()
  end
  api.nvim_create_autocmd("VimLeavePre", { group = group, callback = M.stop })

  api.nvim_create_user_command("WeldThemeReload", function()
    M.apply(true)
  end, { desc = "Reload the Omarchy theme" })

  api.nvim_create_user_command("WeldThemeInfo", function()
    local text = ("%s (%s) from %s"):format(vim.g.colors_name, vim.o.background, vim.fs.dirname(state.path))
    vim.notify(text, vim.log.levels.INFO, { title = "Theme" })
  end, { desc = "Show the active theme" })
end

return M
