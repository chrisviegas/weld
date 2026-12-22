-- End-to-end headless verification suite for `weld`.
-- Run with:
--   nvim --headless -u /home/viegas/Work/weld/nvim-config/init.lua \
--     --cmd 'set columns=120 lines=40' "+luafile /home/viegas/Work/weld/tests/smoke.lua" +qa

local api = vim.api
local passed = 0

local function check(name, fn)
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

-- 1. Rust bridge
check("rust_bridge", function()
  local bridge = require("weld.bridge")
  local mod = require("weld.native").load()
  assert(mod.ping() == "pong", "ping failed")
  assert(type(mod.event_fd()) == "number" and mod.event_fd() >= 0, "invalid event_fd")

  local ranked = bridge.fuzzy_rank("brdg", { "lua/weld/bridge.lua", "README.md" }, 5)
  assert(#ranked == 1 and ranked[1].text == "lua/weld/bridge.lua", "fuzzy_rank mismatch")
  assert(type(ranked[1].positions) == "table" and ranked[1].positions[1] == 9, "fuzzy positions missing")

  local done, res
  bridge.submit_grep("/home/viegas/Work/weld", "luaopen_weld_[a-z]+", 20, function(ev)
    done, res = true, ev
  end)
  assert(vim.wait(3000, function() return done end), "grep job timed out")
  assert(res.ok and #res.matches > 0, "grep returned no matches")
  assert(res.matches[1].end_column > res.matches[1].column, "grep end_column invalid")
end)

-- 2. Visual options & Omarchy theme
check("theme_and_visuals", function()
  assert(vim.o.winborder == "rounded", "winborder should be rounded")
  assert(vim.g.colors_name == "weld-omarchy", "expected weld-omarchy colorscheme")
  local normal = api.nvim_get_hl(0, { name = "Normal", link = false })
  assert(normal.bg == nil, "Normal should stay transparent")
  local cc = api.nvim_get_hl(0, { name = "ColorColumn", link = false })
  assert(cc.bg ~= nil, "ColorColumn bg should be set")
  local mode_hl = api.nvim_get_hl(0, { name = "WeldStatusModeNormal", link = false })
  assert(mode_hl.bg ~= nil and mode_hl.fg ~= nil, "statusline mode pill highlight missing")
end)

-- 3. Root detection & LSP configs
check("root_and_lsp", function()
  vim.cmd("edit /home/viegas/Work/weld/lua/weld/init.lua")
  local root = require("weld.root").get()
  assert(root == "/home/viegas/Work/weld", "unexpected root: " .. tostring(root))
  local lsp_mod = require("weld.lsp")
  assert(#lsp_mod.SERVERS == 18, "expected 18 configured LSP servers")
  for _, name in ipairs(lsp_mod.SERVERS) do
    local cfg = vim.lsp.config[name]
    assert(cfg and type(cfg.cmd) == "table", "missing vim.lsp.config for " .. name)
  end
  assert(vim.fn.executable("lua-language-server") == 1, "Mason PATH should expose lua-language-server")
end)

-- 4. Tree-sitter + bundled queries + textobjects
check("treesitter", function()
  vim.cmd("edit /home/viegas/Work/weld/lua/weld/bridge.lua")
  local buf = api.nvim_get_current_buf()
  assert(vim.treesitter.highlighter.active[buf] ~= nil, "TS highlighter not active on lua file")
  assert(vim.wo.foldmethod == "expr", "TS foldmethod not set")
  assert(vim.wo.foldexpr == "v:lua.vim.treesitter.foldexpr()", "TS foldexpr not set")

  local langs = {
    "lua", "go", "python", "javascript", "typescript", "tsx",
    "bash", "c", "json", "yaml", "toml", "html", "sql", "dockerfile",
  }
  for _, lang in ipairs(langs) do
    local q = vim.treesitter.query.get(lang, "textobjects")
    assert(q ~= nil, "failed to load textobjects query for " .. lang)
  end
end)

-- 5. Native Copilot (OFF by default)
check("copilot", function()
  local copilot = require("weld.copilot")
  assert(not copilot.is_enabled(), "Copilot must start OFF")
  assert(#vim.lsp.get_clients({ name = "copilot" }) == 0, "no copilot client should run on boot")
  assert(vim.fn.executable(copilot.binary()) == 1, "copilot binary not found: " .. tostring(copilot.binary()))
  local maps_i = api.nvim_get_keymap("i")
  local has_tab = false
  for _, m in ipairs(maps_i) do
    if m.lhs == "<Tab>" then has_tab = true end
  end
  assert(has_tab, "Copilot <Tab> insert mapping missing")
end)

-- 6. Picker & Live Grep UI
check("picker_files_and_grep", function()
  local picker = require("weld.picker")
  local ui = require("weld.picker.ui")

  local session = picker.files()
  assert(session ~= nil, "files picker did not open")
  assert(vim.wait(3000, function() return #session.items > 0 end), "files picker did not populate")
  session:set_query("bridge")
  assert(#session.filtered >= 1 and session.filtered[1].text:find("bridge", 1, true), "fuzzy filter failed")
  session:render_preview_now()
  session:close()
  assert(#floating_wins() == 0, "leaked floats after files picker close")

  local gsession = picker.grep({ search = "WeldHealth" })
  assert(gsession ~= nil, "grep picker did not open")
  assert(vim.wait(3000, function() return #gsession.filtered > 0 end), "grep picker did not populate")
  gsession:send_to_quickfix()
  assert(#vim.fn.getqflist() > 0, "quickfix export empty")
  pcall(vim.cmd, "cclose")
  assert(#floating_wins() == 0, "leaked floats after grep picker close")

  local rsession = picker.resume()
  assert(rsession ~= nil and rsession.source_name == "grep", "resume failed")
  rsession:close()
  assert(#floating_wins() == 0, "leaked floats after resume close")
end)

-- 7. Statusline
check("statusline", function()
  vim.cmd("edit /home/viegas/Work/weld/lua/weld/init.lua")
  local rendered = require("weld.statusline").render()
  assert(rendered:find("NORMAL", 1, true), "statusline missing NORMAL badge")
  assert(rendered:find("lua/weld/init.lua", 1, true), "statusline missing relative path: " .. rendered)
  assert(rendered:find("main", 1, true), "statusline missing git branch: " .. rendered)
end)

-- 8. Floating UI (input, select, notify history)
check("floating_ui", function()
  local got_input
  vim.ui.input({ prompt = "Test", default = "hello" }, function(val)
    got_input = val
  end)
  api.nvim_feedkeys(api.nvim_replace_termcodes("<CR>", true, false, true), "x", false)
  assert(got_input == "hello", "vim.ui.input confirm failed: " .. tostring(got_input))

  local got_sel
  vim.ui.select({ "alpha", "beta", "gamma" }, { prompt = "Pick" }, function(item)
    got_sel = item
  end)
  api.nvim_feedkeys(api.nvim_replace_termcodes("j<CR>", true, false, true), "x", false)
  assert(got_sel == "beta", "vim.ui.select confirm failed: " .. tostring(got_sel))

  vim.notify("smoke test notification", vim.log.levels.INFO, { title = "weld" })
  require("weld.ui").history()
  assert(#floating_wins() == 1, "history float did not open")
  api.nvim_feedkeys("q", "x", false)
  assert(#floating_wins() == 0, "leaked float after history close")
end)

-- 9. Smart buffer deletion preserves split layout
check("smart_buf_delete", function()
  vim.cmd("enew | vsplit | enew")
  local wins_before = #api.nvim_list_wins()
  assert(wins_before >= 2, "expected split")
  require("weld.bufs").delete({ force = true })
  assert(#api.nvim_list_wins() == wins_before, "buffer delete collapsed split layout")
  vim.cmd("only")
end)

-- 10. Health command
check("weld_health", function()
  vim.cmd("WeldHealth")
end)

print(string.format("WELD_SMOKE_ALL_PASSED (%d/10 checks)", passed))
