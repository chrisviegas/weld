-- Terminals and lazygit. Derived from snacks.nvim terminal/lazygit (Apache-2.0, Folke Lemaitre).
local M = {}
local api = vim.api
local panel = require("weld.panel")

local terminals = {}

local function win_of(term)
  if term.win and api.nvim_win_is_valid(term.win) and api.nvim_win_get_buf(term.win) == term.buf then
    return term.win
  end
end

local function hide(term)
  local win = win_of(term)
  if win and not pcall(api.nvim_win_close, win, true) then
    -- Last window of the last tab: keep it, showing something else.
    api.nvim_win_set_buf(win, api.nvim_create_buf(true, false))
  end
  term.win = nil
end

local function close(term)
  terminals[term.id] = nil
  hide(term)
  if api.nvim_buf_is_valid(term.buf) then
    api.nvim_buf_delete(term.buf, { force = true })
  end
end

local function splits()
  return vim.tbl_filter(function(win)
    return vim.w[win].weld_terminal
  end, api.nvim_tabpage_list_wins(0))
end

local function open_win(term)
  if term.float then
    term.win = panel.float(term.buf, {
      minimal = true,
      air = 0,
      size = function(columns, lines)
        return math.floor(columns * 0.95), lines
      end,
    })
  else
    local parent = splits()[1]
    if parent then
      -- Terminals share the bottom row instead of piling up.
      api.nvim_win_call(parent, function()
        vim.cmd("silent noswapfile vertical rightbelow sbuffer " .. term.buf)
        term.win = api.nvim_get_current_win()
      end)
      api.nvim_set_current_win(term.win)
    else
      vim.cmd("silent noswapfile botright sbuffer " .. term.buf)
      term.win = api.nvim_get_current_win()
      api.nvim_win_set_height(term.win, math.floor(vim.o.lines * 0.4))
      panel.arrange(term.win, "bottom")
    end
    vim.w[term.win].weld_terminal = true
    local all, columns = splits(), 0
    for _, win in ipairs(all) do
      columns = columns + api.nvim_win_get_width(win)
    end
    for _, win in ipairs(all) do
      api.nvim_win_set_width(win, math.floor(columns / #all))
    end
  end
  local wo = vim.wo[term.win][0]
  if not term.float then
    wo.winhighlight = "WinBar:Normal,WinBarNC:Normal"
    wo.winbar = "  %#WeldAccent#\u{25cf}%* %#WeldPanelName#" .. "%{v:lua.require'weld.terminal'.title()}%*%=%#WeldMuted#" .. term.count .. "  "
  end
  wo.number, wo.relativenumber, wo.cursorline, wo.list, wo.spell, wo.wrap = false, false, false, false, false, false
  wo.signcolumn, wo.statuscolumn, wo.colorcolumn = "no", term.float and "" or "  ", ""
  wo.sidescrolloff = 0
end

--- What runs in the terminal being drawn: the title it gave itself, or the program.
function M.title()
  local name = vim.b.term_title or ""
  return name:match("^term://.*:(.*)$") and vim.fs.basename(name) or name
end

local function set_keys(term)
  local function map(mode, lhs, rhs, opts)
    vim.keymap.set(mode, lhs, rhs, vim.tbl_extend("force", { buffer = term.buf, silent = true }, opts or {}))
  end
  local function do_hide()
    hide(term)
  end
  map("n", "q", do_hide, { desc = "Hide Terminal" })
  map("n", "gf", function()
    local file = vim.fn.findfile(vim.fn.expand("<cfile>"), "**")
    if file == "" then
      return vim.notify("No file under cursor", vim.log.levels.WARN)
    end
    hide(term)
    vim.schedule(function()
      vim.cmd.edit(vim.fn.fnameescape(file))
    end)
  end, { desc = "Go to File" })
  local esc = assert(vim.uv.new_timer())
  map("t", "<esc>", function()
    if esc:is_active() then
      esc:stop()
      return "<C-\\><C-n>"
    end
    esc:start(200, 0, function() end)
    return "<esc>"
  end, { expr = true, desc = "Double escape to normal mode" })
  for key, name in pairs({ h = "Left", j = "Lower", k = "Upper", l = "Right" }) do
    map("t", "<C-" .. key .. ">", function()
      if term.float then
        return "<c-" .. key .. ">"
      end
      vim.schedule(function()
        vim.cmd.wincmd(key)
      end)
      return ""
    end, { expr = true, desc = "Go to " .. name .. " Window" })
  end
  map("t", "<C-/>", do_hide, { desc = "Hide Terminal" })
  map("t", "<C-_>", do_hide, { desc = "which_key_ignore" })
end

local function create(id, cmd, opts)
  local term = {
    id = id,
    float = cmd ~= nil,
    count = opts.count,
    buf = api.nvim_create_buf(false, true),
  }
  terminals[id] = term
  vim.bo[term.buf].filetype = "weld_terminal"
  set_keys(term)

  local function on(events, fn)
    api.nvim_create_autocmd(events, { buffer = term.buf, callback = fn })
  end
  on("BufEnter", function()
    vim.cmd.startinsert()
  end)
  on("BufWipeout", function()
    if terminals[id] == term then
      terminals[id] = nil
    end
  end)
  on("TermClose", function()
    local status = vim.v.event.status
    if terminals[id] ~= term then
      return -- closed by us
    end
    if status ~= 0 then
      vim.notify(("Terminal exited with code %d.\nCheck for any errors."):format(status), vim.log.levels.ERROR)
      return
    end
    vim.schedule(function()
      close(term)
      vim.cmd.checktime()
    end)
  end)
  -- Another buffer opened in the terminal window belongs in a normal window.
  api.nvim_create_autocmd("BufWinEnter", {
    callback = function(ev)
      if terminals[id] ~= term then
        return true
      end
      local win = term.win
      if not win or not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= ev.buf or ev.buf == term.buf then
        return
      end
      vim.schedule(function()
        local target = vim.iter(api.nvim_tabpage_list_wins(0)):find(function(w)
          return w ~= win and api.nvim_win_get_config(w).relative == "" and not vim.w[w].weld_terminal
        end)
        if target and api.nvim_win_is_valid(win) and api.nvim_buf_is_valid(term.buf) then
          api.nvim_win_set_buf(win, term.buf)
          api.nvim_set_current_win(target)
          api.nvim_win_set_buf(target, ev.buf)
        end
      end)
    end,
  })

  open_win(term)
  local ok, job = pcall(vim.fn.jobstart, cmd or vim.o.shell, { term = true, cwd = opts.cwd })
  if not ok or job <= 0 then
    close(term)
    return vim.notify("Cannot start terminal: " .. tostring(job), vim.log.levels.ERROR)
  end
  if not term.float then -- the defaults for terminals took it away
    vim.wo[term.win][0].statuscolumn = "  "
  end
  vim.cmd("noh")
  vim.cmd.startinsert()
  return term.buf
end

-- mode "toggle": show/hide. mode "focus": hide only when already inside it.
local function run(mode, cmd, opts)
  opts = opts or {}
  opts.count = opts.count or vim.v.count1
  local id = vim.inspect({ cmd or false, opts.cwd or vim.fn.getcwd(0), opts.count })
  local term = terminals[id]
  if not term then
    return create(id, cmd, opts)
  end
  local win = win_of(term)
  if win and (mode == "toggle" or api.nvim_get_current_buf() == term.buf) then
    hide(term)
  elseif win then
    api.nvim_set_current_win(win)
  else
    open_win(term)
    vim.cmd.startinsert()
  end
  return term.buf
end

function M.toggle(opts)
  return run("toggle", nil, opts)
end

function M.focus(opts)
  return run("focus", nil, opts)
end

-- lazygit follows the colorscheme and opens files in this Neovim.
local theme_dirty = true
local function write_lazygit_theme()
  local function color(group, attr)
    local value = api.nvim_get_hl(0, { name = group, link = false })[attr or "fg"]
    return value and ('"#%06x"'):format(value) or '"default"'
  end
  local lines = { "os:", '  editPreset: "nvim-remote"', "gui:", '  nerdFontsVersion: "3"', "  theme:" }
  for key, value in vim.spairs({
    activeBorderColor = { color("MatchParen"), "bold" },
    cherryPickedCommitBgColor = { color("Identifier") },
    cherryPickedCommitFgColor = { color("Function") },
    defaultFgColor = { color("Normal") },
    inactiveBorderColor = { color("FloatBorder") },
    optionsTextColor = { color("Function") },
    searchingActiveBorderColor = { color("MatchParen"), "bold" },
    selectedLineBgColor = { color("Visual", "bg") },
    unstagedChangesColor = { color("DiagnosticError") },
  }) do
    lines[#lines + 1] = ("    %s: [%s]"):format(key, table.concat(value, ", "))
  end
  local path = vim.fn.stdpath("cache") .. "/weld-lazygit-theme.yml"
  vim.fn.writefile(lines, path)
  theme_dirty = false
  local special = api.nvim_get_hl(0, { name = "Special", link = false }).fg
  if special then -- lazygit draws a lot with this palette entry
    api.nvim_ui_send(("\27]4;241;#%06x\7"):format(special))
  end

  local files = vim.split(vim.env.LG_CONFIG_FILE or "", ",", { trimempty = true })
  if #files == 0 then
    local dir = vim.trim(vim.fn.system({ "lazygit", "-cd" }))
    if vim.v.shell_error == 0 and vim.uv.fs_stat(dir .. "/config.yml") then
      files[1] = dir .. "/config.yml"
    end
  end
  if not vim.list_contains(files, path) then
    files[#files + 1] = path
  end
  vim.env.LG_CONFIG_FILE = table.concat(files, ",")
end

function M.lazygit(opts)
  if theme_dirty then
    write_lazygit_theme()
  end
  return run("toggle", { "lazygit" }, opts)
end

function M.close_all()
  for _, term in pairs(terminals) do
    close(term)
  end
end

function M.setup()
  local map = vim.keymap.set
  local function root()
    return { cwd = require("weld.root").get() }
  end
  map("n", "<leader>fT", function() M.toggle() end, { desc = "Terminal (cwd)" })
  map("n", "<leader>ft", function() M.toggle(root()) end, { desc = "Terminal (Root Dir)" })
  map({ "n", "t" }, "<c-/>", function() M.focus(root()) end, { desc = "Terminal (Root Dir)" })
  map({ "n", "t" }, "<c-_>", function() M.focus(root()) end, { desc = "which_key_ignore" })
  if vim.fn.executable("lazygit") == 1 then
    map("n", "<leader>gg", function() M.lazygit({ cwd = require("weld.root").git() }) end, { desc = "Lazygit (Root Dir)" })
    map("n", "<leader>gG", function() M.lazygit() end, { desc = "Lazygit (cwd)" })
  end

  local group = api.nvim_create_augroup("WeldTerminal", { clear = true })
  api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = function()
      theme_dirty = true
    end,
  })
  -- Before the "job still running" check, so :qa is never blocked by a shell.
  api.nvim_create_autocmd("ExitPre", { group = group, callback = M.close_all })
end

return M
