local M = {}

local api = vim.api
local uv = vim.uv

local HOST = "127.0.0.1"
local MAX_HEADER_BYTES = 16384
local RELOAD_ENDPOINT = "/__weld_reload"

local RELOAD_SCRIPT = table.concat({
  "<script>",
  "(() => {",
  '  const es = new EventSource("' .. RELOAD_ENDPOINT .. '");',
  "  es.onmessage = (e) => {",
  '    if (e.data === "reload") window.location.reload();',
  "  };",
  "})();",
  "</script>",
}, "\n")

local MIME_TYPES = {
  html = "text/html; charset=utf-8",
  htm = "text/html; charset=utf-8",
  css = "text/css; charset=utf-8",
  js = "application/javascript; charset=utf-8",
  mjs = "application/javascript; charset=utf-8",
  cjs = "application/javascript; charset=utf-8",
  json = "application/json; charset=utf-8",
  map = "application/json; charset=utf-8",
  svg = "image/svg+xml",
  png = "image/png",
  jpg = "image/jpeg",
  jpeg = "image/jpeg",
  gif = "image/gif",
  webp = "image/webp",
  ico = "image/x-icon",
  avif = "image/avif",
  woff = "font/woff",
  woff2 = "font/woff2",
  ttf = "font/ttf",
  otf = "font/otf",
  wasm = "application/wasm",
  xml = "application/xml; charset=utf-8",
  txt = "text/plain; charset=utf-8",
  md = "text/plain; charset=utf-8",
  pdf = "application/pdf",
  mp3 = "audio/mpeg",
  wav = "audio/wav",
  ogg = "audio/ogg",
  mp4 = "video/mp4",
  webm = "video/webm",
}

local STATUS_TEXT = {
  [200] = "OK",
  [400] = "Bad Request",
  [403] = "Forbidden",
  [404] = "Not Found",
  [405] = "Method Not Allowed",
  [431] = "Request Header Fields Too Large",
  [500] = "Internal Server Error",
}

local config = {
  port = 5500,
  max_port_tries = 20,
  open_browser = true,
  debounce = 80,
  ignore = { ".git", "node_modules", "target" },
}

local state = nil

local function count_keys(tbl)
  local n = 0
  if not tbl then
    return 0
  end
  for _ in pairs(tbl) do
    n = n + 1
  end
  return n
end

local function safe_close(handle)
  if handle and not handle:is_closing() then
    pcall(function()
      if handle.stop then
        handle:stop()
      end
    end)
    pcall(function()
      if handle.read_stop then
        handle:read_stop()
      end
    end)
    pcall(function()
      handle:close()
    end)
  end
end

local function build_ignore_set(list)
  local set = {}
  for _, name in ipairs(list or {}) do
    set[name] = true
  end
  return set
end

local function is_within_root(root_real, candidate_real)
  if not root_real or not candidate_real then
    return false
  end
  if candidate_real == root_real then
    return true
  end
  local prefix = root_real == "/" and "/" or (root_real .. "/")
  return candidate_real:sub(1, #prefix) == prefix
end

local function resolve_dir(dir)
  if dir and dir ~= "" then
    return vim.fn.fnamemodify(dir, ":p")
  end
  local bufname = api.nvim_buf_get_name(0)
  if bufname and bufname ~= "" and not bufname:match("^%a+://") then
    local bufdir = vim.fs.dirname(bufname)
    if bufdir and bufdir ~= "" then
      local st = uv.fs_stat(bufdir)
      if st and st.type == "directory" then
        return bufdir
      end
    end
  end
  local ok, root = pcall(function()
    return require("weld.root").get()
  end)
  if ok and root and root ~= "" then
    return root
  end
  return uv.cwd() or vim.fn.getcwd()
end

local function url_decode(str)
  local ok = true
  local decoded = str:gsub("%%(%x%x)", function(hex)
    local byte = tonumber(hex, 16)
    if byte == 0 then
      ok = false
      return ""
    end
    return string.char(byte)
  end)
  if not ok or decoded:find("\0", 1, true) then
    return nil
  end
  return decoded
end

local function sanitize_path(raw_target)
  local path = raw_target:match("^([^?#]*)") or ""
  path = url_decode(path)
  if not path then
    return nil, 400
  end
  if path:find("\\", 1, true) then
    return nil, 403
  end
  if path == "" or path:sub(1, 1) ~= "/" then
    return nil, 400
  end

  local parts = {}
  for seg in path:gmatch("[^/]+") do
    if seg == "." then
      -- ignore current dir segment
    elseif seg == ".." then
      if #parts == 0 then
        return nil, 403
      end
      table.remove(parts)
    else
      parts[#parts + 1] = seg
    end
  end

  return table.concat(parts, "/"), nil
end

local function mime_for(path)
  local ext = path:match("%.([^./]+)$")
  if not ext then
    return "application/octet-stream"
  end
  return MIME_TYPES[ext:lower()] or "application/octet-stream"
end

local function inject_reload_script(html)
  local lower = html:lower()
  local last_pos
  local init = 1
  while true do
    local s = lower:find("</body>", init, true)
    if not s then
      break
    end
    last_pos = s
    init = s + 7
  end
  if last_pos then
    return html:sub(1, last_pos - 1) .. "\n" .. RELOAD_SCRIPT .. "\n" .. html:sub(last_pos)
  end
  return html .. "\n" .. RELOAD_SCRIPT .. "\n"
end

local function read_file_bytes(path)
  local fd, open_err = uv.fs_open(path, "r", 438)
  if not fd then
    return nil, open_err
  end
  local st, stat_err = uv.fs_fstat(fd)
  if not st then
    uv.fs_close(fd)
    return nil, stat_err
  end
  local size = st.size or 0
  if size == 0 then
    uv.fs_close(fd)
    return ""
  end
  local chunks = {}
  local offset = 0
  while offset < size do
    local data, read_err = uv.fs_read(fd, math.min(65536, size - offset), offset)
    if not data then
      uv.fs_close(fd)
      return nil, read_err
    end
    if #data == 0 then
      break
    end
    chunks[#chunks + 1] = data
    offset = offset + #data
  end
  uv.fs_close(fd)
  return table.concat(chunks)
end

local function close_client(s, client)
  if s then
    s.clients[client] = nil
    s.sse_clients[client] = nil
  end
  safe_close(client)
end

local function send_response(s, client, status, content_type, body, head_only)
  if not client or client:is_closing() then
    return
  end
  body = body or ""
  local reason = STATUS_TEXT[status] or "OK"
  local headers = table.concat({
    string.format("HTTP/1.1 %d %s", status, reason),
    "Content-Type: " .. (content_type or "text/plain; charset=utf-8"),
    "Content-Length: " .. tostring(#body),
    "Cache-Control: no-cache, no-store, must-revalidate",
    "Connection: close",
    "",
    "",
  }, "\r\n")

  local payload = head_only and headers or (headers .. body)
  client:write(payload, function()
    close_client(s, client)
  end)
end

local function send_error(s, client, status, head_only)
  local reason = STATUS_TEXT[status] or "Error"
  send_response(s, client, status, "text/plain; charset=utf-8", string.format("%d %s\n", status, reason), head_only)
end

local function handle_sse(s, client)
  s.clients[client] = nil
  s.sse_clients[client] = true

  local headers = table.concat({
    "HTTP/1.1 200 OK",
    "Content-Type: text/event-stream",
    "Cache-Control: no-cache, no-store, must-revalidate",
    "Connection: keep-alive",
    "X-Accel-Buffering: no",
    "",
    ": connected\n\n",
  }, "\r\n")

  client:write(headers, function(err)
    if err then
      close_client(s, client)
    end
  end)
end

local function handle_request(s, client, raw_request)
  local req_line = raw_request:match("^([^\r\n]+)")
  if not req_line then
    return send_error(s, client, 400, false)
  end

  local method, target = req_line:match("^(%u+)%s+(%S+)%s+HTTP/%d%.%d$")
  if not method or not target then
    return send_error(s, client, 400, false)
  end

  local head_only = (method == "HEAD")
  if method ~= "GET" and not head_only then
    return send_error(s, client, 405, false)
  end

  local clean_target = target:match("^([^?#]*)") or ""
  if clean_target == RELOAD_ENDPOINT then
    if head_only then
      return send_response(s, client, 200, "text/event-stream", "", true)
    end
    return handle_sse(s, client)
  end

  local rel, err_status = sanitize_path(target)
  if err_status then
    return send_error(s, client, err_status, head_only)
  end

  local candidate = rel == "" and s.root_real or (s.root_real .. "/" .. rel)
  local real = uv.fs_realpath(candidate)
  if not real then
    return send_error(s, client, 404, head_only)
  end
  if not is_within_root(s.root_real, real) then
    return send_error(s, client, 403, head_only)
  end

  local st = uv.fs_stat(real)
  if not st then
    return send_error(s, client, 404, head_only)
  end

  if st.type == "directory" then
    local index_real = uv.fs_realpath(real .. "/index.html")
    if not index_real then
      return send_error(s, client, 404, head_only)
    end
    if not is_within_root(s.root_real, index_real) then
      return send_error(s, client, 403, head_only)
    end
    local index_st = uv.fs_stat(index_real)
    if not index_st or index_st.type ~= "file" then
      return send_error(s, client, 404, head_only)
    end
    real = index_real
  elseif st.type ~= "file" then
    return send_error(s, client, 403, head_only)
  end

  local body, read_err = read_file_bytes(real)
  if not body then
    return send_error(s, client, read_err and 500 or 404, head_only)
  end

  local content_type = mime_for(real)
  if content_type:sub(1, 9) == "text/html" then
    body = inject_reload_script(body)
  end

  send_response(s, client, 200, content_type, body, head_only)
end

local function broadcast_reload(s)
  if not s or state ~= s then
    return
  end
  for client in pairs(s.sse_clients) do
    if client:is_closing() then
      s.sse_clients[client] = nil
    else
      client:write("data: reload\n\n", function(err)
        if err then
          close_client(s, client)
        end
      end)
    end
  end
end

local function schedule_reload(s)
  if not s or state ~= s or not s.debounce_timer or s.debounce_timer:is_closing() then
    return
  end
  s.debounce_timer:stop()
  s.debounce_timer:start(s.debounce, 0, function()
    broadcast_reload(s)
  end)
end

local function watch_tree(s, dir_real)
  if not s or state ~= s or not dir_real or s.watchers[dir_real] then
    return
  end
  if not is_within_root(s.root_real, dir_real) then
    return
  end

  local handle = uv.new_fs_event()
  if not handle then
    return
  end

  local ok = pcall(function()
    handle:start(dir_real, {}, function(err, filename)
      if err or state ~= s then
        return
      end
      if filename and s.ignore[filename] then
        return
      end
      if filename and filename ~= "" then
        local child_real = uv.fs_realpath(dir_real .. "/" .. filename)
        if child_real and not s.watchers[child_real] and is_within_root(s.root_real, child_real) then
          local st = uv.fs_stat(child_real)
          if st and st.type == "directory" then
            watch_tree(s, child_real)
          end
        end
      end
      schedule_reload(s)
    end)
  end)

  if not ok then
    safe_close(handle)
    return
  end

  s.watchers[dir_real] = handle

  local scanner = uv.fs_scandir(dir_real)
  if not scanner then
    return
  end
  while true do
    local name, ftype = uv.fs_scandir_next(scanner)
    if not name then
      break
    end
    if not s.ignore[name] then
      local child_path = dir_real .. "/" .. name
      if ftype == "directory" or ftype == "link" or not ftype then
        local child_real = uv.fs_realpath(child_path)
        if child_real and not s.watchers[child_real] and is_within_root(s.root_real, child_real) then
          local st = uv.fs_stat(child_real)
          if st and st.type == "directory" then
            watch_tree(s, child_real)
          end
        end
      end
    end
  end
end

local function bind_server(start_port, max_tries)
  for offset = 0, max_tries - 1 do
    local port = start_port + offset
    local server = uv.new_tcp()
    if not server then
      return nil, nil, "failed to create tcp handle"
    end
    local ok, bind_err = server:bind(HOST, port)
    if ok then
      local sock = server:getsockname()
      return server, (sock and sock.port) or port, nil
    end
    safe_close(server)
    if offset == max_tries - 1 then
      return nil, nil, bind_err or "all ports busy"
    end
  end
  return nil, nil, "all ports busy"
end

local function ensure_leave_autocmd()
  api.nvim_create_autocmd("VimLeavePre", {
    group = api.nvim_create_augroup("WeldLiveServerLeave", { clear = true }),
    callback = function()
      M.stop({ silent = true })
    end,
  })
end

function M.status()
  if not state then
    return { running = false }
  end
  return {
    running = true,
    host = state.host,
    port = state.port,
    url = state.url,
    dir = state.root_real,
    clients = count_keys(state.sse_clients),
    watchers = count_keys(state.watchers),
  }
end

function M.stop(opts)
  opts = opts or {}
  if not state then
    return false
  end
  local s = state
  state = nil

  pcall(api.nvim_del_augroup_by_name, "WeldLiveServerWatch")

  safe_close(s.debounce_timer)
  for _, watcher in pairs(s.watchers) do
    safe_close(watcher)
  end
  s.watchers = {}

  for client in pairs(s.sse_clients) do
    safe_close(client)
  end
  s.sse_clients = {}

  for client in pairs(s.clients) do
    safe_close(client)
  end
  s.clients = {}

  safe_close(s.server)

  if not opts.silent then
    vim.notify(string.format("Live Server stopped (%s)", s.url), vim.log.levels.INFO, { title = "weld" })
  end
  return true
end

function M.start(opts)
  opts = opts or {}
  if state then
    M.stop()
  end

  local dir = resolve_dir(opts.dir)
  local root_real = dir and uv.fs_realpath(dir)
  local root_st = root_real and uv.fs_stat(root_real)
  if not root_real or not root_st or root_st.type ~= "directory" then
    local msg = "Live Server: invalid directory: " .. tostring(dir)
    vim.notify(msg, vim.log.levels.ERROR, { title = "weld" })
    return nil, msg
  end

  local start_port = tonumber(opts.port) or config.port
  local max_tries = tonumber(opts.max_port_tries) or config.max_port_tries
  local server, port, bind_err = bind_server(start_port, max_tries)
  if not server then
    local msg = string.format("Live Server: could not bind %s:%d..%d (%s)", HOST, start_port, start_port + max_tries - 1, tostring(bind_err))
    vim.notify(msg, vim.log.levels.ERROR, { title = "weld" })
    return nil, msg
  end

  local ignore_list = vim.list_extend(vim.deepcopy(config.ignore), opts.ignore or {})
  local s = {
    host = HOST,
    port = port,
    url = string.format("http://%s:%d", HOST, port),
    root_real = root_real,
    server = server,
    clients = {},
    sse_clients = {},
    watchers = {},
    debounce = tonumber(opts.debounce) or config.debounce,
    debounce_timer = uv.new_timer(),
    ignore = build_ignore_set(ignore_list),
  }

  local listen_ok, listen_err = server:listen(128, function(err)
    if err or state ~= s then
      return
    end
    local client = uv.new_tcp()
    if not client then
      return
    end
    if not server:accept(client) then
      safe_close(client)
      return
    end
    s.clients[client] = true

    local buffer = ""
    local handled = false

    client:read_start(function(read_err, chunk)
      if read_err or not chunk then
        close_client(s, client)
        return
      end
      if handled then
        return
      end
      buffer = buffer .. chunk
      if #buffer > MAX_HEADER_BYTES then
        handled = true
        send_error(s, client, 431, false)
        return
      end
      local header_end = buffer:find("\r\n\r\n", 1, true)
      if header_end then
        handled = true
        handle_request(s, client, buffer:sub(1, header_end))
      end
    end)
  end)

  if not listen_ok then
    safe_close(s.debounce_timer)
    safe_close(server)
    local msg = "Live Server: listen failed: " .. tostring(listen_err)
    vim.notify(msg, vim.log.levels.ERROR, { title = "weld" })
    return nil, msg
  end

  state = s
  ensure_leave_autocmd()
  watch_tree(s, root_real)

  api.nvim_create_autocmd("BufWritePost", {
    group = api.nvim_create_augroup("WeldLiveServerWatch", { clear = true }),
    callback = function(ev)
      if state ~= s or not ev.file or ev.file == "" then
        return
      end
      local file_real = uv.fs_realpath(ev.file)
      if file_real and is_within_root(s.root_real, file_real) then
        schedule_reload(s)
      end
    end,
  })

  vim.notify(string.format("Live Server running at %s (%s)", s.url, s.root_real), vim.log.levels.INFO, { title = "weld" })

  local open_browser = opts.open_browser
  if open_browser == nil then
    open_browser = config.open_browser
  end
  if open_browser and vim.ui and vim.ui.open then
    pcall(vim.ui.open, s.url)
  end

  return M.status()
end

function M.toggle(opts)
  if state then
    M.stop()
    return M.status()
  end
  return M.start(opts)
end

function M.setup(opts)
  if type(opts) == "table" then
    config = vim.tbl_deep_extend("force", config, opts)
  end

  vim.keymap.set("n", "<leader>ls", function()
    M.start()
  end, { desc = "Start Live Server" })
  vim.keymap.set("n", "<leader>lx", function()
    M.stop()
  end, { desc = "Stop Live Server" })
  vim.keymap.set("n", "<leader>lt", function()
    M.toggle()
  end, { desc = "Toggle Live Server" })

  api.nvim_create_user_command("WeldLiveServerStart", function(cmd)
    M.start({ dir = cmd.args ~= "" and cmd.args or nil })
  end, { nargs = "?", complete = "dir", desc = "Start native Live Server" })

  api.nvim_create_user_command("WeldLiveServerStop", function()
    M.stop()
  end, { desc = "Stop native Live Server" })

  api.nvim_create_user_command("WeldLiveServerToggle", function(cmd)
    M.toggle({ dir = cmd.args ~= "" and cmd.args or nil })
  end, { nargs = "?", complete = "dir", desc = "Toggle native Live Server" })

  ensure_leave_autocmd()
  return M
end

return M
