-- Markdown preview in the browser, after markdown-preview.nvim: one page per buffer that follows the text and the
-- cursor. The page renders with markdown-it and its plugins, KaTeX, highlight.js and, when a document uses them,
-- Mermaid, Chart.js and Graphviz. They come from a CDN (pinned by hash); the document itself never leaves the
-- machine. Offline the page shows the plainer HTML of the Rust renderer.
local M = {}

local api = vim.api
local http = require("weld.http")

-- stylua: ignore
local PAGE = [==[<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title></title>
@STYLES@
<style>
:root { --fg: #24292e; --head: #f6f8fa; --border: #d1d5da; --page: #f6f8fa; --body: #fff; }
[data-dark] { --fg: #c9d1d9; --head: #0d1117; --border: #30363d; --page: #181a1b; --body: #0d1117; color-scheme: dark; }
body { margin: 0; min-height: 100vh; background: var(--page); color: var(--fg); font-family: -apple-system, "Segoe UI", Helvetica, Arial, sans-serif; }
#page { max-width: 900px; margin: 0 auto; }
header { display: flex; justify-content: space-between; padding: 8px 16px; font-size: 14px; line-height: 24px; font-weight: 600; background: var(--head); border: 1px solid var(--border); border-bottom: 0; border-radius: 3px 3px 0 0; }
header label { opacity: 0; font-weight: 400; cursor: pointer; }
header:hover label, header label:focus-within { opacity: 1; }
.markdown-body { padding: 45px; background: var(--body); border: 1px solid var(--border); overflow-wrap: break-word; }
.markdown-body pre { padding: 16px; overflow: auto; background: var(--page); }
.markdown-body img { max-width: 100%; }
.markdown-body .anchor { float: left; margin-left: -20px; padding-right: 4px; line-height: 1; opacity: 0; fill: currentColor; }
.markdown-body :hover > .anchor { opacity: 1; }
.task-list-item { list-style: none; } .task-list-item input { margin: 0 .2em .25em -1.4em; }
</style>
</head>
<body>
<div id="page">
<header><span id="name"></span><label><input type="checkbox" id="dark"> Dark Mode</label></header>
<section class="markdown-body"></section>
</div>
@SCRIPTS@
<script defer src="/page.js" nonce="@NONCE@"></script>
</body>
</html>
]==]

local PAGE_JS = [==[
const buf = location.pathname.split("/").pop();
const root = document.documentElement;
const body = document.querySelector(".markdown-body");
const dark = document.getElementById("dark");
const LAZY = @LAZY@;
const LINK = '<svg viewBox="0 0 16 16" width="16" height="16"><path fill-rule="evenodd" d="M4 9h1v1H4c-1.5 0-3-1.69-3-3.5S2.55 3 4 3h4c1.45 0 3 1.69 3 3.5 0 1.41-.91 2.72-2 3.25V8.59c.58-.45 1-1.27 1-2.09C10 5.22 8.98 4 8 4H4c-.98 0-2 1.22-2 2.5S3 9 4 9zm9-3h-1v1h1c1 0 2 1.22 2 2.5S13.98 12 13 12H9c-.98 0-2-1.22-2-2.5 0-.83.42-1.64 1-2.09V6.25c-1.09.53-2 1.84-2 3.25C6 11.31 7.55 13 9 13h4c1.45 0 3-1.69 3-3.5S14.5 6 13 6z"></path></svg>';

const escape = (s) => s.replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
const local = (src) => {
  if (/^(https?:|\/\/|data:)/.test(src)) return src;
  try { src = decodeURI(src); } catch {} // a stray "%" in the name
  return `/local/${buf}/${encodeURIComponent(src)}`;
};

function engine() {
  if (!window.markdownit) return null;
  const md = markdownit({
    html: true, xhtmlOut: true, linkify: true, typographer: true,
    highlight: (code, lang) => {
      const known = lang && window.hljs && hljs.getLanguage(lang);
      const html = known ? hljs.highlight(code, { language: lang, ignoreIllegals: true }).value : escape(code);
      return `<pre class="hljs"><code>${html}</code></pre>`;
    },
  });
  const use = (plugin, options) => plugin && md.use(plugin, options);
  if (window.katex) {
    use(window.texmath, { engine: katex, delimiters: "dollars", katexOptions: { throwOnError: false, errorColor: "#cc0000" } });
  }
  use(window.markdownitEmoji);
  use(window.markdownitTaskLists);
  use(window.markdownitDeflist);
  use(window.markdownitFootnote);
  if (window.markdownItAnchor) {
    use(markdownItAnchor, {
      permalink: markdownItAnchor.permalink.linkInsideHeader({ symbol: LINK, placement: "before", class: "anchor", ariaHidden: true }),
    });
  }
  use(window.markdownItTocDoneRight, { listType: "ul" });

  const rules = md.renderer.rules;
  for (const name of ["paragraph_open", "heading_open", "list_item_open", "table_open"]) {
    rules[name] = (tokens, i, options, env, self) => {
      if (tokens[i].map) tokens[i].attrSet("data-source-line", String(tokens[i].map[0]));
      return self.renderToken(tokens, i, options);
    };
  }
  const image = rules.image;
  rules.image = (tokens, i, ...rest) => {
    tokens[i].attrSet("src", local(tokens[i].attrGet("src")));
    return image(tokens, i, ...rest);
  };
  const html = (tokens, i) =>
    tokens[i].content.replace(/(<img\s[^>]*?src\s*=\s*)(["'])([^"'>]+)\2/g, (_, pre, q, src) => pre + q + local(src) + q);
  rules.html_block = rules.html_inline = html;
  const fence = rules.fence;
  rules.fence = (tokens, i, ...rest) => {
    const info = tokens[i].info.trim();
    const code = tokens[i].content.trim();
    const first = code.split("\n")[0].trim();
    const kind =
      info === "mermaid" || /^(gantt|sequenceDiagram|erDiagram|graph (TB|BT|RL|LR|TD);?)$/.test(first) ? "mermaid"
      : info === "chart" ? "chart"
      : info === "dot" || info === "graphviz" ? "dot"
      : null;
    return kind ? `<div class="diagram" data-kind="${kind}">${escape(code)}</div>` : fence(tokens, i, ...rest);
  };
  return md;
}

const loading = {};
const load = (kind) =>
  (loading[kind] ??= new Promise((resolve, reject) => {
    const [src, integrity] = LAZY[kind];
    document.head.append(Object.assign(document.createElement("script"), {
      src, integrity, crossOrigin: "anonymous", onload: resolve, onerror: () => reject(new Error("could not load " + src)),
    }));
  }));

const drawn = new Map(); // diagrams already drawn, so typing elsewhere does not redraw them
let count = 0;
async function draw(el) {
  const { kind } = el.dataset;
  const code = el.textContent;
  const key = [kind, dark.checked, code].join("\0");
  if (drawn.has(key)) {
    el.innerHTML = drawn.get(key);
    return;
  }
  try {
    await load(kind);
    if (kind === "chart") {
      const canvas = document.createElement("canvas");
      el.replaceChildren(canvas);
      new Chart(canvas, JSON.parse(code));
      return;
    }
    if (kind === "mermaid") {
      mermaid.initialize({ startOnLoad: false, theme: dark.checked ? "dark" : "default" });
      el.innerHTML = (await mermaid.render("diagram" + count++, code)).svg;
    } else {
      el.replaceChildren((await Viz.instance()).renderSVGElement(code));
    }
    drawn.set(key, el.innerHTML);
  } catch (error) {
    el.innerHTML = `<pre>${escape(String(error.message || error))}</pre>`;
  }
}

const md = engine();
let content = "";
async function render() {
  if (md) {
    // front matter is hidden; blank lines keep the line numbers right
    const text = content.replace(/^---\n[\s\S]*?\n(---|\.\.\.)[ \t]*(?=\n|$)/, (meta) => meta.replace(/[^\n]/g, ""));
    body.innerHTML = md.render(text);
  } else {
    body.innerHTML = await (await fetch(`/html/${buf}`)).text();
  }
  body.querySelectorAll(".diagram").forEach(draw);
}

// Bring the cursor line to the middle of the window.
function follow(cursor, total) {
  const line = cursor - 1;
  const at = (n) => body.querySelector(`[data-source-line="${n}"]`);
  const top = (el) => el.getBoundingClientRect().top + scrollY;
  let target;
  if (line <= 0) target = 0;
  else if (line >= total - 1) target = root.scrollHeight;
  else {
    let before = line, after = line + 1;
    while (before > 0 && !at(before)) before--;
    while (after < total && !at(after)) after++;
    const from = at(before) ? top(at(before)) : 0;
    const to = at(after) ? top(at(after)) : root.scrollHeight;
    target = from + ((to - from) * (line - before)) / (after - before) - innerHeight / 2;
  }
  scrollTo({ top: target, behavior: "smooth" });
}

function setTheme() {
  root.toggleAttribute("data-dark", dark.checked);
  for (const link of document.querySelectorAll("link[data-theme]")) {
    link.disabled = (link.dataset.theme === "dark") !== dark.checked;
  }
  render();
}
dark.checked = matchMedia("(prefers-color-scheme: dark)").matches;
dark.addEventListener("change", setTheme);
setTheme();

const events = new EventSource(`/events/${buf}`);
events.addEventListener("refresh", async (e) => {
  const state = JSON.parse(e.data);
  document.title = `「${state.name}」`;
  document.getElementById("name").textContent = state.name;
  if (state.content !== undefined && state.content !== content) {
    content = state.content;
    await render();
  }
  if (state.active) follow(state.cursor, state.lines);
});
events.addEventListener("close", (e) => {
  if (e.data === "all" || e.data === buf) {
    events.close();
    window.close();
  }
});
]==]

local CDN = "https://cdn.jsdelivr.net/npm/"
-- stylua: ignore start
local STYLES = {
  { "github-markdown-css@5.8.1/github-markdown-light.min.css", "sha384-y0W3M22ACdv+yTWx1gSgw8yRa++DRY7bp/LjeFT6Wz8Sawsr//4qb5BDQxsq+xJx", "light" },
  { "github-markdown-css@5.8.1/github-markdown-dark.min.css", "sha384-4TbUbwVsHV6k40UmUTkNw/DLFI+GMu6S+ZsTpTvsSiCmv6ioShFJAr5byx40VrxE", "dark" },
  { "@highlightjs/cdn-assets@11.10.0/styles/github.min.css", "sha384-eFTL69TLRZTkNfYZOLM+G04821K1qZao/4QLJbet1pP4tcF+fdXq/9CdqAbWRl/L", "light" },
  { "@highlightjs/cdn-assets@11.10.0/styles/github-dark.min.css", "sha384-wH75j6z1lH97ZOpMOInqhgKzFkAInZPPSPlZpYKYTOqsaizPvhQZmAtLcPKXpLyH", "dark" },
  { "katex@0.16.11/dist/katex.min.css", "sha384-nB0miv6/jRmo5UMMR1wu3Gz6NLsoTkbqJghGIsx//Rlm+ZU03BU6SQNC66uf4l5+" },
}
local SCRIPTS = {
  { "markdown-it@14.1.0/dist/markdown-it.min.js", "sha384-wLhprpjsmjc/XYIcF+LpMxd8yS1gss6jhevOp6F6zhiIoFK6AmHtm4bGKtehTani" },
  { "@highlightjs/cdn-assets@11.10.0/highlight.min.js", "sha384-GdEWAbCjn+ghjX0gLx7/N1hyTVmPAjdC2OvoAA0RyNcAOhqwtT8qnbCxWle2+uJX" },
  { "katex@0.16.11/dist/katex.min.js", "sha384-7zkQWkzuo3B5mTepMUcHkMB5jZaolc2xDwL6VFqjFALcbeS9Ggm/Yr2r3Dy4lfFg" },
  { "katex@0.16.11/dist/contrib/mhchem.min.js", "sha384-ifpG+NlgMq0kvOSGqGQxW1mJKpjjMDmZdpKGq3tbvD3WPhyshCEEYClriK/wRVU0" },
  { "markdown-it-texmath@1.0.0/texmath.js", "sha384-ERKA1vEP+gG9/lHJfiz8Hjv1ZlDRqWpaPFNKHqR484Etc2xBJJXI7G548ptjx8Fr" },
  { "markdown-it-emoji@3.0.0/dist/markdown-it-emoji.min.js", "sha384-BGX8e6xhwiGY+TZktKRC7/SR8/yLgir3km0d4oqYSbmvR93z9ruJnciVEtjdJWPV" },
  { "markdown-it-task-lists@2.1.1/dist/markdown-it-task-lists.min.js", "sha384-FKY5Inm02LmR+QgGl8g9DxuTQ+UuOo3tWGSVd7ZmWSPl9DyYsmi7kE3tTjC3ZEow" },
  { "markdown-it-deflist@3.0.0/dist/markdown-it-deflist.min.js", "sha384-TyjEdFc4ZGhdj3qsvkEa+lFfI5/HeR/w+AvyZpa74HiYZstol2pAkR2b4B2vcZ6A" },
  { "markdown-it-footnote@4.0.0/dist/markdown-it-footnote.min.js", "sha384-7mE/Iobn0ulfWG/11wQHPJLIV11r3mVxTdSnuNIL71f/DM1wFjtMREh+nxliUVdY" },
  { "markdown-it-anchor@9.2.0/dist/markdownItAnchor.umd.js", "sha384-F82O4o8GLvoQoVK9ZRL8xcftEJ//NJHsvM+rjapg2vEKK0BJSvY2a5F6rTrgePo0" },
  { "markdown-it-toc-done-right@4.2.0/dist/markdownItTocDoneRight.umd.js", "sha384-5kIsR7UP4IWbVLg81OIrh03vQL0Y8D54aHmbK4xgW1sZq8ebUWogxKpYs6tfatab" },
}
local LAZY = {
  mermaid = { CDN .. "mermaid@11.4.1/dist/mermaid.min.js", "sha384-rbtjAdnIQE/aQJGEgXrVUlMibdfTSa4PQju4HDhN3sR2PmaKFzhEafuePsl9H/9I" },
  chart = { CDN .. "chart.js@4.4.7/dist/chart.umd.js", "sha384-zYPBGXwO4633CABX/5Spf6emCKUJCfoOkhOMYyxMsatqQZPnDblmmOewfjsIVWCM" },
  dot = { CDN .. "@viz-js/viz@3.11.0/lib/viz-standalone.js", "sha384-6ECxW8G4FmLMEr8fKkk617NsYhxb7AhsiyyT6Gey/Sru4R+lyRpVM12ekzlOD08g" },
}
-- stylua: ignore end

---@type table? running server
local server
---@type table<integer, { tick?: integer }> buffers with an open page
local pages = {}
local group = api.nvim_create_augroup("WeldMdPreview", { clear = true })

-- HTML in a document is shown but none of its scripts run: only the page's own ones carry the nonce.
local function send_page(sock)
  local nonce = vim.base64.encode(assert(vim.uv.random(16)))
  local styles = vim.tbl_map(function(file)
    return ('<link rel="stylesheet" href="%s" integrity="%s" crossorigin="anonymous"%s>'):format(
      CDN .. file[1],
      file[2],
      file[3] and (' data-theme="%s"'):format(file[3]) or ""
    )
  end, STYLES)
  local scripts = vim.tbl_map(function(file)
    return ('<script defer src="%s" integrity="%s" crossorigin="anonymous" nonce="%s"></script>'):format(
      CDN .. file[1],
      file[2],
      nonce
    )
  end, SCRIPTS)
  local html = PAGE:gsub("@(%u+)@", {
    STYLES = table.concat(styles, "\n"),
    SCRIPTS = table.concat(scripts, "\n"),
    NONCE = nonce,
  })
  http.respond(sock, 200, "text/html; charset=utf-8", html, {
    ["Content-Security-Policy"] = "default-src 'none'; base-uri 'none'; connect-src 'self'; frame-src https:; "
      .. "img-src * data: blob:; media-src *; style-src 'unsafe-inline' https://cdn.jsdelivr.net; "
      .. "font-src https://cdn.jsdelivr.net data:; "
      .. ("script-src 'nonce-%s' 'strict-dynamic' 'wasm-unsafe-eval'"):format(nonce),
  })
end

---Images may live anywhere, as with the plugin; a missing absolute path is looked up from the parents.
local function send_media(sock, buf, src)
  src = src:gsub("[?#].*$", "")
  local kind = http.mime(src):match("^%a+")
  if kind ~= "image" and kind ~= "video" and kind ~= "audio" then
    return http.error(sock, 403)
  end
  local dir = vim.fs.dirname(api.nvim_buf_get_name(buf))
  local path = src:sub(1, 1) == "/" and src or vim.fs.joinpath(dir, src)
  if src:sub(1, 1) == "/" and not vim.uv.fs_stat(src) then
    for parent in vim.fs.parents(vim.fs.joinpath(dir, "x")) do
      if vim.uv.fs_stat(parent .. src) then
        path = parent .. src
        break
      end
    end
  end
  if not vim.uv.fs_stat(path) then
    return http.error(sock, 404)
  end
  http.file(sock, path)
end

local function refresh(buf, sock)
  local page = pages[buf]
  if not server or not page or not api.nvim_buf_is_valid(buf) then
    return
  end
  local tick = api.nvim_buf_get_changedtick(buf)
  local lines = (sock or page.tick ~= tick) and api.nvim_buf_get_lines(buf, 0, -1, false) or nil
  local data = vim.json.encode({
    name = vim.fn.fnamemodify(api.nvim_buf_get_name(buf), ":t:r"),
    content = lines and table.concat(lines, "\n"),
    active = api.nvim_get_current_buf() == buf,
    cursor = api.nvim_win_get_cursor(0)[1],
    lines = api.nvim_buf_line_count(buf),
  })
  if sock then
    return server.send(sock, "refresh", data)
  end
  page.tick = tick
  server.broadcast("refresh", data, buf)
end

local handle = vim.schedule_wrap(function(srv, sock, request)
  -- a page of another site must not read files through a name that points here
  if request.host ~= "localhost" and request.host ~= "127.0.0.1" then
    return http.error(sock, 403)
  end
  if request.path == "/page.js" then
    local js = PAGE_JS:gsub("@LAZY@", function()
      return vim.json.encode(LAZY)
    end)
    return http.respond(sock, 200, "application/javascript; charset=utf-8", js)
  end
  local kind, buf, rest = request.path:match("^/(%a+)/(%d+)/?(.*)$")
  buf = tonumber(buf)
  if not buf or not pages[buf] or not api.nvim_buf_is_valid(buf) then
    http.error(sock, 404)
  elseif kind == "page" then
    send_page(sock)
  elseif kind == "events" then
    srv.stream(sock, buf)
    refresh(buf, sock)
  elseif kind == "html" then
    local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
    http.respond(sock, 200, "text/html; charset=utf-8", require("weld.bridge").render_markdown_html(text))
  elseif kind == "local" then
    send_media(sock, buf, http.decode(rest))
  else
    http.error(sock, 404)
  end
end)

local function close_page(buf)
  pages[buf] = nil
  api.nvim_clear_autocmds({ group = group, buffer = buf })
  if server then
    server.broadcast("close", tostring(buf), buf)
  end
end

function M.status()
  return { running = server ~= nil, port = server and server.port }
end

---Close every page and the server.
function M.stop()
  for buf in pairs(pages) do
    if api.nvim_buf_is_valid(buf) then
      close_page(buf)
    end
  end
  pages = {}
  if server then
    local closing = server
    server = nil
    -- let the pages read that they are to close
    vim.defer_fn(closing.close, 100)
  end
end

---Open the current buffer's page.
---@param opts? { open?: boolean }
function M.start(opts)
  local buf = api.nvim_get_current_buf()
  if not server then
    local err
    server, err = http.serve(8080 + vim.uv.now() % 1000, handle)
    if not server then
      return vim.notify("[markdown-preview]: " .. err, vim.log.levels.ERROR)
    end
  end
  if not pages[buf] then
    pages[buf] = {}
    api.nvim_create_autocmd({ "CursorHold", "CursorHoldI", "CursorMoved", "CursorMovedI", "TextChanged" }, {
      group = group,
      buffer = buf,
      callback = function()
        refresh(buf)
      end,
    })
    api.nvim_create_autocmd({ "BufHidden", "BufUnload" }, {
      group = group,
      buffer = buf,
      callback = function()
        close_page(buf)
      end,
    })
  end
  if not opts or opts.open ~= false then
    vim.ui.open(("http://localhost:%d/page/%d"):format(server.port, buf))
  end
end

function M.toggle()
  if pages[api.nvim_get_current_buf()] then
    M.stop()
  else
    M.start()
  end
end

function M.setup()
  local au = api.nvim_create_augroup("WeldMdPreviewSetup", { clear = true })
  api.nvim_create_autocmd("FileType", {
    group = au,
    pattern = "markdown",
    callback = function(ev)
      for name, run in pairs({ [""] = M.start, Stop = M.stop, Toggle = M.toggle }) do
        api.nvim_buf_create_user_command(ev.buf, "MarkdownPreview" .. name, function()
          run()
        end, {})
      end
      vim.keymap.set("n", "<leader>cp", M.toggle, { buffer = ev.buf, desc = "Markdown Preview" })
    end,
  })
  api.nvim_create_autocmd("VimLeavePre", { group = au, callback = M.stop })
end

return M
