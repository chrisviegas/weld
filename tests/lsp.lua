-- Headless checks for root, formatting, LSP keymaps and virtual environments. Needs no external tool.
--   nvim --headless -u nvim-config/init.lua "+luafile tests/lsp.lua" +qa!
local api = vim.api

-- Yanks stay in memory: the suite must never touch the user's clipboard.
local clipboard = { ["+"] = { {}, "v" }, ["*"] = { {}, "v" } }
local function copy(reg)
  return function(lines, regtype)
    clipboard[reg] = { lines, regtype }
  end
end
local function paste(reg)
  return function()
    return clipboard[reg]
  end
end
vim.g.clipboard = {
  name = "test",
  copy = { ["+"] = copy("+"), ["*"] = copy("*") },
  paste = { ["+"] = paste("+"), ["*"] = paste("*") },
}
vim.g.loaded_clipboard_provider = nil
vim.cmd.runtime("autoload/provider/clipboard.vim")
assert(vim.fn["provider#clipboard#Executable"]() == "test", "the clipboard is not isolated")

local ok, err = xpcall(function()
  local tmp = vim.fn.tempname()
  local function write(path, lines)
    path = tmp .. "/" .. path
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    vim.fn.writefile(lines, path)
    return path
  end
  local function executable(path, script)
    path = write(path, vim.list_extend({ "#!/bin/sh" }, script))
    vim.uv.fs_chmod(path, tonumber("755", 8))
    return path
  end
  local function lines()
    return api.nvim_buf_get_lines(0, 0, -1, false)
  end
  local function eq(actual, expected, what)
    assert(vim.deep_equal(actual, expected), ("%s\nexpected %s\ngot %s"):format(what, vim.inspect(expected), vim.inspect(actual)))
  end
  local notes = {}
  vim.notify = function(msg)
    notes[#notes + 1] = msg
  end

  -- root: nearest `.git`/`lua` above the file, the working directory otherwise
  vim.fn.mkdir(tmp .. "/repo/.git", "p")
  vim.cmd.edit(write("repo/sub/a.txt", { "x" }))
  eq(require("weld.root").get(), vim.uv.fs_realpath(tmp .. "/repo"), "root")

  -- formatting
  local format = require("weld.format")
  format.formatters.upper = { command = executable("bin/upper", { "tr a-z A-Z" }) }
  format.formatters.slow = { command = executable("bin/slow", { "exec sleep 5" }) }
  format.formatters.broken = { command = executable("bin/broken", { "echo bad >&2; exit 3" }) }
  format.formatters.infile = {
    command = executable("bin/infile", { 'printf "tail\\n" >> "$1"' }),
    tmpfile = true,
    args = function(ctx)
      return { ctx.filename }
    end,
  }
  local function with(names)
    format.formatters_by_ft.weldtest = names
    api.nvim_buf_set_lines(0, 0, -1, false, { "one", "TWO", "three", "four" })
  end
  local file = write("repo/f.weldtest", { "" })
  vim.cmd.edit(file)
  vim.bo.filetype = "weldtest"

  with({ "upper", "broken", "infile" })
  vim.cmd.write()
  eq(lines(), { "ONE", "TWO", "THREE", "FOUR", "tail" }, "a failing formatter does not stop the others")
  eq(vim.fn.readfile(file), lines(), "formatted before writing")
  eq(vim.fn.glob(tmp .. "/repo/.conform*"), "", "temp files are gone")
  assert(vim.iter(notes):any(function(msg) return msg:find("Formatter failed") end), "failure is reported")

  with({ "upper" })
  format.apply_formatters({ bufnr = 0, range = { start = { 3, 0 }, ["end"] = { 3, 5 } } })
  eq(lines(), { "one", "TWO", "THREE", "FOUR" }, "only the hunks touching the range")
  with({ "upper" })
  vim.cmd("normal! ggVgq")
  eq(lines(), { "ONE", "TWO", "three", "four" }, "gq formats its lines")

  with({ "upper", "slow" })
  local start = vim.uv.hrtime()
  format.apply_formatters({ bufnr = 0, timeout_ms = 300 })
  assert(vim.uv.hrtime() - start < 2e9, "timeout is honoured")
  eq(lines(), { "ONE", "TWO", "THREE", "FOUR" }, "what finished before the timeout is kept")

  with({ "upper" })
  format.enable(false, true)
  assert(not format.enabled(0) and vim.g.autoformat ~= false, "buffer switch")
  vim.cmd.write()
  eq(vim.fn.readfile(file)[1], "one", "nothing runs when disabled")
  format.enable(true)
  assert(format.enabled(0) and vim.b.autoformat == nil, "the global switch clears the buffer one")

  -- fenced code, also inside a quote and an indented list item
  format.formatters_by_ft.lua = { "upper" }
  vim.cmd.edit(write("repo/a.md", { "text", "```lua", "local a", "```", "> ```lua", "> local b", "> ```", "- x", "", "  ```lua", "  local c", "  ```" }))
  format.apply_formatters({ bufnr = 0, formatters = { "injected" } })
  eq(lines(), { "text", "```lua", "LOCAL A", "```", "> ```lua", "> LOCAL B", "> ```", "- x", "", "  ```lua", "  LOCAL C", "  ```" }, "injected")
  vim.bo.modified = false

  -- keymaps follow what the attached clients can do
  local target = write("repo/target.weldlsp", { "", "  target" })
  vim.cmd.edit(write("repo/source.weldlsp", { "call target" }))
  local source = api.nvim_get_current_buf()
  local function server(dispatchers)
    local closing = false
    return {
      request = function(method, params, callback)
        local result
        if method == "initialize" then
          result = { capabilities = { definitionProvider = true } }
        elseif method == "textDocument/definition" then
          local pos = { line = 1, character = 2 }
          result = {
            { uri = vim.uri_from_fname(target), range = { start = pos, ["end"] = pos } },
            -- the request's own position is not a result
            { uri = params.textDocument.uri, range = { start = params.position, ["end"] = params.position } },
          }
        end
        vim.schedule(function()
          callback(nil, result)
        end)
        return true, 1
      end,
      notify = function(method)
        if method == "exit" then
          dispatchers.on_exit(0, 15)
        end
        return true
      end,
      is_closing = function()
        return closing
      end,
      terminate = function()
        closing = true
        dispatchers.on_exit(0, 15)
      end,
    }
  end
  local id = assert(vim.lsp.start({ name = "fake", cmd = server, root_dir = tmp .. "/repo" }))
  local function has(lhs)
    return vim.fn.maparg(lhs, "n", false, true).buffer == 1
  end
  assert(vim.wait(2000, function() return has("gd") end, 10), "gd appears on attach")
  assert(not has("<leader>cr") and not has("<leader>ca"), "keys without support stay away")
  local client = assert(vim.lsp.get_client_by_id(id))
  vim.lsp.handlers["client/registerCapability"](nil, {
    registrations = { { id = "r", method = "textDocument/rename" } },
  }, { client_id = id, bufnr = source })
  assert(vim.wait(2000, function() return has("<leader>cr") end, 10), "a registered capability adds its key")

  api.nvim_win_set_cursor(0, { 1, 5 })
  vim.fn.maparg("gd", "n", false, true).callback()
  assert(vim.wait(2000, function() return api.nvim_buf_get_name(0) == target end, 10), "single definition: jump")
  eq(api.nvim_win_get_cursor(0), { 2, 2 }, "definition position")
  eq(vim.fn.gettagstack().items[1].tagname, "target", "tagstack")
  api.nvim_set_current_buf(source)
  client:stop(true)
  assert(vim.wait(2000, function() return not has("gd") and not has("<leader>cr") end, 10), "keys leave with the client")

  -- rust: the root is the workspace cargo reports, also for a dependency opened from it
  local workspace = tmp .. "/rust"
  local real_path, runs = vim.env.PATH, tmp .. "/cargo-runs"
  executable("cargo/cargo", {
    'echo run >> "' .. runs .. '"',
    'case "$*" in *broken*) echo "bad manifest" >&2; exit 101 ;; esac',
    [[echo '{"workspace_root":"]] .. workspace .. [["}']],
  })
  executable("cargo/rustc", { 'echo "' .. tmp .. '/sysroot"' })
  vim.env.PATH = tmp .. "/cargo:" .. real_path
  write("rust/Cargo.toml", { "[workspace]" })
  write("rust/crates/a/Cargo.toml", { "[package]" })
  write("broken/Cargo.toml", { "[" })
  local rust = assert(loadfile("lsp/rust_analyzer.lua"))()
  local function rust_root(path)
    local buf = vim.fn.bufadd(write(path, { "" }))
    local found
    rust.root_dir(buf, function(dir) found = dir end)
    vim.wait(2000, function() return found end, 10)
    return found
  end
  eq(rust_root("rust/crates/a/src/lib.rs"), workspace, "the workspace, not the crate")
  eq(rust_root("rust/crates/a/src/main.rs"), workspace, "same crate again")
  eq(vim.fn.readfile(runs), { "run" }, "cargo runs once for a crate")
  local rust_id = assert(vim.lsp.start({ name = "rust_analyzer", cmd = server, root_dir = workspace }))
  assert(vim.wait(2000, function() return #vim.lsp.get_clients({ name = "rust_analyzer" }) > 0 end, 10), "server started")
  local std = "sysroot/lib/rustlib/src/rust/library/"
  write(std .. "core/Cargo.toml", { "[package]" })
  eq(rust_root(std .. "core/src/lib.rs"), workspace, "the standard library joins the open workspace")
  eq(vim.fn.readfile(runs), { "run" }, "cargo is not asked about a library")
  vim.lsp.get_client_by_id(rust_id):stop(true)
  local reported = #notes
  rust.root_dir(vim.fn.bufadd(write("broken/src/lib.rs", { "" })), function() error("no root for a broken manifest") end)
  assert(vim.wait(2000, function() return #notes > reported end, 10), "a broken manifest is reported")
  assert(notes[#notes]:find("bad manifest", 1, true), "with the message of cargo")
  vim.env.PATH = real_path

  -- virtual environments
  local path = vim.env.PATH
  local first = executable("repo/.venv/bin/python", {})
  local second = executable("other/bin/python", {})
  require("weld.venv").activate({ python = first, type = "venv" }, source)
  eq(vim.env.VIRTUAL_ENV, tmp .. "/repo/.venv", "VIRTUAL_ENV")
  require("weld.venv").activate({ python = second, type = "venv" }, source)
  eq(vim.env.PATH, tmp .. "/other/bin:" .. path, "the previous environment leaves PATH")

  -- diagnostics: stay at the end of the line even once the cursor rests there
  vim.cmd.enew()
  api.nvim_buf_set_lines(0, 0, -1, false, { "one", "  two", "three" })
  local ns = api.nvim_create_namespace("weld_test")
  vim.diagnostic.set(ns, 0, { { lnum = 1, col = 2, message = "wrong\nhere", code = "E1", severity = 1 } })
  local function marks(space, key)
    local found = api.nvim_buf_get_extmarks(0, space, 0, -1, { details = true })
    return vim.iter(found):map(function(mark) return mark[4][key] end):totable()
  end
  local at_end = vim.diagnostic.get_namespace(ns).user_data.virt_text_ns
  local text = marks(at_end, "virt_text")
  eq(#text, 1, "text at the end of the line")
  api.nvim_win_set_cursor(0, { 2, 0 })
  vim.cmd.doautocmd("CursorHold")
  eq(marks(at_end, "virt_text"), text, "stays at the end of the line when the cursor rests")
  local virt_lines = vim.iter(vim.tbl_values(api.nvim_get_namespaces())):map(function(space)
    return #marks(space, "virt_lines")
  end):fold(0, function(a, b) return a + b end)
  eq(virt_lines, 0, "no virtual lines below the cursor line")

  -- floats: a column of air at each side, rules become blank lines, asking again moves into it
  local opts = { focus_id = "weld_test" }
  local _, float = vim.lsp.util.open_floating_preview({ "alpha beta", "", "---", "", "gamma" }, "markdown", opts)
  eq(api.nvim_win_get_width(float), 12, "width")
  eq(api.nvim_buf_get_lines(api.nvim_win_get_buf(float), 0, -1, false), { "alpha beta", "", "gamma" }, "text")
  local _, again = vim.lsp.util.open_floating_preview({ "x" }, "markdown", opts)
  eq({ again, api.nvim_win_get_width(float) }, { api.nvim_get_current_win(), 12 }, "focused, not grown")
  api.nvim_win_close(float, true)

  -- focused markdown floats stay rendered under the cursor (no raw &nbsp;, \_ or markdown markers)
  local hover_opts = { focus_id = "weld_hover_conceal" }
  local hover_lines = { "&nbsp;&nbsp;dotenv\\_path: `io.StringIO`", "- item" }
  local hbuf, hwin = vim.lsp.util.open_floating_preview(hover_lines, "markdown", hover_opts)
  vim.lsp.util.open_floating_preview(hover_lines, "markdown", hover_opts)
  local md_ns = api.nvim_get_namespaces().weld_markdown
  local function has_marks(row)
    return md_ns and #api.nvim_buf_get_extmarks(hbuf, md_ns, { row, 0 }, { row, -1 }, {}) > 0
  end
  assert(vim.wait(2000, function() return has_marks(0) and has_marks(1) end, 20), "hover rendered")
  api.nvim_win_set_cursor(hwin, { 1, 0 })
  api.nvim_exec_autocmds("CursorMoved", { buffer = hbuf })
  vim.wait(100)
  eq({ vim.wo[hwin].conceallevel, vim.wo[hwin].concealcursor }, { 2, "nvic" }, "hover conceal options")
  eq(has_marks(0), true, "inline code mark stays on cursor line")
  api.nvim_win_set_cursor(hwin, { 2, 0 })
  api.nvim_exec_autocmds("CursorMoved", { buffer = hbuf })
  vim.wait(100)
  eq(has_marks(1), true, "bullet mark stays on cursor line")
  api.nvim_win_close(hwin, true)

  -- a picture written inside the text leaves no hole: the Baseline icon is a dot in the color of its state
  local picture = "(data:image/svg+xml;base64," .. string.rep("PHN2ZyB3", 200) .. ")"
  local pbuf, pwin = vim.lsp.util.open_floating_preview({
    "Sets the color", "", "![Baseline icon]" .. picture .. " _Widely available_", "", "![one](https://a.b/c.png) ![two]" .. picture,
    "```css", "![Baseline icon](data:x)", "```",
  }, "markdown", { focus_id = "weld_hover_picture" })
  eq(api.nvim_buf_get_lines(pbuf, 2, 5, false), { "\u{25cf} _Widely available_", "", "![one](https://a.b/c.png) two" }, "no picture")
  eq(api.nvim_buf_get_lines(pbuf, 6, 7, false), { "![Baseline icon](data:x)" }, "code is left alone")
  local look_ns = api.nvim_get_namespaces().weld_baseline
  eq(api.nvim_buf_get_extmarks(pbuf, look_ns, { 2, 0 }, { 2, -1 }, { details = true })[1][4].hl_group, "DiagnosticOk", "dot")
  assert(api.nvim_win_get_width(pwin) < 60, "as wide as its text, not as the picture")
  api.nvim_win_close(pwin, true)

  -- lines break between words, which may take more rows than cutting them anywhere: the last one is on screen
  local words = ("x"):rep(25) .. " "
  local _, wwin = vim.lsp.util.open_floating_preview({ words:rep(6), "", "last" }, "markdown", {
    focus_id = "weld_hover_words",
    max_width = 40,
  })
  eq({ api.nvim_win_get_height(wwin), api.nvim_win_text_height(wwin, {}).all }, { 8, 8 }, "rows of a wrapped text")
  api.nvim_win_close(wwin, true)

  -- in a terminal with graphics it is the picture itself: straight shapes, the tones of the background, in the middle
  local Baseline = require("weld.lsp.baseline")
  local svg = '<svg viewBox="0 0 20 10"><style>.a { fill: #C4EED0; } @media (x) { .a { fill: #125225; } }</style>'
    .. '<path d="M0 0L10 0L10 10L0 10Z" class="a"/><path d="M10 0L20 0L20 10L10 10Z" fill="#1EA446"/></svg>'
  eq(Baseline._parse(svg, true).shapes[1].color, 0x125225, "dark tone")
  eq(Baseline._parse(svg, false).shapes[1].color, 0xC4EED0, "light tone")
  eq(Baseline._parse((svg:gsub("L20 0", "C20 0")), true), nil, "curves are not drawn")
  local clear, dark, green = "\0\0\0\0", "\x12\x52\x25\xff", "\x1e\xa4\x46\xff"
  eq(
    Baseline._pixels(Baseline._parse(svg, true), 4, 4),
    clear:rep(4) .. (dark:rep(2) .. green:rep(2)):rep(2) .. clear:rep(4),
    "pixels"
  )

  -- scrolling an LSP float never leaves empty rows below the last line (even with wrapped lines)
  local long_sig = "(method) def search(" .. string.rep('param: str = "default", ', 30) .. ") -> dict"
  local tall_lines = { "```python", long_sig, "```", "---", "Combined search method." }
  local sbuf, swin = vim.lsp.util.open_floating_preview(tall_lines, "markdown", { focus_id = "weld_hover_scroll", max_height = 6 })
  vim.wait(100)
  local function visible_below(win, buf)
    local view = api.nvim_win_call(win, vim.fn.winsaveview)
    local sr, lr = view.topline - 1, api.nvim_buf_line_count(buf) - 1
    while sr < lr and api.nvim_win_text_height(win, { start_row = sr, end_row = sr }).all == 0 do
      sr = sr + 1
    end
    return api.nvim_win_text_height(win, { start_row = sr, start_vcol = view.skipcol }).all
  end
  require("weld.noice").scroll(50)
  vim.wait(100)
  eq(visible_below(swin, sbuf), api.nvim_win_get_height(swin), "noice.scroll stops with bottom line at bottom")
  vim.lsp.util.open_floating_preview(tall_lines, "markdown", { focus_id = "weld_hover_scroll" })
  api.nvim_win_call(swin, function()
    vim.fn.winrestview({ topline = api.nvim_buf_line_count(sbuf), lnum = api.nvim_buf_line_count(sbuf), skipcol = 0 })
  end)
  api.nvim_exec_autocmds("CursorMoved", { buffer = sbuf })
  eq(visible_below(swin, sbuf), api.nvim_win_get_height(swin), "focused float settles with no empty rows below")
  api.nvim_win_close(swin, true)

  vim.fn.delete(tmp, "rf")
end, debug.traceback)
if not ok then
  io.stderr:write("FAIL " .. err .. "\n")
  vim.cmd.cquit()
end
print("WELD_LSP_PASSED")
