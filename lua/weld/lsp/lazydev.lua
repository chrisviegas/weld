-- Derived from lazydev.nvim (Apache-2.0, folke)
-- Keeps lua_ls fast: only the runtime and the modules a buffer mentions become workspace libraries.
local M = {}

local WORDS = {
  ["vim%.uv"] = { "${3rd}/luv/library" },
  ["LazyVim"] = { "LazyVim", "lazy.nvim" },
  ["Snacks"] = { "snacks.nvim" },
}
local PATTERNS = {
  "%-%-%-%s*@module%s*[\"']([%w%.%-_/]*)[\"']",
  "require%s*,?%s*%(?%s*['\"]([%w%.%-_/]*)[\"']",
}

-- Plugins that are installed but not on 'runtimepath'.
local unloaded
local function unloaded_dirs()
  if not unloaded then
    local data = vim.fn.stdpath("data")
    unloaded = vim.fn.glob(data .. "/lazy/*", false, true)
    for _, site in ipairs(vim.list_extend(vim.opt.packpath:get(), { data .. "/site" })) do
      vim.list_extend(unloaded, vim.fn.glob(site .. "/pack/*/opt/*", false, true))
    end
  end
  return unloaded
end

local function folders(client)
  local dirs = vim.tbl_map(function(folder)
    return vim.uri_to_fname(folder.uri)
  end, client.workspace_folders or {})
  return #dirs > 0 and dirs or { client.root_dir }
end

local update = {} -- client ids with a pending notification

local function add(client, path)
  if not path:find("^[/$]") then
    local dirs = vim.list_extend(vim.api.nvim_list_runtime_paths(), unloaded_dirs())
    path = vim.iter(dirs):find(function(dir)
      return vim.fs.basename(dir) == path
    end)
    if not path then
      return
    end
  end
  path = vim.fs.normalize(vim.uv.fs_realpath(path) or path, { expand_env = false })
  if not path:find("/lua/?$") and vim.uv.fs_stat(path .. "/lua") then
    path = path .. "/lua"
  end
  local library = client.settings.Lua.workspace.library
  if vim.list_contains(library, path) or vim.list_contains(folders(client), path) then
    return
  end
  library[#library + 1] = path
  if not update[client.id] then
    update[client.id] = true
    vim.schedule(function()
      update[client.id] = nil
      if not client:is_stopped() then
        client:notify("workspace/didChangeConfiguration", { settings = { Lua = vim.empty_dict() } })
      end
    end)
  end
end

local modules = {}
local function resolve(client, name)
  if modules[name] == nil then
    local found = vim.loader.find(name, { rtp = false, paths = folders(client) })[1]
      or vim.loader.find(name)[1]
      or vim.loader.find(name, { rtp = false, paths = unloaded_dirs() })[1]
    modules[name] = found and (found.modpath:match("^(.-)/lua/") or found.modpath) or false
  end
  if modules[name] then
    add(client, modules[name])
  end
end

local function scan(client, buf, first, last)
  for _, line in ipairs(vim.api.nvim_buf_get_lines(buf, first, last, false)) do
    for word, paths in pairs(WORDS) do
      if line:find(word) then
        for _, path in ipairs(paths) do
          add(client, path)
        end
      end
    end
    for _, pattern in ipairs(PATTERNS) do
      local name = line:match(pattern)
      if name then
        resolve(client, (name:gsub("/", ".")))
        break
      end
    end
  end
end

local attached = {}

function M.attach(client, buf)
  if vim.g.lazydev_enabled == false then
    return
  end
  local lua = client.settings.Lua
  if not lua.workspace.library then
    lua.runtime = { version = "LuaJIT", path = { "?.lua", "?/init.lua" }, pathStrict = true }
    lua.workspace.ignoreDir = { "/lua" }
    lua.workspace.library = {}
    add(client, vim.env.VIMRUNTIME)
  end
  for _, dir in ipairs(folders(client)) do
    add(client, dir)
  end
  if attached[buf] == client.id then
    return
  end
  attached[buf] = client.id
  vim.api.nvim_buf_attach(buf, false, {
    on_lines = function(_, _, _, first, _, last)
      if attached[buf] ~= client.id or client:is_stopped() then
        attached[buf] = attached[buf] ~= client.id and attached[buf] or nil
        return true
      end
      scan(client, buf, first, last)
    end,
    on_detach = function()
      attached[buf] = nil
    end,
    on_reload = function()
      scan(client, buf, 0, -1)
    end,
  })
  scan(client, buf, 0, -1)
end

-- Files inside an open workspace or one of its libraries join it instead of starting another server.
function M.workspace(buf)
  local file = vim.api.nvim_buf_get_name(buf)
  for _, client in ipairs(vim.lsp.get_clients({ name = "lua_ls" })) do
    for _, dir in ipairs(folders(client)) do
      if vim.fs.relpath(dir, file) then
        return dir
      end
    end
    for _, dir in ipairs(vim.tbl_get(client.settings, "Lua", "workspace", "library") or {}) do
      if vim.fs.relpath(dir, file) then
        return client.root_dir
      end
    end
  end
end

function M.info()
  local client = vim.lsp.get_clients({ bufnr = 0, name = "lua_ls" })[1]
  if not client then
    return vim.notify("No LuaLS workspace found.", vim.log.levels.WARN)
  end
  local lines = { "## " .. vim.fn.fnamemodify(client.root_dir or "[single]", ":~") }
  for _, path in ipairs(vim.tbl_get(client.settings, "Lua", "workspace", "library") or {}) do
    lines[#lines + 1] = "- `" .. vim.fn.fnamemodify(path, ":~") .. "`"
  end
  lines[#lines + 1] = "```lua\nsettings = " .. vim.inspect(client.settings) .. "\n```"
  vim.notify(table.concat(lines, "\n"), vim.log.levels.INFO, { title = "LazyDev" })
end

return M
