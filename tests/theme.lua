-- Omarchy's theme applied with the colorscheme plugin it names: options, clone, fallback, live switch, :colorscheme.
-- Run: tests/run.sh theme
local api, fn = vim.api, vim.fn
dofile(fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/clipboard.lua")
local dir = fn.tempname()
vim.env.XDG_DATA_HOME = dir .. "/data"
local lazy, own = fn.stdpath("data") .. "/lazy", fn.stdpath("data") .. "/weld/themes"
local theme = require("weld.theme")

local function eq(want, got, what)
  assert(vim.deep_equal(want, got), ("%s: expected %s, got %s"):format(what, vim.inspect(want), vim.inspect(got)))
end
local function wait(what, cond)
  assert(vim.wait(5000, cond, 10), "timed out: " .. what)
end
local function write(path, text)
  fn.mkdir(fn.fnamemodify(path, ":h"), "p")
  fn.writefile(vim.split(text, "\n"), path)
end
local function color(name, attr)
  local value = api.nvim_get_hl(0, { name = name, link = false })[attr or "fg"]
  return value and ("#%06x"):format(value)
end
local function git(cwd, ...)
  local result = vim.system({ "git", "-c", "user.name=t", "-c", "user.email=t@t", ... }, { cwd = cwd }):wait()
  assert(result.code == 0, result.stderr)
end

-- A colorscheme plugin whose colours come from setup(), like the real ones.
local function plugin(path, name)
  write(path .. "/lua/" .. name .. "/init.lua", 'local M = { opts = {} }\nfunction M.setup(o) M.opts = o end\nreturn M')
  write(path .. "/colors/" .. name .. ".lua", ([[
    vim.cmd("hi clear")
    vim.g.colors_name = "%s"
    local opts = require("%s").opts
    if opts.light then vim.o.background = "light" end
    vim.api.nvim_set_hl(0, "Normal", { fg = "#111111", bg = not opts.clear and "#222222" or nil })
    vim.api.nvim_set_hl(0, "String", { fg = opts.string or "#333333" })
    vim.api.nvim_set_hl(0, "FlashLabel", { fg = "#444444" })
  ]]):format(name, name))
end
local function origin(path, url)
  write(path .. "/.git/config", '[remote "origin"]\n\turl = ' .. url)
end
-- As Omarchy does it: the new directory takes the old one's place.
local function set_theme(spec, background)
  write(dir .. "/current/next/neovim.lua", "return " .. spec)
  write(dir .. "/current/next/colors.toml", ('background = "%s"\nforeground = "#eeeeee"\ncolor4 = "#0000ff"'):format(background or "#101010"))
  fn.delete(dir .. "/current/theme", "rf")
  assert(vim.uv.fs_rename(dir .. "/current/next", dir .. "/current/theme"))
end
local function lazyvim(name)
  return ('{ "LazyVim/LazyVim", opts = { colorscheme = "%s" } }'):format(name)
end

plugin(lazy .. "/fake.nvim", "fake")
origin(lazy .. "/fake.nvim", "https://github.com/me/fake.nvim.git")
write(lazy .. "/fake.nvim/lua/lualine/themes/fake.lua", 'return { normal = { a = { fg = "#aaaaaa", bg = "#bbbbbb" }, b = {}, c = {} } }')

-- Startup: options reach setup(), the background goes, what the plugin leaves out gets the usual links.
set_theme('{ { "me/fake.nvim", opts = { string = "#00ff00" } }, ' .. lazyvim("fake") .. " }")
theme.setup({ path = dir .. "/current/theme/colors.toml" })
eq("fake", vim.g.colors_name, "colorscheme")
eq("#00ff00", color("String"), "opts")
eq(nil, color("Normal", "bg"), "transparent")
eq("#111111", color("Normal"), "foreground kept")
eq("PmenuKind", api.nvim_get_hl(0, { name = "BlinkCmpKind" }).link, "default link")
require("weld.statusline").render()
eq("#bbbbbb", color("WeldIslandnormal"), "the plugin's lualine theme")

-- Live, same plugin with other options: loaded again, and a light theme sets the background itself.
set_theme('{ { "me/fake.nvim", opts = { string = "#ff0000", light = true } }, ' .. lazyvim("fake") .. " }")
wait("live switch", function()
  return color("String") == "#ff0000"
end)
eq("light", vim.o.background, "background")
eq(nil, color("Normal", "bg"), "transparent after a switch")
eq("PmenuKind", api.nvim_get_hl(0, { name = "BlinkCmpKind" }).link, "default link after a switch")
eq(0x222222, theme.background(), "the colorscheme's own background")

-- A theme that is transparent by itself: the terminal's background, which is the palette's.
set_theme('{ { "me/fake.nvim", opts = { string = "#ff00ff", clear = true } }, ' .. lazyvim("fake") .. " }", "#1e1e2e")
wait("transparent theme", function()
  return color("String") == "#ff00ff"
end)
eq(0x1e1e2e, theme.background(), "the terminal's background")

-- Another repository of the same name is not the plugin: ours is cloned, aether's rules hold meanwhile.
plugin(dir .. "/upstream", "other")
git(dir .. "/upstream", "init", "-q")
git(dir .. "/upstream", "add", ".")
git(dir .. "/upstream", "commit", "-qm", "x")
plugin(lazy .. "/other.nvim", "wrong")
origin(lazy .. "/other.nvim", "https://github.com/someone/other.nvim")
local url = vim.uri_from_fname(dir .. "/upstream")
set_theme(('{ { name = "other.nvim", url = "%s", opts = { string = "#0000ff" } }, %s }'):format(url, lazyvim("other")))
wait("fallback", function()
  return vim.g.colors_name == "weld-omarchy"
end)
eq("dark", vim.o.background, "background of a dark palette")
eq("#eeeeee", color("Normal"), "the theme's palette")
wait("clone", function()
  return vim.g.colors_name == "other"
end)
eq("#0000ff", color("String"), "opts after cloning")
eq(1, fn.isdirectory(own .. "/other.nvim/lua"), "cloned into weld's folder")
eq({ "other.nvim" }, fn.readdir(own), "no leftovers")

-- Nothing to clone from: a warning, and aether's rules stay.
local warned
local notify = vim.notify
vim.notify = function(message, level) ---@diagnostic disable-line: duplicate-set-field
  warned = warned or level == vim.log.levels.WARN and message
end
set_theme(('{ { name = "gone.nvim", url = "file://%s/gone" }, %s }'):format(dir, lazyvim("gone")), "#fafafa")
wait("warning", function()
  return warned
end)
vim.notify = notify
assert(warned:find("gone.nvim", 1, true), warned)
eq("weld-omarchy", vim.g.colors_name, "offline")
eq("light", vim.o.background, "background of a light palette")
eq({ "other.nvim" }, fn.readdir(own), "no leftovers after a failure")

-- aether's own palette from the spec, without the plugin.
set_theme('{ { "omacom/aether.nvim", name = "aether", opts = { colors = { bg = "#000000", fg = "#abcdef" } } }, ' .. lazyvim("aether") .. " }")
wait("aether", function()
  return vim.g.colors_name == "aether"
end)
eq("#abcdef", color("Normal"), "aether palette")

-- :colorscheme finds plugins that are only on disk.
plugin(lazy .. "/third.nvim", "third")
local names = vim.tbl_map(function(file)
  return fn.fnamemodify(file, ":t:r")
end, theme.colorschemes())
assert(vim.list_contains(names, "third") and not vim.list_contains(names, "fake"), vim.inspect(names))
vim.cmd.colorscheme("third")
eq("third", vim.g.colors_name, "a plugin from disk")
eq("#222222", color("Normal", "bg"), "only Omarchy's themes are made transparent")

theme.stop()
fn.delete(dir, "rf")
print("theme: ok")
