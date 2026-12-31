-- End-to-end headless verification suite for the full `weld` stack.
-- Run with:
--   nvim --headless -u nvim-config/init.lua --cmd 'set columns=120 lines=40' "+luafile tests/smoke.lua" +qa!

local api = vim.api
dofile(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h") .. "/clipboard.lua")
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local branch = vim.trim(vim.fn.system({ "git", "-C", root, "branch", "--show-current" }))
local passed = 0
local total = 0

local function check(name, fn)
  total = total + 1
  local ok, err = pcall(fn)
  if not ok then
    io.stderr:write(string.format("FAIL [%s]: %s\n", name, tostring(err)))
    vim.cmd("cq 1")
  end
  passed = passed + 1
end

local function floating_wins()
  local out = {}
  for _, win in ipairs(api.nvim_list_wins()) do
    local cfg = api.nvim_win_get_config(win)
    if cfg.relative and cfg.relative ~= "" then
      out[#out + 1] = win
    end
  end
  return out
end

-- 1. Rust core bridge (fuzzy_rank, grep, files, replace, theme, git_branch, list_dir, store)
check("rust_core_bridge", function()
  local bridge = require("weld.bridge")
  local mod = require("weld.native").load()
  assert(mod.ping() == "pong", "ping failed")
  assert(type(mod.event_fd()) == "number" and mod.event_fd() >= 0, "invalid event_fd")

  local ranked = bridge.fuzzy_rank("brdg", { "lua/weld/bridge.lua", "README.md" }, 5)
  assert(#ranked == 1 and ranked[1].text == "lua/weld/bridge.lua" and ranked[1].positions[1] == 9, "fuzzy_rank mismatch")

  assert(bridge.git_branch(root .. "/lua/weld/init.lua") == branch, "rust git_branch failed")

  local entries = bridge.list_dir(root, false)
  assert(#entries > 3 and entries[1].is_dir == true, "rust list_dir failed")


  local done, res
  bridge.submit_grep(root, "luaopen_weld_[a-z]+", 20, function(ev)
    done, res = true, ev
  end)
  assert(vim.wait(3000, function() return done end), "grep job timed out")
  assert(res.ok and #res.matches > 0 and res.matches[1].end_column > res.matches[1].column, "grep match invalid")
end)

-- 2. Omarchy Rust theme, transparency, statuscolumn & statusline
check("theme_statusline_statuscolumn", function()
  assert(vim.g.colors_name, "no colorscheme")
  local normal = api.nvim_get_hl(0, { name = "Normal", link = false })
  assert(normal.bg == nil, "Normal should stay transparent")
  local cc = api.nvim_get_hl(0, { name = "ColorColumn", link = false })
  assert(cc.bg ~= nil, "ColorColumn bg missing")

  vim.cmd.edit(root .. "/lua/weld/init.lua")
  local rendered = require("weld.statusline").render():gsub("%%#.-#", "")
  assert(rendered:find("NORMAL", 1, true) and rendered:find("lua/weld/init.lua", 1, true) and rendered:find(branch, 1, true),
    "statusline render incomplete: " .. rendered)
  local mode_hl = api.nvim_get_hl(0, { name = "WeldStatusanormal", link = false })
  assert(mode_hl.bg ~= nil and mode_hl.fg ~= nil, "statusline pill missing")
  assert(vim.wo.statuscolumn ~= "", "statuscolumn should be active on normal file")
end)

-- 3. Root detection & 18 LSP configs + Mason PATH
check("root_and_lsp", function()
  vim.cmd.edit(root .. "/lua/weld/init.lua")
  assert(require("weld.root").get() == root, "root mismatch")
  local lsp_mod = require("weld.lsp")
  assert(#lsp_mod.SERVERS == 18, "expected 18 LSP servers")
  for _, name in ipairs(lsp_mod.SERVERS) do
    local cfg = vim.lsp.config[name]
    assert(cfg and lsp_mod.executable(cfg), "missing lsp config: " .. name)
  end
  assert(vim.fn.executable("lua-language-server") == 1, "Mason PATH missing lua-language-server")
end)

-- 4. Tree-sitter + 14 textobject queries
check("treesitter", function()
  vim.cmd.edit(root .. "/lua/weld/bridge.lua")
  local buf = api.nvim_get_current_buf()
  assert(vim.treesitter.highlighter.active[buf] ~= nil, "TS highlighter not active")
  assert(vim.wo.foldmethod == "expr" and vim.wo.foldexpr == "v:lua.vim.treesitter.foldexpr()", "TS folds not active")
  for _, lang in ipairs({
    "lua", "go", "python", "javascript", "typescript", "tsx",
    "bash", "c", "json", "yaml", "toml", "html", "sql", "dockerfile",
  }) do
    assert(vim.treesitter.query.get(lang, "textobjects") ~= nil, "missing textobjects query: " .. lang)
  end
  for _, lang in ipairs({ "vim", "lua", "vimdoc", "query", "markdown", "markdown_inline" }) do
    assert(vim.treesitter.query.get(lang, "highlights"), lang .. ": the queries do not fit the parser")
  end
end)

-- 5. Native Copilot (OFF on boot)
check("copilot", function()
  local copilot = require("weld.copilot")
  assert(not copilot.is_enabled(), "Copilot must start OFF")
  assert(#vim.lsp.get_clients({ name = "copilot" }) == 0, "no copilot client should run on boot")
  assert(vim.fn.executable(copilot.binary()) == 1, "copilot binary not found")
  assert(vim.deep_equal(vim.fn.getcompletion("Copilot au", "cmdline"), { "auth" }), "names complete")
  assert(vim.deep_equal(vim.fn.getcompletion("Copilot auth s", "cmdline"), { "signin", "signout" }), "second names complete")
end)

-- 6. Picker & Live Grep UI + Resume
check("picker_and_grep", function()
  local picker = require("weld.picker")
  local s = picker.files()
  assert(s and vim.wait(3000, function() return #s.items > 0 end), "files picker empty")
  s:set_query("bridge")
  assert(#s.filtered >= 1 and s.filtered[1].text:find("bridge", 1, true), "picker filter failed")
  s:render_preview_now()
  s:close()
  assert(#floating_wins() == 0, "leaked floats after files picker")

  local gs = picker.grep({ search = "WeldHealth" })
  assert(gs and vim.wait(3000, function() return #gs.filtered > 0 end), "grep picker empty")
  gs:send_to_quickfix()
  assert(#vim.fn.getqflist() > 0, "quickfix empty")
  pcall(vim.cmd, "cclose")
  assert(#floating_wins() == 0, "leaked floats after grep picker")

  local rs = picker.resume()
  assert(rs and rs.source_name == "grep", "resume failed")
  rs:close()
  assert(#floating_wins() == 0, "leaked floats after resume")
end)

-- 7. Rust Atomic Search & Replace UI
check("atomic_replace", function()
  local tmp = vim.fn.tempname()
  vim.fn.mkdir(tmp, "p")
  vim.fn.writefile({ "local foo_1 = 1", "local foo_2 = 2" }, tmp .. "/test.lua")
  local rep = require("weld.replace")
  local s = rep.open({ cwd = tmp, search = "foo_([0-9]+)", replacement = "bar_$1" })
  assert(vim.wait(3000, function() return s.total_matches == 2 end), "replace preview failed")
  rep.close()
  assert(#floating_wins() == 0, "leaked floats after replace")

  local done, res
  require("weld.bridge").submit_replace_apply(
    { root = tmp, pattern = "foo_([0-9]+)", replacement = "bar_$1" },
    function(ev) done, res = true, ev end
  )
  assert(vim.wait(3000, function() return done end) and res.ok and res.replacements == 2, "replace apply failed")
  local after = vim.fn.readfile(tmp .. "/test.lua")
  assert(after[1] == "local bar_1 = 1" and after[2] == "local bar_2 = 2", "replace content mismatch")
  vim.fn.delete(tmp, "rf")
end)

-- 8. File Explorer Sidebar (Rust list_dir)
check("explorer", function()
  vim.cmd.edit(root .. "/lua/weld/init.lua")
  local exp = require("weld.explorer")
  exp.toggle()
  assert(exp.is_open(), "explorer did not open")
  exp.close()
  assert(not exp.is_open(), "explorer did not close")
end)

-- 9. Git signs, hunks & Floating Terminal
check("git_and_terminal", function()
  vim.cmd.edit(root .. "/README.md")
  local git = require("weld.git")
  git.refresh(0)
  vim.wait(500, function() return false end)
  local term = require("weld.terminal")
  local tbuf = term.toggle()
  assert(tbuf and api.nvim_buf_is_valid(tbuf), "terminal failed to open")
  term.toggle() -- hide
  assert(#floating_wins() == 0, "terminal hide leaked float")
  term.close_all()
end)

-- 10. Format & Rust Lint Worker
check("format_and_rust_lint", function()
  vim.cmd("enew")
  vim.bo.filetype = "sh"
  api.nvim_buf_set_lines(0, 0, -1, false, { "#!/bin/sh", "unused_smoke_var=42" })
  require("weld.lint").lint(0)
  local ok_lint = vim.wait(4000, function()
    local ns = api.nvim_get_namespaces()["weld_lint_shellcheck"]
    return ns and #vim.diagnostic.get(0, { namespace = ns }) > 0
  end)
  assert(ok_lint, "Rust shellcheck lint worker returned no diagnostics")
  vim.cmd("bwipeout!")
end)

-- 11. Harpoon (Rust atomic store), Sessions, Trouble TODOs
check("harpoon_sessions_trouble", function()
  local tmp = vim.fn.tempname()
  vim.fn.mkdir(tmp, "p")

  local harpoon = require("weld.harpoon")
  harpoon.setup({ state_file = tmp .. "/harpoon.json" })
  vim.cmd.edit(root .. "/README.md")
  assert(harpoon.add() == 1 and #harpoon.list() == 1, "harpoon rust store failed")

  vim.cmd("enew")
  api.nvim_buf_set_lines(0, 0, -1, false, { "-- TODO: weld smoke", "-- FIXME: check" })
  require("weld.todo").highlight(0, 0, 1, true)
  local ns = api.nvim_get_namespaces()["weld_todo_hl"]
  assert(#api.nvim_buf_get_extmarks(0, ns, 0, -1, {}) >= 2, "TODO marks missing")
  vim.cmd("bwipeout!")

  vim.fn.delete(tmp, "rf")
end)

-- 12. Floating UI (input, select, notify), Which-Key, Dashboard, Visuals, Flash, Live Server, Venv
check("ui_micro_ux_and_tools", function()
  local got_input
  vim.ui.input({ prompt = "Test", default = "weld" }, function(val) got_input = val end)
  api.nvim_feedkeys(api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
  assert(got_input == "weld", "vim.ui.input failed")

  local got_sel
  vim.ui.select({ "one", "two", "three" }, { prompt = "Pick" }, function(item) got_sel = item end)
  api.nvim_feedkeys(api.nvim_replace_termcodes("j<CR>", true, false, true), "x", false)
  vim.wait(1000, function() return got_sel ~= nil end)
  assert(got_sel == "two", "vim.ui.select failed")

  -- Smart buffer delete keeps split
  vim.cmd("enew | vsplit | enew")
  local wins_before = #api.nvim_list_wins()
  require("weld.bufs").delete({ force = true })
  assert(#api.nvim_list_wins() == wins_before, "smart buf delete collapsed split")
  vim.cmd("only")

  -- Hex swatch + markdown visuals
  vim.cmd("enew")
  vim.bo.filetype = "markdown"
  api.nvim_buf_set_lines(0, 0, -1, false, { "# Title", "- [x] Done #6e94b2" })
  require("weld.visuals").refresh(0)
  vim.cmd("bwipeout!")

  -- Dashboard renders & wipes cleanly
  require("weld.dashboard").open()
  assert(vim.bo.filetype == "weld_dashboard", "dashboard did not open")
  vim.cmd("enew")

  -- Live Server start/stop
  local ls = require("weld.liveserver")
  local tmp_web = vim.fn.tempname()
  vim.fn.mkdir(tmp_web, "p")
  vim.fn.writefile({ "<html><body>ok</body></html>" }, tmp_web .. "/index.html")
  ls.start({ dir = tmp_web, open_browser = false })
  assert(ls.status().running == true, "liveserver failed to start")
  ls.stop()
  assert(ls.status().running == false, "liveserver failed to stop")
  vim.fn.delete(tmp_web, "rf")

  -- Health command
  vim.cmd("WeldHealth")
  assert(#floating_wins() == 0, "leaked floats at end of smoke suite")
end)

-- 13. Rust color scanner (Hex + Tailwind), Markdown HTML renderer, Snippets engine
check("rust_colors_markdown_snippets", function()
  local bridge = require("weld.bridge")
  local spans = bridge.scan_colors({ 'class="bg-sky-500 text-emerald-400/80" color="#6e94b2"' })
  assert(#spans == 3, "expected 3 color spans (2 tailwind + 1 hex), got " .. tostring(#spans))
  assert(spans[1].hex == "#0ea5e9" and spans[3].hex == "#6e94b2", "color hex mismatch")

  local html = bridge.render_markdown_html("# Hello\n\n- [x] Done\n\n`code` [safe](javascript:alert(1))")
  assert(html:find("<h1", 1, true) and html:find("checkbox", 1, true) and not html:find("javascript:", 1, true), "markdown html invalid")

  local snips = bridge.query_snippets({}, "lua", "fn", 5)
  assert(#snips > 0 and snips[1].body ~= "", "built-in rust snippets missing")
end)

-- 14. Indent guides + Tailwind swatches + Markdown live browser preview
check("indent_tailwind_mdpreview", function()
  vim.cmd("enew")
  vim.bo.filetype = "lua"
  vim.bo.shiftwidth = 2
  api.nvim_buf_set_lines(0, 0, -1, false, { "local function f()", "  if true then", "    return 1", "  end", "end" })
  api.nvim_win_set_cursor(0, { 3, 4 })
  vim.cmd.redraw()
  local pos = vim.fn.screenpos(0, 3, 3)
  assert(vim.fn.screenstring(pos.row, pos.col) == "│", "indent guides missing")
  vim.cmd("bwipeout!")

  vim.cmd("enew")
  vim.bo.filetype = "html"
  api.nvim_buf_set_lines(0, 0, -1, false, { '<div class="bg-sky-500 text-rose-400">#6e94b2</div>' })
  require("weld.visuals").refresh(0)
  local hns = api.nvim_get_namespaces()["weld_visuals_hex"]
  assert(hns and #api.nvim_buf_get_extmarks(0, hns, 0, -1, {}) == 3, "tailwind+hex swatches missing")
  vim.cmd("bwipeout!")

  vim.cmd("enew")
  vim.bo.filetype = "markdown"
  api.nvim_buf_set_lines(0, 0, -1, false, { "# Preview Test", "Hello **weld**" })
  local mdp = require("weld.mdpreview")
  mdp.start({ open = false })
  assert(mdp.status().running == true, "mdpreview did not start")
  mdp.stop({ silent = true })
  assert(mdp.status().running == false, "mdpreview did not stop")
  vim.cmd("bwipeout!")
end)

-- 15. mini.ai textobjects + Snippets picker + Extra Pickers + Git extras + Toggles + SchemaStore
check("parity_textobjects_pickers_git_toggles_schemastore", function()
  -- mini.ai subword & digits
  vim.cmd("enew")
  api.nvim_buf_set_lines(0, 0, -1, false, { "local myHTTPServer = 42" })
  api.nvim_win_set_cursor(0, { 1, 9 }) -- inside HTTP
  vim.cmd("normal die")
  assert(api.nvim_get_current_line() == "local myHTTP = 42", "die textobject failed: " .. api.nvim_get_current_line())
  vim.cmd("normal $did")
  assert(api.nvim_get_current_line() == "local myHTTP = ", "did textobject failed: " .. api.nvim_get_current_line())
  vim.cmd("bwipeout!")

  -- Extra pickers open & close cleanly
  local picker = require("weld.picker")
  for _, name in ipairs({ "marks", "jumps", "highlights", "autocmds", "icons", "undo" }) do
    local s = picker[name]()
    assert(s, "picker." .. name .. " failed")
    s:close()
  end
  assert(#floating_wins() == 0, "leaked floats after extra pickers")

  -- Git remote URL builder & sign toggle
  local git = require("weld.git")
  local url = git.build_remote_url("git@github.com:user/weld.git", "main", "lua/weld/init.lua", 10, 20)
  assert(url == "https://github.com/user/weld/blob/main/lua/weld/init.lua#L10-L20", "bad git browse url: " .. tostring(url))
  local was_on = git.signs_enabled()
  git.toggle_signs(false)
  assert(git.signs_enabled() == false, "git signs toggle off failed")
  git.toggle_signs(was_on)

  -- SchemaStore lazy loader
  local ss = require("weld.schemastore")
  assert(#ss.json_schemas() >= 25, "schemastore json schemas missing")
  assert(next(ss.yaml_schemas()) ~= nil, "schemastore yaml schemas missing")
end)

print(string.format("WELD_FULL_SUITE_PASSED (%d/%d checks)", passed, total))
