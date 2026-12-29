-- Explorer, Trouble, todo comments, search and replace, Harpoon, sessions, colours, Markdown, live server, preview.
-- Run: tests/run.sh tools
local api, fn = vim.api, vim.fn
dofile(fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/clipboard.lua")
local dir = vim.uv.fs_realpath((function()
  local path = fn.tempname()
  fn.mkdir(path, "p")
  return path
end)())
vim.cmd.cd(fn.fnameescape(dir))

local function eq(want, got, what)
  assert(vim.deep_equal(want, got), ("%s: expected %s, got %s"):format(what, vim.inspect(want), vim.inspect(got)))
end
local function wait(what, cond)
  assert(vim.wait(5000, cond, 10), "timed out: " .. what)
end
local function feed(keys)
  api.nvim_feedkeys(vim.keycode(keys), "mx", false)
end
local function write(name, text)
  fn.mkdir(fn.fnamemodify(name, ":h"), "p")
  local file = assert(io.open(name, "wb"))
  file:write(text)
  file:close()
end
local function read(name)
  local file = assert(io.open(name, "rb"))
  local text = file:read("*a")
  file:close()
  return text
end
local function lines(buf)
  return api.nvim_buf_get_lines(buf or 0, 0, -1, false)
end
local function row_of(text, buf)
  for i, line in ipairs(lines(buf)) do
    if line:find(text, 1, true) then
      return i
    end
  end
end
--- Raw HTTP, so that a hostile Host header or path is sent as written.
local function http(port, path, headers, host)
  local sock, reply, done = vim.uv.new_tcp(), "", false
  sock:connect("127.0.0.1", port, function(err)
    assert(not err, err)
    sock:write(("GET %s HTTP/1.1\r\nHost: %s:%d\r\n%s\r\n"):format(path, host or "localhost", port, headers or "Connection: close\r\n"))
    sock:read_start(function(_, data)
      reply = reply .. (data or "")
      done = not data
    end)
  end)
  return {
    text = function()
      return reply
    end,
    close = function()
      sock:close()
    end,
    status = function(self)
      wait(path, function()
        return done
      end)
      self.close()
      return tonumber(reply:match("^HTTP/1.1 (%d+)"))
    end,
  }
end

--- Start a language server for the current buffer that answers with `handlers`.
local function language_server(capabilities, handlers)
  local function handle(method, params)
    return handlers[method] and handlers[method](params)
  end
  handlers.initialize = function()
    return { capabilities = capabilities }
  end
  local client = assert(vim.lsp.get_client_by_id(vim.lsp.start({
    name = "fake",
    root_dir = dir,
    cmd = function()
      return {
        request = function(method, params, callback)
          vim.schedule(function()
            callback(nil, handle(method, params))
          end)
          return true, 1
        end,
        notify = function(method, params)
          handle(method, params)
          return true
        end,
        is_closing = function()
          return false
        end,
        terminate = function() end,
      }
    end,
  })))
  wait("the fake server", function()
    return client.initialized
  end)
  return client
end

local tests = {}

function tests.a_bare_start_loads_no_tool()
  fn.mkdir("lazy/sub", "p")
  write("lazy/late.lua", [[
    local heavy = vim.tbl_filter(function(name)
      return package.loaded["weld." .. name] ~= nil
    end, { "explorer", "replace", "trouble", "todo", "liveserver", "mdpreview", "markdown", "http" })
    vim.cmd.edit("sub")
    vim.wait(2000, function()
      return vim.bo.filetype == "weld_explorer"
    end, 10)
    io.write(table.concat(heavy, " ") .. "|" .. vim.bo.filetype .. "|" .. vim.fn.exists(":Explore"))
    vim.cmd("qa!")
  ]])
  local init = api.nvim_get_runtime_file("lua/weld/init.lua", false)[1]:gsub("lua/weld/init.lua$", "nvim-config/init.lua")
  local out = vim.system({ vim.v.progpath, "--headless", "-n", "-i", "NONE", "-u", init, "+luafile late.lua" }, {
    cwd = dir .. "/lazy",
  }):wait(20000)
  eq("|weld_explorer|2", out.stdout, "loaded | after :edit directory | netrw")
end

function tests.explorer_helpers()
  local I = require("weld.explorer")._internal
  eq({ "a1.lua", "a2.lua", "b.lua" }, I.brace_expand("{a{1..2},b}.lua"), "nested braces")
  eq({ "08", "09", "10" }, I.brace_expand("{08..10}"), "padded range")
  eq({ "plain" }, I.brace_expand("plain"), "no braces")
  eq("a\nb\\n", I.unescape_name(I.escape_name("a\nb\\n")), "newline in a name")
  eq({ "0 B", "1 KB", "1.5 MB" }, vim.tbl_map(I.human_size, { 0, 1024, 1.5 * 1024 ^ 2 }), "sizes")
end

function tests.explorer_renames_with_the_language_server()
  write("tree/old.lua", "return 1\n")
  write("tree/user.lua", "require('old')\n")
  vim.cmd.edit("tree/old.lua")
  api.nvim_buf_set_lines(0, 0, -1, false, { "return 2" })
  vim.cmd("silent write")
  local seen = {}
  local at = { line = 0, character = 9 }
  local edit = { range = { start = at, ["end"] = { line = 0, character = 12 } }, newText = "new" }
  local rename = { filters = { { pattern = { glob = "**" } } } }
  local client = language_server({ workspace = { fileOperations = { willRename = rename, didRename = rename } } }, {
    ["workspace/willRenameFiles"] = function(params)
      seen[#seen + 1] = "will " .. vim.fs.basename(params.files[1].newUri)
      return { changes = { [vim.uri_from_fname(dir .. "/tree/user.lua")] = { edit } } }
    end,
    ["workspace/didRenameFiles"] = function()
      seen[#seen + 1] = "did"
    end,
  })
  vim.cmd("Neotree dir=" .. dir .. "/tree")
  wait("the tree", function()
    return vim.bo.filetype == "weld_explorer" and row_of("old.lua")
  end)
  api.nvim_win_set_cursor(0, { row_of("old.lua"), 0 })
  feed("r")
  api.nvim_buf_set_lines(0, 0, -1, false, { "new.lua" })
  feed("<cr>")
  wait("the rename", function()
    return #seen == 2
  end)
  eq({ "will new.lua", "did" }, seen, "messages")
  eq("return 2\n", read("tree/new.lua"), "renamed file")
  assert(not vim.uv.fs_stat("tree/old.lua"), "the old file is gone")
  eq(1, fn.bufloaded(dir .. "/tree/new.lua"), "the buffer follows")
  eq(0, fn.bufexists(dir .. "/tree/old.lua"), "the old buffer is gone")
  eq({ "require('new')" }, lines(fn.bufnr(dir .. "/tree/user.lua")), "workspace edit")
  vim.cmd("Neotree close")
  client:stop(true)
end

--- Open the tree of `path` with `args` and wait until it shows `text`.
local function tree(path, text, args)
  vim.cmd("Neotree dir=" .. path .. " " .. (args or ""))
  wait("the tree with " .. text, function()
    return vim.bo.filetype == "weld_explorer" and row_of(text)
  end)
end

function tests.explorer_ranks_the_filter_as_neo_tree()
  for _, name in ipairs({ "lua/all.lua", "init.lua", "lunar/x/a.txt", "readme" }) do
    write("rank/" .. name, "")
  end
  tree(dir .. "/rank", "init.lua")
  local buf = api.nvim_get_current_buf()
  feed("#")
  api.nvim_buf_set_lines(0, 0, -1, false, { "lua" })
  api.nvim_exec_autocmds("TextChangedI", { buffer = 0 })
  wait("the filter", function()
    return row_of("all.lua", buf) and not row_of("readme", buf)
  end)
  assert(row_of("a.txt", buf), "the path counts, letters in order are enough")
  feed("<esc>")
  vim.cmd("Neotree close")
end

function tests.explorer_moves_and_window_picker()
  write("move/sub/a.txt", "")
  tree(dir .. "/move", "sub")
  api.nvim_win_set_cursor(0, { row_of("sub"), 0 })
  feed("m")
  eq({ "" }, lines(), "a directory is moved into an empty path")
  feed("<esc>")
  tree(dir .. "/move", "sub")
  api.nvim_win_set_cursor(0, { row_of("sub"), 0 })
  feed("w")
  wait("the open directory", function()
    return row_of("a.txt")
  end)
  api.nvim_win_set_cursor(0, { row_of("a.txt"), 0 })
  local messages = fn.execute("messages clear | normal w")
  assert((messages .. fn.execute("messages")):find("install window-picker", 1, true), "as neo-tree without the plugin")
  eq("weld_explorer", vim.bo.filetype, "nothing was opened")
  vim.cmd("Neotree close")
end

function tests.explorer_fills_the_right_side()
  for i = 1, 80 do
    write(("panel/%02d.txt"):format(i), "")
  end
  write("panel-short/a.txt", "")
  vim.cmd.edit(dir .. "/panel/40.txt")
  local code = api.nvim_get_current_win()
  local cursor = vim.o.guicursor
  tree(dir .. "/panel", "80.txt")
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  local row, col = unpack(api.nvim_win_get_position(win))
  local height, width = api.nvim_win_get_height(win), api.nvim_win_get_width(win)
  eq({ 0, vim.o.columns }, { api.nvim_win_get_position(code)[2], col + width }, "code at the left, tree at the right")
  api.nvim__inspect_cell(1, 0, 0) -- the first call empties the highlight tables
  --- Text of a row of the window, and whether the row has one background from side to side, and which.
  local function screen(line)
    vim.cmd("redraw!")
    local text, tones = "", {}
    for i = 1, width do
      local cell = api.nvim__inspect_cell(1, row + line - 1, col + i - 1)
      text = text .. cell[1]
      tones[cell[2].background or -1] = true
    end
    eq(1, vim.tbl_count(tones), "backgrounds in: " .. text)
    return text, (next(tones))
  end
  local function group(name)
    return api.nvim_get_hl(0, { name = name, link = false }).bg
  end
  local panel, chosen = group("WeldPanel"), group("WeldTreeRow")
  local function filled(what, current)
    for line = 1, height do
      local text, tone = screen(line)
      eq(line == current and chosen or panel, tone, ("%s: row %d: %s"):format(what, line, text))
    end
  end
  local cover = vim.iter(vim.tbl_map(api.nvim_win_get_config, api.nvim_tabpage_list_wins(0))):find(function(config)
    return config.win == win
  end)
  eq({ 0, -1, height, 1 }, { cover.row, cover.col, cover.height, cover.width }, "the separator is covered")
  assert(vim.o.guicursor ~= cursor, "the row is the cursor")
  for _, keys in ipairs({ "gg", "20j", "<C-e>", "<C-e>", "<C-y>", "G", "<C-y>", "k", "<C-y>", "gg", "G" }) do
    feed(keys)
    api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
    filled(keys, fn.winline())
  end
  assert(screen(height):find("80.txt", 1, true), "the last file is in the last row")

  api.nvim_set_current_win(code)
  eq(cursor, vim.o.guicursor, "the cursor of the code")
  vim.cmd("Neotree dir=" .. dir .. "/panel-short")
  wait("the short tree", function()
    return #lines(buf) == 2
  end)
  api.nvim_set_current_win(code)
  chosen = group("WeldTreeRowCalm")
  filled("a short tree", fn.line(".", win))
  eq((" "):rep(width), (screen(3)), "nothing below a short tree")
  vim.cmd("Neotree close")
  eq(1, #api.nvim_tabpage_list_wins(0), "no float is left")
  eq(cursor, vim.o.guicursor, "the cursor after closing")
end

function tests.explorer_draws_arrows_and_guides()
  for _, name in ipairs({ "a/b/c.txt", "a/b/d.txt", "a/e.txt", "z.txt" }) do
    write("guides/" .. name, "")
  end
  vim.cmd.edit(dir .. "/guides/a/b/c.txt")
  tree(dir .. "/guides", "c.txt")
  local rows = vim.tbl_map(function(line)
    return line:match("^ (.-) *$")
  end, vim.list_slice(lines(), 2, 7))
  local function starts(row, text)
    eq(text, rows[row]:sub(1, #text), rows[row])
  end
  starts(1, "\u{f47c} ")
  starts(2, "  \u{f47c} ")
  starts(3, "  │ │ ")
  starts(4, "  │ └ ")
  starts(5, "  └ ")
  starts(6, "  ")
  assert(rows[6]:find("z.txt", 1, true), rows[6])
  vim.cmd("Neotree close")
end

function tests.explorer_git_base()
  local function git(...)
    local out = vim.system({ "git", "-C", dir .. "/base", "-c", "user.name=t", "-c", "user.email=t@t", ... }):wait()
    assert(out.code == 0, out.stderr)
  end
  write("base/old.txt", "1\n")
  vim.system({ "git", "init", "-q", "-b", "main", dir .. "/base" }):wait()
  git("add", ".")
  git("commit", "-qm", "one")
  write("base/new.txt", "1\n")
  git("add", ".")
  git("commit", "-qm", "two")
  vim.cmd.cd("base")
  tree(dir .. "/base", "new.txt", "git_status git_base=HEAD~1")
  assert(not row_of("old.txt"), "only what changed since the base")
  vim.cmd("Neotree close")
  vim.cmd.cd("..")
end

function tests.explorer_lists_terminals()
  write("term/a.txt", "")
  vim.cmd.edit("term/a.txt")
  vim.cmd.cd("term")
  vim.cmd("terminal sleep 60")
  local buf = api.nvim_get_current_buf()
  tree(dir .. "/term", "sleep", "buffers")
  assert(row_of("terminals") < row_of("sleep"), "in a group of their own")
  api.nvim_win_set_cursor(0, { row_of("sleep"), 0 })
  feed("<cr>")
  eq(buf, api.nvim_get_current_buf(), "opened")
  vim.cmd("Neotree close")
  api.nvim_buf_delete(buf, { force = true })
  vim.cmd.cd("..")
end

function tests.trouble_call_hierarchy()
  write("calls/a.txt", "function target()\n  helper()\nend\n\nfunction caller()\n  target() target()\nend\n")
  write("calls/b.txt", "function helper()\nend\n")
  vim.cmd.edit("calls/a.txt")
  local function range(line, from, to)
    return { start = { line = line, character = from }, ["end"] = { line = line, character = to } }
  end
  local function item(name, file, line)
    local at = range(line, 9, 9 + #name)
    return { name = name, kind = 12, uri = vim.uri_from_fname(dir .. "/calls/" .. file), range = at, selectionRange = at }
  end
  local client = language_server({ callHierarchyProvider = true }, {
    ["textDocument/prepareCallHierarchy"] = function()
      return { item("target", "a.txt", 0) }
    end,
    ["callHierarchy/incomingCalls"] = function()
      return { { from = item("caller", "a.txt", 4), fromRanges = { range(5, 2, 8), range(5, 11, 17) } } }
    end,
    ["callHierarchy/outgoingCalls"] = function()
      return { { to = item("helper", "b.txt", 0), fromRanges = { range(1, 2, 8) } } }
    end,
  })
  local main = api.nvim_get_current_win()
  vim.cmd("Trouble lsp_incoming_calls focus=true")
  wait("both calls", function()
    return row_of("caller() 6:3") and row_of("caller() 6:12")
  end)
  api.nvim_win_set_cursor(0, { row_of("6:12"), 0 })
  feed("<cr>")
  eq({ 6, 11 }, api.nvim_win_get_cursor(main), "the call site")
  vim.cmd("Trouble lsp_incoming_calls close")
  vim.cmd("Trouble lsp_outgoing_calls focus=true")
  wait("the called function", function()
    return row_of("helper() 1:10")
  end)
  feed("G<cr>")
  eq("b.txt", fn.expand("%:t"), "its file")
  vim.cmd("Trouble lsp_outgoing_calls close")
  client:stop(true)
end

function tests.trouble_commands_and_filters()
  local I = require("weld.trouble")._internal
  local parsed, errors = I.parse_command("diagnostics toggle filter.buf=0 win = { position = left } focus=true")
  eq({}, errors, "errors")
  eq({
    action = "toggle",
    opts = { mode = "diagnostics", filter = { buf = 0 }, win = { position = "left" }, focus = true },
  }, parsed, "command")
  _, errors = I.parse_command("nonsense")
  eq({ "Unknown argument: nonsense" }, errors, "unknown word")
  eq("loclist", I.resolve("loclist").mode, "the outer mode wins")
  eq("loclist", I.resolve("loclist").source, "own field")
  eq(I.resolve("qflist").format, I.resolve("loclist").format, "inherited field")
end

function tests.trouble_lists_and_jumps()
  write("t/a.txt", "one\ntwo\nthree\n")
  write("t/b.txt", "four\n")
  vim.cmd.edit("t/a.txt")
  local main = api.nvim_get_current_win()
  fn.setqflist({}, " ", {
    items = {
      { filename = "t/a.txt", lnum = 3, col = 2, text = "third" },
      { filename = "t/b.txt", lnum = 1, col = 1, text = "fourth" },
      { filename = "t/a.txt", lnum = 1, col = 1, text = "first" },
    },
  })
  feed("<leader>xQ")
  wait("the list", function()
    return vim.tbl_contains(vim.tbl_map(function(win)
      return vim.bo[api.nvim_win_get_buf(win)].filetype
    end, api.nvim_list_wins()), "weld_trouble")
  end)
  local trouble = require("weld.trouble")
  assert(trouble.is_open("qflist"), "open")
  trouble.focus("qflist")
  wait("rows", function()
    return row_of("first") and row_of("third") and row_of("fourth")
  end)
  assert(row_of("a.txt") < row_of("first") and row_of("first") < row_of("third"), "grouped and sorted")
  api.nvim_win_set_cursor(0, { row_of("third"), 0 })
  feed("<cr>")
  wait("the jump", function()
    return api.nvim_get_current_win() == main
  end)
  eq({ 3, 1 }, api.nvim_win_get_cursor(main), "jump position")
  feed("<leader>xQ")
  assert(not trouble.is_open("qflist"), "closed")

  trouble.open_items({ { filename = dir .. "/t/b.txt", lnum = 1, col = 2, text = "from the picker" } })
  wait("picker items", function()
    for _, win in ipairs(api.nvim_list_wins()) do
      local buf = api.nvim_win_get_buf(win)
      if vim.bo[buf].filetype == "weld_trouble" and table.concat(lines(buf), "\n"):find("b.txt", 1, true) then
        return true
      end
    end
  end)
  trouble.close()
end

function tests.trouble_symbols_in_the_statusline()
  vim.cmd.edit("symbols.txt")
  api.nvim_buf_set_lines(0, 0, -1, false, { "start", "function M.run()", "  return 1", "end", "" })
  local range = { start = { line = 1, character = 0 }, ["end"] = { line = 3, character = 3 } }
  local client = language_server({ documentSymbolProvider = true }, {
    ["textDocument/documentSymbol"] = function()
      return { { name = "M.run", kind = 12, range = range, selectionRange = range } }
    end,
  })
  local trouble = require("weld.trouble")
  local function shows_symbol(row)
    api.nvim_win_set_cursor(0, { row, 0 })
    api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
    return function()
      return trouble.statusline():find("M.run", 1, true) ~= nil
    end
  end
  wait("the symbol under the cursor", shows_symbol(3))
  local shown = shows_symbol(5)
  wait("no symbol there", function()
    return not shown()
  end)
  client:stop(true)
  vim.cmd("bwipeout!")
end

function tests.todo_marks_comments_only()
  vim.cmd.edit("todo.lua")
  api.nvim_buf_set_lines(0, 0, -1, false, {
    "-- TODO: first",
    "--       goes on",
    'local s = "TODO: text"',
    "-- FIXME(me): nope, FIXME: yes",
    "s = 1",
    "-- TODOS: nope",
  })
  vim.treesitter.start(0, "lua")
  require("weld.todo").highlight(api.nvim_get_current_buf(), 0, 5)
  local ns, rows = api.nvim_get_namespaces().weld_todo_hl, {}
  for _, mark in ipairs(api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
    if (mark[4].hl_group or ""):find("^TodoFg") then
      rows[#rows + 1] = { mark[2], mark[4].hl_group }
    end
  end
  eq({ { 0, "TodoFgTODO" }, { 1, "TodoFgTODO" }, { 3, "TodoFgFIX" } }, rows, "marked rows")
  write("t/todo.txt", "x\n# HACK: here\n# INFO nothing\n")
  local hits
  require("weld.todo").search({ cwd = dir .. "/t" }, function(found)
    hits = found
  end)
  wait("the todo search", function()
    return hits
  end)
  eq({ { 2, 3, "HACK", "here" } }, vim.tbl_map(function(hit)
    return { hit.lnum, hit.col, hit.tag, hit.message }
  end, hits), "todo search")
  vim.cmd("bwipeout!")
end

--- Search in `r/`, change something, replace everything.
local function replace(before)
  local s = require("weld.replace").open({ cwd = dir .. "/r", prefills = { search = "foo", replacement = "bar" } })
  wait("results", function()
    return s.count > 0
  end)
  before()
  api.nvim_set_current_buf(s.buf)
  vim.cmd.stopinsert()
  for _, action in ipairs(require("weld.replace").actions) do
    if action.text == "Replace" then
      action.run(s)
    end
  end
end

function tests.todo_picker()
  write("todos/a.lua", "-- TODO: one\n-- HACK: two\n")
  vim.cmd.cd("todos")
  local picker = require("weld.picker").todo_comments({ keywords = { "TODO" } })
  wait("the results", function()
    return #picker.items > 0
  end)
  eq({ "a.lua:1:4:-- TODO: one" }, vim.tbl_map(function(item)
    return item.text
  end, picker.items), "only the wanted keyword")
  eq("todo_comments", picker.source_name, "source name")
  picker.picker:close()
  vim.cmd.cd("..")
end

function tests.replace_never_loses_edits()
  for _, name in ipairs({ "clean", "open", "stale", "unsaved" }) do
    write("r/" .. name .. ".txt", "foo\n")
  end
  vim.cmd.edit("r/open.txt")
  local open = api.nvim_get_current_buf()
  vim.cmd.edit("r/unsaved.txt")
  local unsaved = api.nvim_get_current_buf()
  -- `:checktime` only reloads what is on screen.
  vim.cmd("sbuffer " .. open)
  api.nvim_buf_set_lines(unsaved, 0, -1, false, { "foo, being edited" })
  replace(function()
    write("r/stale.txt", "foo, changed by someone else\n")
  end)
  wait("the replacement", function()
    return read("r/clean.txt") == "bar\n" and read("r/open.txt") == "bar\n"
  end)
  wait("the reload", function()
    return lines(open)[1] == "bar"
  end)
  vim.wait(100)
  eq("bar, changed by someone else\n", read("r/stale.txt"), "file changed since the search")
  eq("bar\n", read("r/unsaved.txt"), "file with unsaved changes")
  eq({ "foo, being edited" }, lines(unsaved), "unsaved text")
  api.nvim_buf_call(open, function()
    vim.cmd("silent undo")
  end)
  eq({ "foo" }, lines(open), "undo after the reload")
  require("weld.replace").close()
  vim.cmd("silent! bwipeout! " .. open .. " " .. unsaved)
end

function tests.harpoon()
  local harpoon = require("weld.harpoon")
  harpoon.setup({ state_file = dir .. "/harpoon.json" })
  for _, name in ipairs({ "h1.txt", "h2.txt", "h3.txt" }) do
    write(name, "1\n2\n3\n")
    vim.cmd.edit(name)
    api.nvim_win_set_cursor(0, { 2, 0 })
    feed("<leader>H")
  end
  local function paths()
    return vim.tbl_map(function(item)
      return item.path
    end, harpoon.list())
  end
  eq({ "h1.txt", "h2.txt", "h3.txt" }, paths(), "added")
  eq(3, harpoon.add(), "adding twice keeps the slot")
  feed("<leader>h")
  api.nvim_buf_set_lines(0, 0, -1, false, { "h3.txt", "", "h1.txt" })
  feed("q")
  eq({ "h3.txt", "", "h1.txt" }, paths(), "edited in the menu")
  vim.cmd("silent bwipeout! h1.txt")
  feed("<leader>3")
  eq("h1.txt", fn.expand("%:t"), "selected")
  eq({ 2, 0 }, api.nvim_win_get_cursor(0), "position")
  eq({}, harpoon.list("/elsewhere"), "one list per directory")
  write("harpoon.json", "{ broken")
  harpoon.add()
  eq("{ broken", read("harpoon.json"), "an unreadable file is not overwritten")
  fn.delete("harpoon.json")
end

function tests.sessions()
  local sessions = require("weld.sessions")
  sessions.setup({ dir = dir .. "/sessions" })
  sessions.stop()
  fn.mkdir("proj")
  vim.cmd.cd("proj")
  eq(false, sessions.load(), "nothing saved")
  write("one.txt", "1\n")
  vim.cmd("silent %bwipeout!")
  vim.cmd.edit("one.txt")
  sessions.save()
  eq({ dir .. "/sessions/" .. fn.getcwd():gsub("/", "%%") .. ".vim" }, sessions.list(), "file name")
  vim.cmd("silent %bwipeout!")
  eq(true, sessions.load(), "loaded")
  eq("one.txt", fn.expand("%:t"), "restored buffer")
  vim.cmd.cd("..")
end

function tests.colours()
  local function marks(name, text)
    vim.cmd.edit(name)
    api.nvim_buf_set_lines(0, 0, -1, false, text)
    require("weld.visuals").refresh(0)
    local ns = api.nvim_get_namespaces().weld_visuals_hex
    return vim.tbl_map(function(mark)
      return { mark[2], mark[3], mark[4].end_col, ("%06x"):format(api.nvim_get_hl(0, { name = mark[4].hl_group }).bg) }
    end, api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true }))
  end
  local text = { "#ff0000 #0f0 #add", "bg-red-500" }
  eq({ { 0, 0, 7, "ff0000" }, { 0, 8, 12, "00ff00" } }, marks("c.lua", text), "outside tailwind files")
  eq({ 1, 0, 10, "ef4444" }, marks("c.html", text)[3], "tailwind")
end

function tests.markdown_tables_share_the_width()
  local md = require("weld.markdown")
  eq({ 5, 5 }, md.allocate({ 5, 5 }, { 3, 3 }, 20), "fits")
  eq({ 4, 8, 8 }, md.allocate({ 4, 30, 30 }, { 3, 3, 3 }, 20), "narrow columns keep their width")
  eq(nil, md.allocate({ 30, 30 }, { 10, 10 }, 15), "too narrow")
  local function wrapped(text, limit)
    local units = vim.tbl_map(function(char)
      return { text = char, width = api.nvim_strwidth(char) }
    end, fn.split(text, "\\zs"))
    return vim.tbl_map(function(line)
      return line[1] and line[1][1] or ""
    end, md.wrap(units, limit))
  end
  eq({ "one two", "three" }, wrapped("one two three", 8), "at spaces")
  eq({ "abcd", "ef" }, wrapped("abcdef", 4), "long word")
  eq(2, #wrapped("日本", 1), "a wide character in a one-cell column")
end

function tests.markdown_shows_the_cursor_line_raw()
  vim.cmd.edit("doc.md")
  api.nvim_buf_set_lines(0, 0, -1, false, { "# Title", "", "- item", "", "> quote", "", "text" })
  local ns = api.nvim_get_namespaces().weld_markdown
  local function rows()
    local seen = {}
    for _, mark in ipairs(api.nvim_buf_get_extmarks(0, ns, 0, -1, {})) do
      seen[mark[2]] = true
    end
    return seen
  end
  local function at(row)
    api.nvim_win_set_cursor(0, { row, 0 })
    api.nvim_exec_autocmds("CursorMoved", { buffer = 0 })
  end
  at(7)
  wait("rendering", function()
    return rows()[2] and rows()[4]
  end)
  at(3)
  wait("the raw cursor line", function()
    return not rows()[2] and rows()[4]
  end)
  at(7)
  wait("the line rendered again", function()
    return rows()[2]
  end)
  feed("<leader>um")
  wait("toggled off", function()
    return next(rows()) == nil
  end)
  feed("<leader>um")
  wait("toggled on", function()
    return rows()[2]
  end)
  vim.cmd("bwipeout!")
end

function tests.markdown_keeps_readonly_cursor_line_rendered()
  vim.cmd.enew()
  local buf = api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  api.nvim_buf_set_lines(buf, 0, -1, false, { "- item", "> quote", "&nbsp;dotenv\\_path" })
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "markdown"
  local ns = api.nvim_get_namespaces().weld_markdown
  local function rows()
    local seen = {}
    for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})) do
      seen[mark[2]] = true
    end
    return seen
  end
  wait("readonly rendered", function()
    return rows()[0] and rows()[1]
  end)
  api.nvim_win_set_cursor(0, { 1, 0 })
  api.nvim_exec_autocmds("CursorMoved", { buffer = buf })
  vim.wait(100)
  eq(true, rows()[0] and rows()[1], "marks stay on cursor line in readonly markdown")
  eq({ 2, "nvic" }, { vim.wo.conceallevel, vim.wo.concealcursor }, "readonly conceal options")
  vim.cmd("bwipeout!")
end

function tests.live_server()
  write("web/index.html", "<html><body>hi</body></html>")
  write("web/a b.css", "a{}")
  write("web/sub/x.txt", "x")
  write("secret.txt", "secret")
  vim.uv.fs_symlink(dir .. "/secret.txt", dir .. "/web/link.txt")
  local live = require("weld.liveserver")
  live.start({ dir = dir .. "/web", open_browser = false })
  local port = tonumber(live.status().url:match(":(%d+)$"))
  local page = http(port, "/")
  eq(200, page:status(), "index")
  assert(page.text():find("hi", 1, true) and page.text():find("<script", 1, true), "the reload script is added")
  eq(200, http(port, "/a%20b.css"):status(), "encoded name")
  eq(301, http(port, "/sub"):status(), "directory without a slash")
  eq(404, http(port, "/../secret.txt"):status(), "parent directory")
  eq(404, http(port, "/%2e%2e/secret.txt"):status(), "encoded parent directory")
  eq(404, http(port, "/link.txt"):status(), "link that leaves the root")

  local stream = http(port, "/__live/events", "")
  wait("the stream", function()
    return stream.text():find("event-stream", 1, true)
  end)
  write("web/a b.css", "b{}")
  wait("a stylesheet reload", function()
    return stream.text():find('"css":true', 1, true)
  end)
  write("web/index.html", "<html><body>bye</body></html>")
  wait("a page reload", function()
    return stream.text():find('"css":false', 1, true)
  end)
  stream.close()
  live.stop()
  eq(false, live.status().running, "stopped")
end

function tests.markdown_preview()
  write("img.png", "\137PNG")
  write("notes.txt", "private")
  vim.cmd.edit("page.md")
  api.nvim_buf_set_lines(0, 0, -1, false, { "# Hello" })
  local preview = require("weld.mdpreview")
  preview.start({ open = false })
  local port, path = preview.status().port, "/page/" .. api.nvim_get_current_buf()
  local page = http(port, path)
  eq(200, page:status(), "page")
  assert(page.text():find("Content-Security-Policy", 1, true), "document scripts are blocked")
  eq(403, http(port, path, nil, "evil.example"):status(), "foreign Host")
  preview.stop()
  eq(false, preview.status().running, "stopped")
  vim.cmd("bwipeout!")
end

local failed = 0
for name, run in vim.spairs(tests) do
  vim.cmd("silent! only")
  local ok, err = xpcall(run, debug.traceback)
  vim.cmd.stopinsert()
  if not ok then
    failed = failed + 1
    io.stderr:write(("FAIL %s: %s\n"):format(name, err))
  end
end
vim.cmd.cd("/")
fn.delete(dir, "rf")
if failed > 0 then
  vim.cmd("cq 1")
end
print("WELD_TOOLS_PASSED")
vim.cmd("qa!")
