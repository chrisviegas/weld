-- Small HTTP/1.1 server on 127.0.0.1 for the browser previews (live server, markdown preview).
local M = {}

local uv = vim.uv
local HOST = "127.0.0.1"
local CHUNK = 65536
local MAX_REQUEST = 16384

local MIME = {
  html = "text/html; charset=utf-8", htm = "text/html; charset=utf-8", css = "text/css; charset=utf-8",
  js = "application/javascript; charset=utf-8", mjs = "application/javascript; charset=utf-8",
  json = "application/json; charset=utf-8", xml = "application/xml; charset=utf-8",
  txt = "text/plain; charset=utf-8", md = "text/plain; charset=utf-8", wasm = "application/wasm",
  pdf = "application/pdf", svg = "image/svg+xml", png = "image/png", jpg = "image/jpeg", jpeg = "image/jpeg",
  gif = "image/gif", ico = "image/x-icon", webp = "image/webp", avif = "image/avif", bmp = "image/bmp",
  woff = "font/woff", woff2 = "font/woff2", ttf = "font/ttf", otf = "font/otf", mp3 = "audio/mpeg",
  wav = "audio/wav", ogg = "audio/ogg", mp4 = "video/mp4", webm = "video/webm",
}

local REASON = {
  [200] = "OK", [301] = "Moved Permanently", [400] = "Bad Request", [403] = "Forbidden", [404] = "Not Found",
  [405] = "Method Not Allowed", [431] = "Request Header Fields Too Large", [500] = "Internal Server Error",
}

function M.mime(path)
  local ext = path:match("%.([^./]+)$")
  return ext and MIME[ext:lower()] or "application/octet-stream"
end

function M.escape(text)
  return (text:gsub('[&<>"]', { ["&"] = "&amp;", ["<"] = "&lt;", [">"] = "&gt;", ['"'] = "&quot;" }))
end

function M.decode(text)
  return (text:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

---Connections in use, with the server they belong to. A closed handle must not be touched again,
---so every use checks here first.
---@type table<uv.uv_tcp_t, { server: table, stream?: any }>
local open = {}

local function close(sock)
  if open[sock] then
    open[sock] = nil
    sock:close()
  end
end

local function finish(sock)
  if open[sock] then
    -- the client may be gone already: then there is nothing to flush
    pcall(sock.shutdown, sock, function()
      close(sock)
    end)
  end
end

---`callback(ok)` runs once, also when the client is gone.
local function write(sock, data, callback)
  callback = callback or function() end
  if not open[sock] then
    return callback(false)
  end
  sock:write(data, function(err)
    if err then
      close(sock)
    end
    callback(not err)
  end)
end

local function head(status, headers)
  local lines = { ("HTTP/1.1 %d %s"):format(status, REASON[status]) }
  for name, value in pairs(headers) do
    lines[#lines + 1] = name .. ": " .. value
  end
  return table.concat(lines, "\r\n") .. "\r\n\r\n"
end

function M.respond(sock, status, kind, body, extra)
  local headers = vim.tbl_extend("force", {
    ["Content-Type"] = kind,
    ["Content-Length"] = #body,
    ["Cache-Control"] = "no-cache",
    Connection = "close",
  }, extra or {})
  write(sock, head(status, headers) .. body, function()
    finish(sock)
  end)
end

function M.error(sock, status)
  local text = ("%d %s"):format(status, REASON[status])
  M.respond(sock, status, MIME.html, ("<html><body><h1>%s</h1></body></html>"):format(text))
end

---Send a file in chunks; `transform` gets the whole text first (for small files such as pages).
function M.file(sock, path, transform)
  uv.fs_open(path, "r", 438, function(open_err, fd)
    if open_err then
      return M.error(sock, 500)
    end
    local function done()
      uv.fs_close(fd)
    end
    uv.fs_fstat(fd, function(stat_err, stat)
      if stat_err or stat.type ~= "file" then
        return done(M.error(sock, stat_err and 500 or 404))
      end
      if transform then
        return uv.fs_read(fd, stat.size, 0, function(err, data)
          done()
          if err then
            return M.error(sock, 500)
          end
          M.respond(sock, 200, M.mime(path), transform(data))
        end)
      end
      local offset = 0
      local function next_chunk()
        uv.fs_read(fd, math.min(CHUNK, stat.size - offset), offset, function(err, data)
          if err or not data or data == "" then
            return done(finish(sock))
          end
          offset = offset + #data
          write(sock, data, function(ok)
            if ok then
              next_chunk()
            else
              done()
            end
          end)
        end)
      end
      local headers = {
        ["Content-Type"] = M.mime(path),
        ["Content-Length"] = stat.size,
        ["Cache-Control"] = "no-cache",
        Connection = "close",
      }
      write(sock, head(200, headers), function(ok)
        if ok then
          next_chunk()
        else
          done()
        end
      end)
    end)
  end)
end

---Listen on `port`, or on the first free one of the 20 that follow it.
---`handler(server, sock, request)` runs in a libuv callback; request = { path, host }.
function M.serve(port, handler)
  local server = {}

  ---Turn the connection into an event stream that `broadcast` writes to, for one `topic` or for all.
  function server.stream(sock, topic)
    if open[sock] then
      open[sock].stream = topic or true
    end
    write(sock, head(200, {
      ["Content-Type"] = "text/event-stream",
      ["Cache-Control"] = "no-cache",
      Connection = "keep-alive",
    }) .. "retry: 1000\n\n")
  end

  function server.send(sock, event, data)
    write(sock, ("event: %s\ndata: %s\n\n"):format(event, data))
  end

  function server.broadcast(event, data, topic)
    for sock, conn in pairs(open) do
      if conn.server == server and conn.stream == (topic or true) then
        server.send(sock, event, data)
      end
    end
  end

  function server.close()
    for sock, conn in pairs(open) do
      if conn.server == server then
        close(sock)
      end
    end
    server.handle:close()
  end

  local function accept(err)
    local sock = not err and uv.new_tcp()
    if not sock then
      return
    end
    open[sock] = { server = server }
    if not server.handle:accept(sock) then
      return close(sock)
    end
    local buffer, handled = "", false
    sock:read_start(function(read_err, data)
      if read_err or not data then
        return close(sock)
      end
      if handled then
        return
      end
      buffer = buffer .. data
      if not buffer:find("\r\n\r\n", 1, true) then
        if #buffer > MAX_REQUEST then
          handled = true
          M.error(sock, 431)
        end
        return
      end
      handled = true
      local method, target = buffer:match("^(%u+) (%S+) HTTP/")
      if not method then
        M.error(sock, 400)
      elseif method ~= "GET" then
        M.error(sock, 405)
      else
        local host = buffer:lower():match("\r\nhost:%s*([^\r:]*)")
        handler(server, sock, { path = target:gsub("[?#].*$", ""), host = host })
      end
    end)
  end

  local err
  for candidate = port, port + 20 do
    local handle = assert(uv.new_tcp())
    local ok
    ok, err = handle:bind(HOST, candidate)
    if ok then
      -- a busy port is only reported here
      ok, err = handle:listen(128, accept)
    end
    if ok then
      server.handle, server.port = handle, candidate
      return server
    end
    handle:close()
  end
  return nil, err
end

return M
