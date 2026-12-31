-- Terminals. Derived from snacks.nvim terminal (Apache-2.0, Folke Lemaitre).
local M = {}
local api = vim.api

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
  end
  vim.w[term.win].weld_terminal = true
  local all = splits()
  for _, win in ipairs(all) do
    api.nvim_win_set_width(win, math.floor(vim.o.columns / #all))
  end
  local wo = vim.wo[term.win][0]
  require("weld.hl").set("Snacks", {
    Normal = "NormalFloat",
    NormalNC = "NormalFloat",
    WinBar = "Title",
    WinBarNC = "SnacksWinBar",
    WinSeparator = "WinSeparator",
  })
  wo.winhighlight = "Normal:SnacksNormal,NormalNC:SnacksNormalNC,WinBar:SnacksWinBar,WinBarNC:SnacksWinBarNC,WinSeparator:SnacksWinSeparator"
  wo.number, wo.relativenumber, wo.cursorline, wo.list, wo.spell, wo.wrap = false, false, false, false, false, false
  wo.signcolumn, wo.foldcolumn, wo.statuscolumn, wo.colorcolumn = "no", "0", "", ""
  wo.sidescrolloff = 0
  wo.winbar = term.count .. ": %{get(b:, 'term_title', '')}"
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
      vim.schedule(function()
        vim.cmd.wincmd(key)
      end)
      return ""
    end, { expr = true, desc = "Go to " .. name .. " Window" })
  end
  map("t", "<C-/>", do_hide, { desc = "Hide Terminal" })
  map("t", "<C-_>", do_hide, { desc = "which_key_ignore" })
end

local function create(id, opts)
  local term = {
    id = id,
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
  local ok, job = pcall(vim.fn.jobstart, vim.o.shell, { term = true, cwd = opts.cwd })
  if not ok or job <= 0 then
    close(term)
    return vim.notify("Cannot start terminal: " .. tostring(job), vim.log.levels.ERROR)
  end
  vim.cmd("noh")
  vim.cmd.startinsert()
  return term.buf
end

-- mode "toggle": show/hide. mode "focus": hide only when already inside it.
local function run(mode, opts)
  opts = opts or {}
  opts.count = opts.count or vim.v.count1
  local id = vim.inspect({ opts.cwd or vim.fn.getcwd(0), opts.count })
  local term = terminals[id]
  if not term then
    return create(id, opts)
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
  return run("toggle", opts)
end

function M.focus(opts)
  return run("focus", opts)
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

  local group = api.nvim_create_augroup("WeldTerminal", { clear = true })
  -- Before the "job still running" check, so :qa is never blocked by a shell.
  api.nvim_create_autocmd("ExitPre", { group = group, callback = M.close_all })
end

return M
