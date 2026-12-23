-- Regression checks for the UI layer, driven through a real Neovim TUI.
-- Run with: nvim --headless -u NONE -l tests/ui.lua

local root = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"))
local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
local file = dir .. "/a.txt"
vim.fn.writefile({ "one two three four", "beta gamma", "one (two) three", "delta", "one end" }, file)

-- Yanks must never reach the real clipboard of whoever runs this. Loaded after the config, which picks its own
-- provider inside tmux and over SSH.
local clipboard = ([[lua dofile(%q) vim.g.loaded_clipboard_provider = nil
  vim.cmd.runtime("autoload/provider/clipboard.vim")]]):format(root .. "/tests/clipboard.lua")

-- A TUI on a pty (a UI attached over RPC cannot be driven from another Neovim).
local job, chan, pid
local function start(...)
  local sock = vim.fn.tempname()
  job = vim.fn.jobstart(
    { vim.v.progpath, "--listen", sock, "-i", "NONE", "-n", "-u", root .. "/nvim-config/init.lua", ... },
    { pty = true, width = 100, height = 30, cwd = dir, env = { XDG_STATE_HOME = dir, TERM = "xterm-256color" } }
  )
  assert(
    vim.wait(5000, function()
      return vim.uv.fs_stat(sock) ~= nil
    end, 20),
    "nvim did not start"
  )
  chan = vim.fn.sockconnect("pipe", sock, { rpc = true })
  pid = vim.rpcrequest(chan, "nvim_call_function", "getpid", {})
end
start("-c", clipboard, file)

local function lua(code, ...)
  -- a request to a Neovim that waits for the rest of a command would never return
  assert(
    vim.wait(3000, function()
      return not vim.rpcrequest(chan, "nvim_get_mode").blocking
    end, 5),
    "Neovim is stuck in " .. vim.inspect(vim.rpcrequest(chan, "nvim_get_mode"))
  )
  return vim.rpcrequest(chan, "nvim_exec_lua", code, { ... })
end

local function wait(what, fn)
  assert(vim.wait(5000, fn, 20), "timed out: " .. what)
end

local function input(keys)
  vim.rpcrequest(chan, "nvim_input", keys)
end

local function floats(ft)
  return lua(
    [[
    local ret = {}
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local buf = vim.api.nvim_win_get_buf(win)
      local config = vim.api.nvim_win_get_config(win)
      if config.relative ~= "" and not config.hide and vim.bo[buf].filetype:find(...) then
        ret[#ret + 1] = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
      end
    end
    return table.concat(ret, "\n")
    ]],
    ft or "."
  )
end

local function splits()
  return lua([[
    return #vim.tbl_filter(function(win)
      return vim.api.nvim_win_get_config(win).relative == ""
    end, vim.api.nvim_tabpage_list_wins(0))
  ]])
end

local function line(n)
  return lua("return vim.api.nvim_buf_get_lines(0, ... - 1, ..., false)[1]", n)
end

local function reset()
  input("<Esc><Esc>")
  vim.wait(100)
  lua(
    [[
    vim.cmd("silent! only | silent! edit! " .. vim.fn.fnameescape(...) .. " | normal! gg0")
  ]],
    file
  )
  vim.wait(120)
end

local failed = 0
local function check(name, fn)
  reset()
  local ok, err = pcall(fn)
  if not ok then
    failed = failed + 1
  end
  io.stdout:write((ok and "ok   " or "FAIL ") .. name .. (ok and "" or ": " .. tostring(err)) .. "\n")
  io.stdout:flush()
end

-- An RPC request to a blocked Neovim never returns: fail instead of hanging.
local watchdog = assert(vim.uv.new_timer())
watchdog:start(120000, 0, function()
  io.stdout:write("FAIL  timed out\n")
  io.stdout:flush()
  vim.uv.kill(pid, "sigkill")
  os.exit(1)
end)

wait("startup", function()
  return lua("return vim.v.vim_did_enter") == 1
end)
vim.wait(500)
assert(lua("return vim.fn['provider#clipboard#Executable']()") == "test", "the clipboard is not isolated")

-- which-key ---------------------------------------------------------------------------------------

check("popup appears for <leader> and <Esc> closes it", function()
  input(" ")
  wait("popup", function()
    return floats("weld_whichkey"):find("Harpoon", 1, true) ~= nil
  end)
  local gap = lua([[
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "weld_whichkey" then
        local config = vim.api.nvim_win_get_config(win)
        return { config.col, vim.o.lines - vim.o.cmdheight - config.row - config.height - 2, config.width }
      end
    end
  ]])
  assert(gap[1] == 1 and gap[2] == 1 and gap[3] <= 58, "not at the bottom left: " .. vim.inspect(gap))
  input("<Esc>")
  wait("closed", function()
    return floats("weld_whichkey") == ""
  end)
end)

check("unknown leader keys only close the popup", function()
  for _, keys in ipairs({ " z", " fx", " gz" }) do
    input(keys:sub(1, 1))
    vim.wait(300)
    input(keys:sub(2))
    vim.wait(150)
    assert(line(1) == "one two three four", keys .. " changed the buffer: " .. line(1))
    input("<Esc>")
  end
  assert(floats("weld_whichkey") == "", "popup still open")
end)

check("fast typing reaches the mapping and the native keys", function()
  input(" wv")
  wait("split", function()
    return splits() == 2
  end)
  input(" wr") -- not listed anywhere: proxied to <C-w>r
  vim.wait(150)
  assert(line(1) == "one two three four", "<leader>wr edited the buffer")
  input(" wq")
  wait("quit", function()
    return splits() == 1
  end)
end)

check("counts, registers, operators and dot-repeat", function()
  input('w"adiw')
  vim.wait(150)
  assert(line(1) == "one  three four", line(1))
  assert(lua("return vim.fn.getreg('a')") == "two", "register a")
  input("w.")
  vim.wait(150)
  assert(line(1) == "one   four", line(1))
  input("ggd2j")
  vim.wait(150)
  assert(line(1) == "delta", line(1))
  input("u3gg")
  vim.wait(150)
  assert(lua("return vim.fn.line('.')") == 3, "3gg")
  input("0gUiw")
  vim.wait(150)
  assert(line(3) == "ONE (two) three", line(3))
end)

check("slow operators go through the popup", function()
  input("w")
  input("d")
  wait("operator popup", function()
    return floats("weld_whichkey"):find("Next word", 1, true) ~= nil
  end)
  vim.wait(400) -- `i` is a mapping and a group: only past 'timeoutlen' does it open the popup
  input("i")
  wait("inside popup", function()
    return floats("weld_whichkey"):find("inner word", 1, true) ~= nil
  end)
  input("w")
  wait("deleted", function()
    return line(1) == "one  three four"
  end)
  input("d")
  vim.wait(300)
  input("<Esc>")
  vim.wait(100)
  assert(vim.rpcrequest(chan, "nvim_get_mode").mode == "n" and line(1) == "one  three four", "<Esc> cancels")
end)

check("macros record and replay real keys", function()
  input("qqdiwjq")
  vim.wait(200)
  assert(lua("return vim.fn.getreg('q')") == "diwj", lua("return vim.fn.keytrans(vim.fn.getreg('q'))"))
  input("0@q@@")
  vim.wait(300)
  assert(line(2) == " gamma" and line(3) == " (two) three" and line(4) == "delta", line(3))
end)

check("window hydra keeps going until <Esc>", function()
  input("<C-w> ")
  wait("hydra", function()
    return floats("weld_whichkey"):find("Split window", 1, true) ~= nil
  end)
  input("v")
  vim.wait(300)
  input("s")
  wait("two splits", function()
    return splits() == 3 and floats("weld_whichkey") ~= ""
  end)
  input("<Esc>")
  wait("closed", function()
    return floats("weld_whichkey") == ""
  end)
end)

check("toggles show their live state", function()
  input(" u")
  wait("toggles", function()
    return floats("weld_whichkey"):find("Disable Relative Number", 1, true) ~= nil
  end)
  input("L")
  wait("toggled", function()
    return lua("return not vim.wo.relativenumber")
  end)
  input(" u")
  wait("other label", function()
    return floats("weld_whichkey"):find("Enable Relative Number", 1, true) ~= nil
  end)
  input("L")
end)

-- noice -------------------------------------------------------------------------------------------

local function mode()
  return vim.rpcrequest(chan, "nvim_get_mode").mode
end

local function gone(ft)
  wait(ft .. " closed", function()
    return floats(ft) == ""
  end)
end

check("the command line takes the place of the island, search stays at the bottom", function()
  local function screen(row)
    return lua(
      [[local row = ...
      return vim.iter(vim.fn.range(1, vim.o.columns)):map(function(col)
        return vim.fn.screenstring(row, col)
      end):join("")]],
      row
    )
  end
  input(":")
  wait("the hint", function()
    return screen(2):find("\u{25cf} Command", 1, true) ~= nil
  end)
  input("lua vim.g.answer = 42")
  wait("popup", function()
    return floats("weld_noice"):find("vim.g.answer = 42", 1, true) ~= nil
  end)
  local pos = lua("return require('weld.noice').cmdline_pos()")
  assert(pos[1] == 2 and pos[2] > 10 and pos[3] == 2, vim.inspect(pos))
  assert(not screen(2):find("Command", 1, true), "the hint stays over the text")
  local function away()
    return not lua("return vim.api.nvim_eval_statusline(vim.o.tabline, { use_tabline = true }).str"):find(
      "a.txt",
      1,
      true
    )
  end
  assert(away(), "the island shows beside the command line")
  input("<CR>")
  gone("weld_noice")
  assert(lua("return vim.g.answer") == 42)
  wait("the island is back", function()
    lua([[require("weld.ui").hide()]])
    return not away()
  end)

  input("/gamma")
  wait("search line", function()
    return floats("weld_noice"):find("gamma", 1, true) ~= nil
  end)
  assert(lua("return require('weld.noice').cmdline_pos()")[1] == 29, "search is not at the bottom")
  input("<CR>")
  gone("weld_noice")
  assert(lua("return vim.fn.line('.')") == 2)

  input(":" .. ("x"):rep(200))
  wait("a command longer than the screen keeps the dot and the air", function()
    return screen(2):find("\u{25cf} x+    ") ~= nil
  end)
  input("<C-c>")
  gone("weld_noice")
end)

check("confirm(), input() and :s///c wait for an answer", function()
  input([[:let g:answer = confirm("Really?", "&Yes\n&No")<CR>]])
  wait("confirm", function()
    return floats("weld_noice"):find("Really?", 1, true) ~= nil
  end)
  input("n")
  gone("weld_noice")
  assert(lua("return vim.g.answer") == 2)

  input([[:let g:answer = input("Name: ")<CR>]])
  wait("input", function()
    return floats("weld_noice") ~= "" and mode() == "c"
  end)
  input("weld<CR>")
  gone("weld_noice")
  assert(lua("return vim.g.answer") == "weld")

  input(":%s/one/1/gc<CR>")
  wait("replace prompt", function()
    return floats("weld_noice"):find("replace with 1", 1, true) ~= nil
  end)
  input("ynq")
  wait("replaced", function()
    return mode() == "n"
  end)
  assert(line(1) == "1 two three four" and line(3) == "one (two) three", line(1) .. line(3))
end)

check("closing a changed file shows the question on the screen", function()
  input("x:q<CR>")
  wait("question", function()
    return lua([[
      return vim.iter(vim.fn.range(1, vim.o.lines)):any(function(row)
        return vim.iter(vim.fn.range(1, vim.o.columns)):map(function(col)
          return vim.fn.screenstring(row, col)
        end):join(""):find("Save changes to", 1, true) ~= nil
      end)
    ]])
  end)
  input("c")
  gone("weld_noice")
end)

check("input() in an <expr> mapping falls back to the native command line", function()
  lua([[vim.keymap.set("n", "gX", function() vim.g.answer = vim.fn.input("? ") return "x" end, { expr = true })]])
  input("gX")
  vim.wait(200)
  input("ok<CR>")
  wait("answered", function()
    return line(1) == "ne two three four"
  end)
  assert(lua("return vim.g.answer") == "ok")
  wait("popup again", function()
    return lua("return vim.o.cmdheight") == 0
  end)
end)

check("messages become notifications, long ones a split", function()
  input([[:echo "hello there"<CR>]])
  wait("notification", function()
    return floats("weld_notif"):find("hello there", 1, true) ~= nil
  end)
  input(":nosuchcommand<CR>")
  wait("error", function()
    return floats("weld_notif"):find("E492", 1, true) ~= nil
  end)
  input([[:echo join(range(30), "\n")<CR>]])
  wait("split", function()
    return splits() == 2
  end)
end)

check("the island keeps its place and says only what matters", function()
  local function island()
    return lua([[
      require("weld.ui").hide() -- a late notice of the checks before may stand on it
      local text = vim.api.nvim_eval_statusline(vim.o.tabline, { use_tabline = true }).str
      local from, to = text:find("\u{e0b6}.*\u{e0b4}")
      return { text = text:sub(from, to), at = vim.api.nvim_strwidth(text:sub(1, from - 1)), width = vim.api.nvim_strwidth(text:sub(from, to)) }
    ]])
  end
  local function shows(text)
    return function()
      return island().text:find(text, 1, true) ~= nil
    end
  end
  assert(lua("return vim.o.laststatus") == 0 and lua("return vim.o.showtabline") == 2)
  local before = island()
  assert(before.width == 40 and before.at == 30, vim.inspect(before))
  assert(before.text:find("● a.txt", 1, true) and before.text:find("1:1", 1, true), before.text)
  input("qz")
  wait("recording", shows("recording @z"))
  input("q")
  wait("stopped", function()
    return not shows("recording")()
  end)
  input("2d")
  wait("pending keys", shows("2d"))
  local pending = island()
  assert(pending.at == before.at and pending.width == before.width, vim.inspect(pending))
  input("<Esc>")
  wait("keys gone", function()
    return island().text == before.text
  end)

  lua([[vim.fn.mkdir("x/deep", "p") vim.fn.mkdir("y/deep", "p")
    vim.cmd.edit("x/deep/a.txt") vim.cmd.tabedit("y/deep/a.txt") vim.cmd.tabedit("100\\%.txt")]])
  assert(shows("● 100%.txt")(), island().text)
  local all = lua("return vim.api.nvim_eval_statusline(vim.o.tabline, { use_tabline = true }).str")
  assert(all:find("a.txt   a.txt   \u{e0b6}"), all)
  lua(
    [[vim.api.nvim_input_mouse("left", "press", "", 0, 0, (vim.api.nvim_eval_statusline(vim.o.tabline, { use_tabline = true }).str:find("a.txt")))]]
  )
  wait("a click on the first tab", function()
    return lua("return vim.fn.tabpagenr()") == 1
  end)
  lua("vim.cmd.tabnext(2)")
  assert(shows("● y/deep/a.txt")(), island().text)
  local group = lua([[return vim.api.nvim_eval_statusline(vim.o.tabline, { use_tabline = true, highlights = true }).highlights]])
  group = vim.tbl_map(function(part) return part.group end, group)
  local muted = vim.fn.index(group, "WeldIslandMuted")
  assert(muted >= 0 and group[muted + 3] == "WeldIslandName", "the path is muted, the name is not: " .. vim.inspect(group))
  -- a long way loses its middle, but not what tells it from the others with the same name
  lua([[vim.fn.mkdir("p/one/b/c", "p") vim.fn.mkdir("p/two/b/c", "p") vim.cmd.edit("p/one/b/c/d.txt")]])
  assert(shows("● p/…/c/d.txt")(), island().text)
  lua([[vim.cmd.edit("p/two/b/c/d.txt")]])
  assert(shows("● p/two/…/c/d.txt")(), island().text)
  lua([[vim.cmd.cd("p/two")]])
  wait("the path follows the working directory", shows("● b/c/d.txt"))
  lua([[vim.cmd.cd("-") vim.o.columns = 38]])
  wait("only what tells it apart where the path does not fit", shows("● two/…/d.txt"))
  lua([[vim.o.columns = 100]])
  lua([[vim.cmd("silent! %bwipeout! | tabonly") vim.cmd.edit(...)]], file)
  assert(shows("● a.txt")(), island().text)

  lua("vim.cmd.help()")
  assert(shows("● help help")(), island().text)
  lua("vim.cmd.helpclose() vim.cmd.copen()")
  assert(shows("● Quickfix")(), island().text)
  lua(
    "vim.cmd.cclose() _G.float = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, { relative = 'editor', row = 5, col = 5, width = 5, height = 5 })"
  )
  assert(shows("● a.txt")(), "a small float took the island: " .. island().text)
  lua("vim.api.nvim_win_close(_G.float, true)")

  lua([[vim.cmd("botright 40vnew") vim.bo.filetype = "weld_explorer"]])
  local beside = island()
  assert(beside.at + beside.width < 59, "the island touches the tree: " .. vim.inspect(beside))
  lua([[vim.cmd("bwipeout!")]])
  assert(island().at == 30, "the island stays off the centre without the tree")

  lua([[vim.o.columns = 40 vim.cmd.edit(("long"):rep(20) .. ".txt")]])
  local narrow = island()
  assert(narrow.width <= 40 and narrow.text:find("…", 1, true), vim.inspect(narrow))
  lua([[vim.cmd("bwipeout!") vim.o.columns = 100 vim.cmd.edit(...)]], file)
end)

check("LSP progress ends and disappears", function()
  lua([[
    vim.lsp.start({ name = "fake", cmd = function(dispatchers)
      _G.fake = dispatchers
      return {
        request = function(method, _, cb) cb(nil, method == "initialize" and { capabilities = {} } or nil) return true, 1 end,
        notify = function(method) if method == "exit" then dispatchers.on_exit(0, 0) end return true end,
        is_closing = function() return false end,
        terminate = function() end,
      }
    end })
    _G.progress = function(value) fake.notification("$/progress", { token = 1, value = value }) end
    progress({ kind = "begin", title = "Indexing", percentage = 50 })
  ]])
  wait("running", function()
    return floats("weld_noice"):find("Indexing 50% fake", 1, true) ~= nil
  end)
  lua([[progress({ kind = "end" })]])
  wait("done", function()
    return floats("weld_noice"):find("✓ Indexing", 1, true) ~= nil
  end)
  gone("weld_noice")
end)

check("mini notices stay right-aligned under a short tree and shift left when it grows", function()
  local function mini_box()
    return lua([[
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        local cfg = vim.api.nvim_win_get_config(win)
        if cfg.relative ~= "" and vim.bo[vim.api.nvim_win_get_buf(win)].filetype == "weld_noice" then
          return { row = cfg.row, col = cfg.col, width = cfg.width, right = cfg.col + cfg.width }
        end
      end
    ]])
  end
  lua([[
    vim.cmd("botright 40vnew")
    _G.tree_win = vim.api.nvim_get_current_win()
    _G.tree_buf = vim.api.nvim_get_current_buf()
    vim.bo[tree_buf].filetype = "weld_explorer"
    vim.wo[tree_win].winbar = "TOP"
    vim.api.nvim_buf_set_lines(tree_buf, 0, -1, false, { "root", "a.lua", "b.lua" })
    vim.cmd("wincmd h")
    progress({ kind = "begin", title = "Checking", percentage = 25 })
  ]])
  wait("aligned with the tree right edge", function()
    local box = mini_box()
    return type(box) == "table" and box.right == 99
  end)
  lua([[
    local lines = {}
    for i = 1, 40 do lines[i] = "file_" .. i .. ".lua" end
    vim.api.nvim_buf_set_lines(tree_buf, 0, -1, false, lines)
  ]])
  wait("shifted left of the tall tree", function()
    local box = mini_box()
    return type(box) == "table" and box.right == 59
  end)
  lua([[
    progress({ kind = "end" })
    vim.api.nvim_win_close(tree_win, true)
  ]])
  wait("back to the right edge when tree closes", function()
    local box = mini_box()
    return type(box) == "table" and box.right == 99
  end)
  gone("weld_noice")
end)

check("an internal error gives the native command line back", function()
  lua([[require("weld.noice")._guard(function() error("broken on purpose") end)()]])
  wait("reported", function()
    return floats("weld_notif"):find("broken on purpose", 1, true) ~= nil
  end)
  input(":let g:answer = 7<CR>")
  wait("native", function()
    return lua("return vim.g.answer") == 7
  end)
  assert(floats("weld_noice") == "" and lua("return vim.o.cmdheight") == 1)
  input(":Noice enable<CR>")
  wait("attached", function()
    return lua("return vim.o.cmdheight") == 0
  end)
end)

check("a short notice stands on the island, more of them are a panel in its place", function()
  local function rows()
    return lua([[
      local rows = {}
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        local buf = vim.api.nvim_win_get_buf(win)
        if vim.bo[buf].filetype == "weld_notif" then
          local text = vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1]
          rows[text] = vim.api.nvim_win_get_config(win).row
        end
      end
      return rows
    ]])
  end
  lua([[require("weld.ui").hide() vim.notify("saved", vim.log.levels.INFO, { title = "stylua" })]])
  wait("on the island", function()
    return rows().saved == 0
  end)
  lua([[vim.notify("first line\nsecond line", vim.log.levels.ERROR, { title = "Theme" })]])
  wait("newest first", function()
    local now = rows()
    return now["first line"] and now["first line"] > 0 and now.saved > now["first line"]
  end)
  lua([[require("weld.ui").hide()]])
  assert(lua("return vim.api.nvim_eval_statusline(vim.o.tabline, { use_tabline = true }).str"):find("a.txt", 1, true))
end)

-- notifications, input, select --------------------------------------------------------------------

check("notifications are replaced by id and dismissed", function()
  lua([[
    vim.notify("first", vim.log.levels.INFO, { id = "job" })
    vim.notify("careful", vim.log.levels.WARN)
    vim.uv.new_timer():start(0, 0, function() vim.notify("from a callback") end)
  ]])
  wait("shown", function()
    local text = floats("weld_notif")
    return text:find("first", 1, true) and text:find("careful", 1, true) and text:find("from a callback", 1, true)
  end)
  lua([[vim.notify("second", vim.log.levels.INFO, { id = "job" })]])
  wait("replaced", function()
    local text = floats("weld_notif")
    return text:find("second", 1, true) and not text:find("first", 1, true)
  end)
  input(" un")
  gone("weld_notif")
  assert(lua("return #require('weld.ui').get_history()") >= 3)
end)

check("vim.ui.input and vim.ui.select", function()
  lua([[vim.ui.input({ prompt = "Name", default = "we" }, function(value) vim.g.answer = value or "cancelled" end)]])
  wait("input", function()
    return floats("weld_input") == "we"
  end)
  lua("vim.v.errmsg = ''")
  input("ld")
  wait("typed", function()
    return floats("weld_input") == "weld"
  end)
  assert(lua("return vim.v.errmsg") == "", lua("return vim.v.errmsg"))
  input("<CR>")
  wait("answer", function()
    return lua("return vim.g.answer") == "weld" and mode() == "n"
  end)
  lua([[vim.ui.input({ prompt = "Name" }, function(value) vim.g.answer = value or "cancelled" end)]])
  wait("input", function()
    return mode() == "i"
  end)
  input("<Esc>")
  vim.wait(100)
  input("<Esc>")
  wait("cancelled", function()
    return lua("return vim.g.answer") == "cancelled"
  end)
  lua([[vim.ui.select({ "one", "two", "three" }, { prompt = "Pick" }, function(item) vim.g.answer = item end)]])
  wait("select", function()
    return mode() == "i"
  end)
  vim.wait(200)
  input("tw")
  vim.wait(300)
  input("<CR>")
  wait("picked", function()
    return lua("return vim.g.answer") == "two"
  end)
end)

-- icons and dashboard -----------------------------------------------------------------------------

check("icons", function()
  local function icon(...)
    return lua("return { require('weld.icons').file(...) }", ...)
  end
  assert(icon("init.lua")[1] ~= icon("x.unknownext")[1])
  assert(icon("x.unknownext")[3] == true and icon("init.lua")[3] == false)
  assert(icon("Dockerfile")[1] == icon("anything", "dockerfile")[1], "file name and filetype disagree")
end)

check("dashboard", function()
  lua("vim.cmd('WeldDashboard')")
  local first = line(lua("return vim.fn.line('.')"))
  assert(first:find("Find File", 1, true), first)
  input("j")
  vim.wait(100)
  assert(line(lua("return vim.fn.line('.')")):find("New File", 1, true), "j skips to the next item")
  input("n")
  wait("new file", function()
    return mode() == "i" and lua("return vim.bo.filetype") == ""
  end)
  assert(lua("return vim.wo.number"), "window options leak from the dashboard")
end)

-- Padding ------------------------------------------------------------------------------------------

-- A fresh Neovim: the checks above leave splits and tabs behind.
vim.fn.jobstop(job)
start("-c", clipboard, file)

check("a blank row under the island, only on the windows of text at the top", function()
  local function bars()
    return lua([[
      local ret = {}
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.api.nvim_win_get_config(win).relative == "" then
          ret[#ret + 1] = vim.wo[win].winbar == require("weld.statusline").AIR_BAR
        end
      end
      return ret]])
  end
  local function expect(what, want)
    wait(what, function()
      return vim.deep_equal(bars(), want)
    end)
  end
  wait("statusline", function()
    return lua("return package.loaded['weld.statusline'] ~= nil")
  end)
  expect("one file", { true })
  input(":vsplit<CR>")
  expect("side by side", { true, true })
  input(":only<CR>:belowright split<CR>")
  expect("a split below has none", { true, false })
  input(":only<CR>:set showtabline=0<CR>")
  expect("no island", { false })
  input(":set showtabline=2<CR>")
  expect("the island is back", { true })
end)

check("with images the island is a bubble: the rest of it under the tabline, and air above the first line", function()
  lua([[
    local R = require("weld.round")
    local filled, tall = R.filled, R.tall
    _G.unstub = function() R.filled, R.tall = filled, tall end
    R.filled = function() return true end
    R.tall = function()
      return { top = { { "T", "Normal" } }, bottom = { { "B", "Normal" } }, left = { "L", "Normal" }, right = { "R", "Normal" } }
    end
    require("weld.statusline").air()
    vim.cmd.redrawtabline()]])
  local function seen()
    return lua([[
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.w[win].weld_island then
          return { vim.wo[win].winbar:find("a.txt", 1, true) ~= nil, vim.fn.winsaveview().topfill }
        end
      end
      return {}]])
  end
  wait("the bubble", function()
    return vim.deep_equal(seen(), { true, 1 })
  end)
  input(":set showtabline=0<CR>")
  wait("gone with the island", function()
    return vim.deep_equal(seen(), {})
  end)
  input(":set showtabline=2<CR>")
  lua("unstub() vim.cmd.redrawtabline()")
end)

check("half of the blank rows around the chosen item goes to its pill", function()
  lua([[
    require("weld.round").tall = function(width)
      return { top = { { "T", "Normal" } }, bottom = { { "B", "Normal" } }, left = { "L", "Normal" }, right = { "R", "Normal" } }
    end
    vim.fn.mkdir("three", "p")
    for _, name in ipairs({ "a", "b", "c" }) do vim.fn.writefile({}, "three/" .. name) end
    require("weld.picker").files({ cwd = "three", layout = { hidden = { "preview" } } })]])
  local function halves()
    return lua([[
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        local buf = vim.api.nvim_win_get_buf(win)
        if vim.bo[buf].filetype == "weld_picker_results" then
          local ns = vim.api.nvim_get_namespaces()["weld.picker.list.pill"]
          local ret = { vim.wo[win].winbar:find("T", 1, true) and "T" or "-" }
          for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })) do
            local below = mark[4].virt_lines
            if below then
              ret[#ret + 1] = below[1][1][1] == "" and "-" or below[1][1][1]
            end
          end
          return table.concat(ret)
        end
      end]])
  end
  local function expect(want)
    wait(want, function()
      return halves() == want
    end)
  end
  expect("TB--") -- the first item: the window bar and the row below it
  input("<C-n>")
  expect("-TB-")
  input("<C-n>")
  expect("--TB")
  input("<C-p>")
  expect("-TB-")
  input("<Esc><Esc>")
end)

-- Everything else loads after the start screen, or before a file that opens first.
vim.fn.jobstop(job)
start()
check("start without a file", function()
  wait("editing modules", function()
    return lua("return vim.fn.exists(':Neotree') == 2 and vim.fn.maparg(' gg', 'n') ~= ''")
  end)
  input(":edit b.lua<CR>ilocal a = 1<Esc>")
  wait("syntax colours", function()
    return lua("return vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()] ~= nil")
  end)
end)

vim.fn.jobstop(job)
vim.fn.delete(dir, "rf")
if failed > 0 then
  vim.cmd("cquit")
end
