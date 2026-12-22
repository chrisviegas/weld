-- Native live Markdown preview in browser via libuv HTTP/1.1 + SSE (zero external processes).
local M = {}

local api = vim.api
local uv = vim.uv

local HOST = "127.0.0.1"
local MAX_HEADER_BYTES = 16384
local SSE_ENDPOINT = "/__weld_md_events"

local MIME_TYPES = {
  png = "image/png",
  jpg = "image/jpeg",
  jpeg = "image/jpeg",
  gif = "image/gif",
  webp = "image/webp",
  svg = "image/svg+xml",
  ico = "image/x-icon",
  avif = "image/avif",
  bmp = "image/bmp",
  css = "text/css; charset=utf-8",
  js = "application/javascript; charset=utf-8",
  json = "application/json; charset=utf-8",
  txt = "text/plain; charset=utf-8",
  pdf = "application/pdf",
  mp4 = "video/mp4",
  webm = "video/webm",
  mp3 = "audio/mpeg",
  wav = "audio/wav",
  ogg = "audio/ogg",
  woff = "font/woff",
  woff2 = "font/woff2",
  ttf = "font/ttf",
  otf = "font/otf",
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
  port = 6419,
  max_port_tries = 20,
  open = true,
  debounce = 120,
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

local function hex_to_rgb(hex)
  local r, g, b = tostring(hex or ""):match("^#(%x%x)(%x%x)(%x%x)$")
  if not r then
    return 0, 0, 0
  end
  return tonumber(r, 16), tonumber(g, 16), tonumber(b, 16)
end

local function rgb_to_hex(r, g, b)
  local function clamp(v)
    return math.max(0, math.min(255, math.floor(v + 0.5)))
  end
  return string.format("#%02x%02x%02x", clamp(r), clamp(g), clamp(b))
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

local function escape_html(str)
  return (tostring(str or "")
    :gsub("&", "&amp;")
    :gsub("<", "&lt;")
    :gsub(">", "&gt;")
    :gsub('"', "&quot;")
    :gsub("'", "&#39;"))
end

local function get_palette()
  local ok, theme = pcall(require, "weld.theme")
  if ok and type(theme.palette) == "function" then
    local p = theme.palette()
    if type(p) == "table" and p.background then
      return p
    end
  end
  return {
    accent = "#6e94b2",
    foreground = "#cdcdcd",
    background = "#141415",
    color1 = "#d8647e",
    color2 = "#7fa563",
    color3 = "#f3be7c",
    color4 = "#6e94b2",
    color5 = "#bb9dbd",
    color6 = "#aeaed1",
    color7 = "#cdcdcd",
    color8 = "#606079",
  }
end

local function build_theme_payload()
  local p = get_palette()
  local bg = p.background or "#141415"
  local fg = p.foreground or "#cdcdcd"
  local accent = p.accent or p.color4 or "#6e94b2"
  local is_light = vim.o.background == "light"
  if vim.g.colors_name ~= "weld-omarchy" then
    local r, g, b = hex_to_rgb(bg)
    is_light = (0.299 * r + 0.587 * g + 0.114 * b) > 128
  end

  local vars = {
    ["--bg"] = bg,
    ["--fg"] = fg,
    ["--accent"] = accent,
    ["--accent-soft"] = blend(accent, bg, is_light and 0.12 or 0.18),
    ["--surface"] = blend(fg, bg, is_light and 0.04 or 0.06),
    ["--surface-alt"] = blend(fg, bg, is_light and 0.08 or 0.10),
    ["--border"] = blend(fg, bg, is_light and 0.18 or 0.22),
    ["--muted"] = p.color8 or blend(fg, bg, 0.55),
    ["--color1"] = p.color1 or "#d8647e",
    ["--color2"] = p.color2 or "#7fa563",
    ["--color3"] = p.color3 or "#f3be7c",
    ["--color4"] = p.color4 or "#6e94b2",
    ["--color5"] = p.color5 or "#bb9dbd",
    ["--color6"] = p.color6 or "#aeaed1",
    ["--color7"] = p.color7 or fg,
    ["--color8"] = p.color8 or "#606079",
  }

  return {
    colorScheme = is_light and "light" or "dark",
    vars = vars,
  }
end

local function is_markdown_buf(buf)
  if not buf or not api.nvim_buf_is_valid(buf) then
    return false
  end
  local ft = vim.bo[buf].filetype
  if ft == "markdown" or ft == "mdx" then
    return true
  end
  local name = api.nvim_buf_get_name(buf)
  if name and name ~= "" then
    local lower = name:lower()
    if lower:match("%.md$") or lower:match("%.markdown$") or lower:match("%.mdx$") then
      return true
    end
  end
  return false
end

local function buf_title(buf)
  if not buf or not api.nvim_buf_is_valid(buf) then
    return "Markdown Preview"
  end
  local name = api.nvim_buf_get_name(buf)
  if name and name ~= "" then
    return vim.fn.fnamemodify(name, ":t")
  end
  return "Untitled.md"
end

local function resolve_buf_dir(buf)
  if buf and api.nvim_buf_is_valid(buf) then
    local name = api.nvim_buf_get_name(buf)
    if name and name ~= "" and not name:match("^%a+://") then
      local dir = vim.fs.dirname(name)
      if dir and dir ~= "" then
        local real = uv.fs_realpath(dir)
        local st = real and uv.fs_stat(real)
        if st and st.type == "directory" then
          return real
        end
      end
    end
  end
  local cwd = uv.cwd() or vim.fn.getcwd()
  return cwd and uv.fs_realpath(cwd) or nil
end

local function render_markdown_fragment(buf)
  if not buf or not api.nvim_buf_is_valid(buf) then
    return ""
  end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local markdown_text = table.concat(lines, "\n")

  local ok_bridge, bridge = pcall(require, "weld.bridge")
  if ok_bridge and type(bridge.render_markdown_html) == "function" then
    local ok_render, html = pcall(bridge.render_markdown_html, markdown_text)
    if ok_render and type(html) == "string" then
      return html
    end
  end

  return '<pre class="weld-md-fallback">' .. escape_html(markdown_text) .. "</pre>"
end

local function render_page(buf)
  local title = buf_title(buf)
  local fragment = render_markdown_fragment(buf)
  local theme = build_theme_payload()
  local v = theme.vars

  local css_vars = table.concat({
    "color-scheme: " .. theme.colorScheme .. ";",
    "--bg: " .. v["--bg"] .. ";",
    "--fg: " .. v["--fg"] .. ";",
    "--accent: " .. v["--accent"] .. ";",
    "--accent-soft: " .. v["--accent-soft"] .. ";",
    "--surface: " .. v["--surface"] .. ";",
    "--surface-alt: " .. v["--surface-alt"] .. ";",
    "--border: " .. v["--border"] .. ";",
    "--muted: " .. v["--muted"] .. ";",
    "--color1: " .. v["--color1"] .. ";",
    "--color2: " .. v["--color2"] .. ";",
    "--color3: " .. v["--color3"] .. ";",
    "--color4: " .. v["--color4"] .. ";",
    "--color5: " .. v["--color5"] .. ";",
    "--color6: " .. v["--color6"] .. ";",
    "--color7: " .. v["--color7"] .. ";",
    "--color8: " .. v["--color8"] .. ";",
  }, "\n      ")

  return table.concat({
    "<!DOCTYPE html>",
    '<html lang="en">',
    "<head>",
    '  <meta charset="utf-8">',
    '  <meta name="viewport" content="width=device-width, initial-scale=1">',
    "  <title>" .. escape_html(title) .. " — weld preview</title>",
    "  <style>",
    "    :root {",
    "      " .. css_vars,
    "    }",
    "    *, *::before, *::after { box-sizing: border-box; }",
    "    html, body {",
    "      margin: 0;",
    "      padding: 0;",
    "      background: var(--bg);",
    "      color: var(--fg);",
    '      font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Inter, "Noto Sans", Helvetica, Arial, sans-serif;',
    "      font-size: 16px;",
    "      line-height: 1.65;",
    "      -webkit-font-smoothing: antialiased;",
    "      transition: background-color 140ms ease, color 140ms ease;",
    "    }",
    "    .weld-topbar {",
    "      position: sticky;",
    "      top: 0;",
    "      z-index: 10;",
    "      display: flex;",
    "      align-items: center;",
    "      justify-content: space-between;",
    "      gap: 0.75rem;",
    "      padding: 0.6rem 1.25rem;",
    "      background: var(--surface);",
    "      border-bottom: 1px solid var(--border);",
    "      font-size: 0.85rem;",
    "      color: var(--muted);",
    "    }",
    "    .weld-topbar-title {",
    "      display: inline-flex;",
    "      align-items: center;",
    "      gap: 0.5rem;",
    "      font-weight: 600;",
    "      color: var(--fg);",
    "      overflow: hidden;",
    "      text-overflow: ellipsis;",
    "      white-space: nowrap;",
    "    }",
    "    #status-dot {",
    "      width: 8px;",
    "      height: 8px;",
    "      border-radius: 999px;",
    "      background: var(--color2);",
    "      flex-shrink: 0;",
    "    }",
    '    #status-dot[data-state="reconnecting"] { background: var(--color3); }',
    "    main#content {",
    "      max-width: 860px;",
    "      margin: 0 auto;",
    "      padding: 2.25rem 2rem 5rem;",
    "      word-wrap: break-word;",
    "    }",
    "    #content > :first-child { margin-top: 0; }",
    "    h1, h2, h3, h4, h5, h6 {",
    "      margin: 1.6em 0 0.65em;",
    "      line-height: 1.25;",
    "      font-weight: 650;",
    "      letter-spacing: -0.01em;",
    "    }",
    "    h1 { font-size: 2rem; color: var(--accent); padding-bottom: 0.35em; border-bottom: 1px solid var(--border); }",
    "    h2 { font-size: 1.5rem; color: var(--color2); padding-bottom: 0.25em; border-bottom: 1px solid var(--border); }",
    "    h3 { font-size: 1.25rem; color: var(--color3); }",
    "    h4 { font-size: 1.05rem; color: var(--color5); }",
    "    h5 { font-size: 0.95rem; color: var(--color6); }",
    "    h6 { font-size: 0.9rem; color: var(--muted); }",
    "    p { margin: 0 0 1em; }",
    "    a { color: var(--accent); text-decoration: none; }",
    "    a:hover { text-decoration: underline; }",
    "    hr { border: 0; border-top: 1px solid var(--border); margin: 2rem 0; }",
    "    blockquote {",
    "      margin: 1.1em 0;",
    "      padding: 0.65rem 1.1rem;",
    "      border-left: 4px solid var(--accent);",
    "      background: var(--accent-soft);",
    "      border-radius: 0 6px 6px 0;",
    "      color: var(--fg);",
    "    }",
    "    blockquote > :last-child { margin-bottom: 0; }",
    "    ul, ol { margin: 0 0 1em; padding-left: 1.75em; }",
    "    li { margin: 0.25em 0; }",
    '    li input[type="checkbox"] {',
    "      margin-right: 0.45em;",
    "      accent-color: var(--accent);",
    "      transform: translateY(1px);",
    "    }",
    "    code, pre {",
    '      font-family: "JetBrainsMono Nerd Font", "JetBrains Mono", ui-monospace, SFMono-Regular, Menlo, Consolas, monospace;',
    "      font-size: 0.9em;",
    "    }",
    "    code {",
    "      padding: 0.16em 0.4em;",
    "      background: var(--surface-alt);",
    "      border-radius: 5px;",
    "      color: var(--color2);",
    "    }",
    "    pre {",
    "      margin: 1.1em 0;",
    "      padding: 1rem 1.15rem;",
    "      background: var(--surface);",
    "      border: 1px solid var(--border);",
    "      border-radius: 8px;",
    "      overflow-x: auto;",
    "      line-height: 1.5;",
    "    }",
    "    pre code {",
    "      padding: 0;",
    "      background: transparent;",
    "      border-radius: 0;",
    "      color: var(--fg);",
    "      font-size: 0.88rem;",
    "    }",
    "    pre.weld-md-fallback { white-space: pre-wrap; }",
    "    table {",
    "      width: 100%;",
    "      border-collapse: collapse;",
    "      margin: 1.25em 0;",
    "      display: block;",
    "      overflow-x: auto;",
    "    }",
    "    th, td {",
    "      padding: 0.55rem 0.85rem;",
    "      border: 1px solid var(--border);",
    "      text-align: left;",
    "    }",
    "    thead th {",
    "      background: var(--surface-alt);",
    "      font-weight: 600;",
    "      color: var(--fg);",
    "    }",
    "    tbody tr:nth-child(even) { background: var(--surface); }",
    "    img {",
    "      max-width: 100%;",
    "      height: auto;",
    "      border-radius: 6px;",
    "    }",
    "    del { color: var(--muted); }",
    "    kbd {",
    "      padding: 0.12em 0.4em;",
    "      font-size: 0.82em;",
    "      background: var(--surface-alt);",
    "      border: 1px solid var(--border);",
    "      border-radius: 4px;",
    "    }",
    "    @media (max-width: 640px) {",
    "      main#content { padding: 1.25rem 1rem 3rem; }",
    "    }",
    "  </style>",
    "</head>",
    "<body>",
    '  <header class="weld-topbar">',
    '    <span class="weld-topbar-title"><span id="status-dot" data-state="connected"></span><span id="doc-title">'
      .. escape_html(title)
      .. "</span></span>",
    "    <span>weld live preview</span>",
    "  </header>",
    '  <main id="content">' .. fragment .. "</main>",
    "  <script>",
    "    (() => {",
    '      const content = document.getElementById("content");',
    '      const titleEl = document.getElementById("doc-title");',
    '      const statusEl = document.getElementById("status-dot");',
    "      const root = document.documentElement;",
    '      const es = new EventSource("' .. SSE_ENDPOINT .. '");',
    "      function applyTheme(theme) {",
    "        if (!theme) return;",
    "        if (theme.colorScheme) root.style.colorScheme = theme.colorScheme;",
    "        if (theme.vars) {",
    "          for (const [k, v] of Object.entries(theme.vars)) {",
    "            root.style.setProperty(k, v);",
    "          }",
    "        }",
    "      }",
    '      es.onopen = () => { if (statusEl) statusEl.dataset.state = "connected"; };',
    '      es.onerror = () => { if (statusEl) statusEl.dataset.state = "reconnecting"; };',
    "      es.onmessage = (e) => {",
    "        try {",
    "          const msg = JSON.parse(e.data);",
    '          if (typeof msg.html === "string" && content) {',
    "            const sx = window.scrollX;",
    "            const sy = window.scrollY;",
    "            content.innerHTML = msg.html;",
    "            window.scrollTo(sx, sy);",
    "          }",
    '          if (typeof msg.title === "string") {',
    '            document.title = msg.title + " — weld preview";',
    "            if (titleEl) titleEl.textContent = msg.title;",
    "          }",
    "          if (msg.theme) applyTheme(msg.theme);",
    "        } catch (_) {}",
    "      };",
    "    })();",
    "  </script>",
    "</body>",
    "</html>",
  }, "\n")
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
      -- ignore current directory segment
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
  if state ~= s or not client or client:is_closing() then
    close_client(s, client)
    return
  end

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
  if clean_target == SSE_ENDPOINT then
    if head_only then
      return send_response(s, client, 200, "text/event-stream", "", true)
    end
    return handle_sse(s, client)
  end

  if clean_target == "/" or clean_target == "/index.html" then
    local html = render_page(s.buf)
    return send_response(s, client, 200, "text/html; charset=utf-8", html, head_only)
  end

  -- Serve relative static assets (e.g. images) from the Markdown document's directory with path-traversal protection
  local rel, err_status = sanitize_path(target)
  if err_status then
    return send_error(s, client, err_status, head_only)
  end
  if not s.root_real or rel == "" then
    return send_error(s, client, 404, head_only)
  end

  local candidate = s.root_real .. "/" .. rel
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
  if st.type ~= "file" then
    return send_error(s, client, 403, head_only)
  end

  local body, read_err = read_file_bytes(real)
  if not body then
    return send_error(s, client, read_err and 500 or 404, head_only)
  end

  send_response(s, client, 200, mime_for(real), body, head_only)
end

local function broadcast_update(s)
  if not s or state ~= s or not api.nvim_buf_is_valid(s.buf) then
    return
  end
  if next(s.sse_clients) == nil then
    return
  end

  local ok_json, encoded = pcall(vim.json.encode, {
    html = render_markdown_fragment(s.buf),
    title = buf_title(s.buf),
    theme = build_theme_payload(),
  })
  if not ok_json or type(encoded) ~= "string" then
    return
  end

  local frame = "data: " .. encoded:gsub("[\r\n]", " ") .. "\n\n"
  for client in pairs(s.sse_clients) do
    if client:is_closing() then
      s.sse_clients[client] = nil
    else
      client:write(frame, function(err)
        if err then
          close_client(s, client)
        end
      end)
    end
  end
end

local function schedule_update(s)
  if not s or state ~= s or not s.debounce_timer or s.debounce_timer:is_closing() then
    return
  end
  s.debounce_timer:stop()
  s.debounce_timer:start(s.debounce, 0, function()
    vim.schedule(function()
      broadcast_update(s)
    end)
  end)
end

local function bind_and_listen(start_port, max_tries, on_connection)
  local last_err = "all ports busy"
  for offset = 0, max_tries - 1 do
    local port = start_port + offset
    local server = uv.new_tcp()
    if not server then
      return nil, nil, "failed to create tcp handle"
    end
    local ok, bind_err = server:bind(HOST, port)
    if ok then
      local listen_ok, listen_err = server:listen(128, function(err)
        on_connection(server, err)
      end)
      if listen_ok then
        local sock = server:getsockname()
        return server, (sock and sock.port) or port, nil
      end
      last_err = listen_err or last_err
    else
      last_err = bind_err or last_err
    end
    safe_close(server)
  end
  return nil, nil, last_err
end

local function ensure_leave_autocmd()
  api.nvim_create_autocmd("VimLeavePre", {
    group = api.nvim_create_augroup("WeldMdPreviewLeave", { clear = true }),
    callback = function()
      M.stop({ silent = true })
    end,
  })
end

local function normalize_args(arg1, arg2)
  local buf, opts
  if type(arg1) == "table" then
    opts = arg1
    buf = opts.buf
  else
    buf = arg1
    opts = type(arg2) == "table" and arg2 or {}
  end
  if buf == nil or buf == 0 then
    buf = api.nvim_get_current_buf()
  end
  return buf, opts
end

function M.status()
  if not state then
    return { running = false }
  end
  local buf_valid = state.buf and api.nvim_buf_is_valid(state.buf)
  return {
    running = true,
    host = state.host,
    port = state.port,
    url = state.url,
    buf = state.buf,
    file = buf_valid and api.nvim_buf_get_name(state.buf) or "",
    dir = state.root_real,
    clients = count_keys(state.sse_clients),
  }
end

function M.stop(opts)
  opts = opts or {}
  if not state then
    return false
  end
  local s = state
  state = nil

  pcall(api.nvim_del_augroup_by_name, "WeldMdPreviewActive")

  safe_close(s.debounce_timer)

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
    vim.notify(
      string.format("Markdown preview stopped (%s)", s.url),
      vim.log.levels.INFO,
      { title = "weld.mdpreview" }
    )
  end
  return true
end

function M.start(buf_or_opts, maybe_opts)
  local buf, opts = normalize_args(buf_or_opts, maybe_opts)

  if not is_markdown_buf(buf) then
    if not opts.silent then
      vim.notify(
        "Markdown preview requires a Markdown buffer",
        vim.log.levels.INFO,
        { title = "weld.mdpreview" }
      )
    end
    return nil, "not a markdown buffer"
  end

  if state then
    M.stop({ silent = true })
  end

  local start_port = tonumber(opts.port) or config.port
  local max_tries = tonumber(opts.max_port_tries) or config.max_port_tries

  local s = {
    host = HOST,
    port = nil,
    url = nil,
    buf = buf,
    root_real = resolve_buf_dir(buf),
    server = nil,
    clients = {},
    sse_clients = {},
    debounce = tonumber(opts.debounce) or config.debounce,
    debounce_timer = uv.new_timer(),
  }

  local server, port, bind_err = bind_and_listen(start_port, max_tries, function(srv, err)
    if err or state ~= s then
      return
    end
    local client = uv.new_tcp()
    if not client then
      return
    end
    if not srv:accept(client) then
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
        local raw = buffer:sub(1, header_end)
        vim.schedule(function()
          handle_request(s, client, raw)
        end)
      end
    end)
  end)

  if not server then
    safe_close(s.debounce_timer)
    local msg = string.format(
      "Markdown preview: could not bind %s:%d..%d (%s)",
      HOST,
      start_port,
      start_port + max_tries - 1,
      tostring(bind_err)
    )
    vim.notify(msg, vim.log.levels.ERROR, { title = "weld.mdpreview" })
    return nil, msg
  end

  s.server = server
  s.port = port
  s.url = string.format("http://%s:%d", HOST, port)

  state = s
  ensure_leave_autocmd()

  local group = api.nvim_create_augroup("WeldMdPreviewActive", { clear = true })

  api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "InsertLeave", "BufWritePost" }, {
    group = group,
    buffer = buf,
    callback = function()
      schedule_update(s)
    end,
  })

  api.nvim_create_autocmd("BufFilePost", {
    group = group,
    buffer = buf,
    callback = function()
      s.root_real = resolve_buf_dir(buf)
      schedule_update(s)
    end,
  })

  api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = function()
      schedule_update(s)
    end,
  })

  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = buf,
    callback = function()
      if state == s then
        M.stop({ silent = true })
      end
    end,
  })

  if not opts.silent then
    vim.notify(
      string.format("Markdown preview running at %s (%s)", s.url, buf_title(buf)),
      vim.log.levels.INFO,
      { title = "weld.mdpreview" }
    )
  end

  local should_open = opts.open
  if should_open == nil then
    should_open = opts.open_browser
  end
  if should_open == nil then
    should_open = config.open
  end
  if should_open and vim.ui and vim.ui.open then
    pcall(vim.ui.open, s.url)
  end

  return M.status()
end

function M.toggle(buf_or_opts, maybe_opts)
  local buf, opts = normalize_args(buf_or_opts, maybe_opts)
  if state and (state.buf == buf or not is_markdown_buf(buf)) then
    M.stop(opts)
    return M.status()
  end
  return M.start(buf, opts)
end

function M.setup(opts)
  if type(opts) == "table" then
    config = vim.tbl_deep_extend("force", config, opts)
  end

  vim.keymap.set("n", "<leader>cp", function()
    M.toggle()
  end, { desc = "Toggle Markdown Preview" })

  api.nvim_create_user_command("WeldMarkdownPreview", function()
    M.toggle()
  end, { desc = "Toggle live Markdown browser preview" })

  api.nvim_create_user_command("WeldMarkdownPreviewStop", function()
    M.stop()
  end, { desc = "Stop live Markdown browser preview" })

  ensure_leave_autocmd()
  return M
end

return M
