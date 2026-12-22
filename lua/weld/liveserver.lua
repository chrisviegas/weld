-- Live server for static sites, after live-server.nvim with the user's options: port 5500, 120 ms debounce,
-- stylesheets swapped without a page reload. Sub directories are watched too, so saving styles/*.css reloads.
local M = {}

local http = require("weld.http")
local uv = vim.uv

local PORT = 5500
local DEBOUNCE_MS = 120
local SKIPPED_DIRS = { [".git"] = true, node_modules = true }

local INJECT = '<script src="/__live/script.js"></script>'
local CLIENT_JS = [[
new EventSource("/__live/events").addEventListener("reload", (e) => {
  if (!JSON.parse(e.data).css) return location.reload();
  for (const link of document.querySelectorAll('link[rel="stylesheet"]')) {
    const url = new URL(link.href);
    url.searchParams.set("_lr", Date.now());
    link.href = url;
  }
});
]]

---@type table<string, table> running servers by the directory they were started for
local instances = {}

local function notify(message, level)
  vim.notify("[live-server]: " .. message, level or vim.log.levels.INFO)
end

local function fire(event, data)
  vim.api.nvim_exec_autocmds("User", { pattern = event, data = data })
end

local function inject(html)
  local at = html:lower():find("</body>", 1, true) or #html + 1
  return html:sub(1, at - 1) .. INJECT .. "\n" .. html:sub(at)
end

local function list_dir(sock, dir, url, is_root)
  uv.fs_scandir(dir, function(err, scan)
    if err then
      return http.error(sock, 500)
    end
    local dirs, files = {}, {}
    for name, kind in uv.fs_scandir_next, scan do
      table.insert(kind == "directory" and dirs or files, kind == "directory" and name .. "/" or name)
    end
    table.sort(dirs)
    table.sort(files)
    local items = is_root and {} or { '<li><a href="../">../</a></li>' }
    for _, name in ipairs(vim.list_extend(dirs, files)) do
      local href = name:gsub("[^%w/._~-]", function(c)
        return ("%%%02X"):format(c:byte())
      end)
      items[#items + 1] = ('<li><a href="./%s">%s</a></li>'):format(href, http.escape(name))
    end
    local title = "Index of " .. http.escape(http.decode(url))
    http.respond(sock, 200, "text/html; charset=utf-8", table.concat({
      '<html><head><meta charset="utf-8"><title>', title, "</title>",
      "<style>body{font-family:monospace;padding:1em}a{text-decoration:none}a:hover{text-decoration:underline}",
      "li{line-height:1.6}</style></head><body><h1>", title, "</h1><ul>", table.concat(items), "</ul>",
      INJECT, "</body></html>",
    }))
  end)
end

local function handle(root)
  return function(server, sock, request)
    local path = request.path
    if path == "/__live/events" then
      return server.stream(sock)
    elseif path == "/__live/script.js" then
      return http.respond(sock, 200, "application/javascript; charset=utf-8", CLIENT_JS)
    end
    local real = uv.fs_realpath(root .. "/" .. http.decode(path))
    if not real or (real ~= root and not vim.startswith(real, root == "/" and "/" or root .. "/")) then
      return http.error(sock, 404)
    end
    local stat = uv.fs_stat(real)
    if stat and stat.type == "directory" then
      if path:sub(-1) ~= "/" then
        return http.respond(sock, 301, "text/plain", "", { Location = path .. "/" })
      end
      local index = uv.fs_stat(real .. "/index.html")
      if not index or index.type ~= "file" then
        return list_dir(sock, real, path, real == root)
      end
      real = real .. "/index.html"
    end
    http.file(sock, real, http.mime(real):find("^text/html") and inject or nil)
  end
end

local function watch(inst, dir)
  local watcher = not inst.watchers[dir] and not inst.stopped and uv.new_fs_event()
  if not watcher then
    return
  end
  inst.watchers[dir] = watcher
  watcher:start(dir, {}, function(err, name)
    -- Neovim's own write probe and backup, and swap files
    if err or inst.stopped or (name and (name == "4913" or name:find("~$") or name:find("%.sw%a$"))) then
      return
    end
    if name and not SKIPPED_DIRS[name] then
      local stat = uv.fs_stat(dir .. "/" .. name)
      if stat and stat.type == "directory" then
        watch(inst, dir .. "/" .. name)
      elseif inst.watchers[dir .. "/" .. name] then
        inst.watchers[dir .. "/" .. name]:close()
        inst.watchers[dir .. "/" .. name] = nil
      end
    end
    inst.css_only = inst.css_only and name ~= nil and name:find("%.css$") ~= nil
    inst.timer:start(DEBOUNCE_MS, 0, vim.schedule_wrap(function()
      if inst.stopped then
        return
      end
      local css = inst.css_only
      inst.css_only = true
      inst.server.broadcast("reload", vim.json.encode({ css = css }))
      fire("LiveServerReload", { root = inst.root, css_only = css })
    end))
  end)
  uv.fs_scandir(dir, function(err, scan)
    if err then
      return
    end
    for name, kind in uv.fs_scandir_next, scan do
      if kind == "directory" and not SKIPPED_DIRS[name] then
        watch(inst, dir .. "/" .. name)
      end
    end
  end)
end

local function resolve(dir)
  if not dir or dir == "" then
    dir = vim.api.nvim_buf_get_name(0):match("^%a+://(/.*)") or vim.fn.expand("%:p:h")
  end
  return vim.fs.normalize(vim.fn.fnamemodify(vim.fn.expand(dir), ":p"))
end

---The directory of the server that covers `dir`.
local function running(dir)
  while not instances[dir] do
    local parent = vim.fs.dirname(dir)
    if parent == dir then
      return nil
    end
    dir = parent
  end
  return dir
end

---@param opts? { dir?: string, open_browser?: boolean }
function M.start(opts)
  opts = opts or {}
  local dir = resolve(opts.dir)
  if running(dir) then
    return notify("already running")
  end
  local root = uv.fs_realpath(dir)
  if not root then
    return notify("directory does not exist: " .. dir, vim.log.levels.ERROR)
  end
  local server, err = http.serve(PORT, handle(root))
  if not server then
    return notify(err, vim.log.levels.ERROR)
  end
  local inst = { server = server, root = root, watchers = {}, timer = assert(uv.new_timer()), css_only = true }
  instances[dir] = inst
  watch(inst, root)
  notify("started on 127.0.0.1:" .. server.port)
  fire("LiveServerStarted", { port = server.port, root = root })
  if opts.open_browser ~= false then
    vim.ui.open(("http://127.0.0.1:%d/"):format(server.port))
  end
end

local function stop(dir)
  local inst = instances[dir]
  instances[dir] = nil
  inst.stopped = true
  inst.timer:close()
  for _, watcher in pairs(inst.watchers) do
    watcher:close()
  end
  inst.server.close()
  fire("LiveServerStopped", { port = inst.server.port, root = inst.root })
end

---Stop the server that covers `dir`; every server when `dir` is nil.
function M.stop(dir)
  local covering = dir and running(resolve(dir))
  for _, key in ipairs(dir and { covering } or vim.tbl_keys(instances)) do
    stop(key)
    notify("stopped")
  end
end

function M.toggle(dir)
  if running(resolve(dir)) then
    M.stop(dir or "")
  else
    M.start({ dir = dir })
  end
end

function M.status()
  local _, inst = next(instances)
  return {
    running = inst ~= nil,
    url = inst and ("http://127.0.0.1:%d"):format(inst.server.port),
  }
end

function M.setup()
  local function command(name, run)
    vim.api.nvim_create_user_command("LiveServer" .. name, function(cmd)
      run(cmd.args)
    end, { nargs = "?", complete = "dir" })
  end
  local function start(dir)
    M.start({ dir = dir })
  end
  command("Start", start)
  command("Stop", M.stop)
  command("Toggle", M.toggle)
  -- stylua: ignore start
  vim.keymap.set("n", "<leader>ls", function() start() end, { desc = "Start Live Server" })
  vim.keymap.set("n", "<leader>lx", function() M.stop("") end, { desc = "Stop Live Server" })
  vim.keymap.set("n", "<leader>lt", function() M.toggle() end, { desc = "Toggle Live Server" })
  -- stylua: ignore end
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("WeldLiveServer", { clear = true }),
    callback = function()
      vim.iter(vim.tbl_keys(instances)):each(stop)
    end,
  })
end

return M
