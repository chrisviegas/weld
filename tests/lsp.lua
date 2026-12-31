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

  -- docs: fences go, blank lines come one at a time, a rule is a line across; asking again moves into the float
  local float_ns = api.nvim_get_namespaces().weld_lsp_float
  local function lines_of(win) return api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false) end
  local doc_opts = { focus_id = "weld_test" }
  local doc = { "```lua", "local a = 1", "```", "---", "alpha &lt;b&gt;", "", "", "beta", "```", "&lt;", "```", "" }
  local dbuf, dwin = vim.lsp.util.open_floating_preview(doc, "markdown", doc_opts)
  eq(lines_of(dwin), { "local a = 1", "", "alpha <b>", "", "beta", "", "&lt;" }, "text")
  local rule = api.nvim_buf_get_extmarks(dbuf, float_ns, { 1, 0 }, { 1, -1 }, { details = true })[1][4]
  eq(rule.virt_text[1][1], ("─"):rep(11), "a rule as wide as the text")
  local code = vim.iter(api.nvim_buf_get_extmarks(dbuf, float_ns, { 0, 0 }, { 0, 4 }, { details = true }))
  assert(code:any(function(mark) return mark[4].hl_group == "@keyword.lua" end), "code in its language")
  eq({ api.nvim_win_get_width(dwin), api.nvim_win_get_height(dwin) }, { 13, 7 }, "text and a blank column at each side")
  local _, again = vim.lsp.util.open_floating_preview({ "x" }, "markdown", doc_opts)
  eq({ again, api.nvim_win_get_width(dwin) }, { api.nvim_get_current_win(), 13 }, "focused, not grown")
  api.nvim_win_close(dwin, true)

  -- focused docs stay rendered under the cursor (no raw &nbsp;, \_ or markdown markers), and `K` follows a link
  local hover_opts = { focus_id = "weld_hover_conceal" }
  local hover_lines = { "&nbsp;&nbsp;dotenv\\_path: `io.StringIO`", "[docs](https://a.b)" }
  local hbuf, hwin = vim.lsp.util.open_floating_preview(hover_lines, "markdown", hover_opts)
  vim.lsp.util.open_floating_preview(hover_lines, "markdown", hover_opts)
  eq(api.nvim_buf_get_lines(hbuf, 0, 1, false), { "  dotenv\\_path: `io.StringIO`" }, "entities")
  eq({ vim.wo[hwin].conceallevel, vim.wo[hwin].concealcursor }, { 3, "nvic" }, "hover conceal options")
  local hidden = vim.iter(api.nvim_buf_get_extmarks(hbuf, float_ns, { 0, 0 }, { 0, -1 }, { details = true }))
    :filter(function(mark) return mark[4].conceal == "" end)
    :map(function(mark) return lines_of(hwin)[1]:sub(mark[3] + 1, mark[4].end_col) end)
    :totable()
  eq(hidden, { "\\", "`", "`" }, "only the marks are hidden")
  local opened
  local ui_open = vim.ui.open
  vim.ui.open = function(url) opened = url end
  api.nvim_win_set_cursor(hwin, { 2, 2 })
  vim.api.nvim_feedkeys("K", "x", false)
  vim.ui.open = ui_open
  eq(opened, "https://a.b", "link")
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
  local wopts = { focus_id = "weld_hover_words", max_width = 40 }
  local _, wwin = vim.lsp.util.open_floating_preview({ words:rep(6), "", "last" }, "markdown", wopts)
  eq({ api.nvim_win_get_height(wwin), api.nvim_win_text_height(wwin, {}).all }, { 8, 8 }, "rows of a wrapped text")
  api.nvim_win_close(wwin, true)

  -- the float stays on the screen: it moves left only as far as it needs, and goes above when there is no room below
  vim.cmd.enew()
  api.nvim_buf_set_lines(0, 0, -1, false, vim.fn["repeat"]({ ("y"):rep(150) }, 60))
  api.nvim_win_set_cursor(0, { 1, 145 })
  local wins = #api.nvim_list_wins()
  local ten = vim.fn["repeat"]({ ("z"):rep(30), "" }, 10)
  local _, ewin = vim.lsp.util.open_floating_preview(ten, "markdown", { focus_id = "weld_edge" })
  local function box(win)
    local at = api.nvim_win_get_position(win)
    return at[1], at[2], at[1] + api.nvim_win_get_height(win), at[2] + api.nvim_win_get_width(win) + 2
  end
  local function cursor_row() return vim.fn.screenpos(0, vim.fn.line("."), vim.fn.col(".")).row end
  local top, left, bottom, right = box(ewin)
  eq({ top, right }, { cursor_row(), vim.o.columns }, "below the cursor, against the right edge")
  vim.cmd("normal! Gzb")
  vim.cmd.redraw()
  api.nvim_win_close(ewin, true)
  _, ewin = vim.lsp.util.open_floating_preview(ten, "markdown", { focus_id = "weld_edge" })
  top, left, bottom, right = box(ewin)
  eq(bottom, cursor_row() - 1, "above the cursor")
  api.nvim_win_close(ewin, true)
  eq(#api.nvim_list_wins(), wins, "no window of a closed float stays")

  -- a long doc has a scrollbar, which goes away with it
  local _, lwin = vim.lsp.util.open_floating_preview(vim.fn.map(vim.fn.range(1, 60), '"- " . v:val'), "markdown", { focus_id = "weld_long" })
  eq({ api.nvim_win_get_height(lwin), #api.nvim_list_wins() }, { 20, wins + 3 }, "at most 20 rows, a bar and its thumb")
  api.nvim_win_close(lwin, true)
  eq(#api.nvim_list_wins(), wins, "no scrollbar without its float")

  -- signature help: every signature, with the active parameter marked
  local signature_server = vim.lsp.start({
    name = "weld_signature",
    cmd = function()
      return {
        request = function(method, _, callback)
          local result = {}
          if method == "initialize" then
            result = { capabilities = { signatureHelpProvider = { triggerCharacters = { "(", "," } } } }
          elseif method == "textDocument/signatureHelp" then
            result = {
              signatures = {
                { label = "add(a: int, dd: int)", parameters = { { label = "a: int" }, { label = "dd: int", documentation = "Second." } } },
                { label = "add(d: str)", documentation = "Text." },
              },
              activeSignature = 0,
              activeParameter = 1,
            }
          end
          vim.schedule(function() callback(nil, result) end)
          return true, 1
        end,
        notify = function() return true end,
        is_closing = function() return false end,
        terminate = function() end,
      }
    end,
  }, { bufnr = 0 })
  assert(vim.wait(2000, function() return #vim.lsp.get_clients({ bufnr = 0, id = signature_server }) > 0 end, 10), "server")
  api.nvim_buf_set_lines(0, 0, -1, false, { "add" })
  local function signature_win()
    return vim.iter(api.nvim_list_wins()):find(function(win) return vim.w[win]["textDocument/signatureHelp"] ~= nil end)
  end
  api.nvim_win_set_cursor(0, { 1, 2 })
  vim.lsp.buf.signature_help()
  assert(vim.wait(2000, function() return signature_win() ~= nil end, 10), "signature on demand")
  eq(lines_of(signature_win()), { "add(a: int, dd: int)", "", "- `[dd: int]` Second.", "", "", "add(d: str)", "", "Text." }, "signatures")
  local active = vim.iter(api.nvim_buf_get_extmarks(api.nvim_win_get_buf(signature_win()), float_ns, 0, -1, { details = true }))
    :find(function(mark) return mark[4].hl_group == "LspSignatureActiveParameter" end)
  eq({ active[2], active[3], active[4].end_col }, { 0, 12, 19 }, "active parameter")
  api.nvim_win_close(signature_win(), true)
  vim.lsp.get_client_by_id(signature_server):stop(true)
  vim.cmd("bwipeout!")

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
