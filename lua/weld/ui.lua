-- Derived from snacks.nvim (Apache-2.0, folke): notifier (compact style), input and ui_select.
local M = {}

local api, levels = vim.api, vim.log.levels
local NS = api.nvim_create_namespace("weld_ui")
local leaving = false

local function headless()
  return #api.nvim_list_uis() == 0
end

-- Notifier ----------------------------------------------------------------------------------------

local TIMEOUT, REFRESH = 3000, 50
local WIDTH, HEIGHT = { 40, 0.4 }, { 1, 0.6 }

local LEVELS = {
  [levels.TRACE] = { name = "Trace", icon = "\u{eda6} " },
  [levels.DEBUG] = { name = "Debug", icon = "\u{f188} " },
  [levels.INFO] = { name = "Info", icon = "\u{f05a} " },
  [levels.WARN] = { name = "Warn", icon = "\u{f071} " },
  [levels.ERROR] = { name = "Error", icon = "\u{f057} " },
}

---@class weld.Notif
---@field id string|number
---@field msg string
---@field title string
---@field level integer
---@field icon string
---@field timeout number ms, 0 = until dismissed
---@field added number
---@field shown? number when it became visible (ms)
---@field win? integer
---@field buf? integer

local queue = {} ---@type table<string|number, weld.Notif>
local history = {} ---@type table<string|number, weld.Notif>
local next_id = 0
local refresh_timer = assert(vim.uv.new_timer())
local refreshing = false

local function now()
  return vim.uv.hrtime() / 1e6
end

local function level_number(level)
  if type(level) == "string" then
    level = levels[level:upper()]
  end
  return LEVELS[level] and level or levels.INFO
end

local function dim(value, range, parent)
  local min, max = range[1], range[2] < 1 and math.floor(parent * range[2]) or range[2]
  return math.min(max, math.max(min, value))
end

local function is_blocking()
  local mode = api.nvim_get_mode()
  if mode.blocking then
    return true
  end
  for _, pattern in ipairs({ "^ic", "^ix", "^c", "^no", "^r%?", "^rm" }) do
    if mode.mode:find(pattern) then
      return true
    end
  end
  return false
end

local function in_search()
  local kind = vim.fn.getcmdtype()
  return kind == "/" or kind == "?"
end

local function close_notif(notif)
  local win, buf = notif.win, notif.buf
  notif.win, notif.buf = nil, nil
  local function close()
    if win and api.nvim_win_is_valid(win) and not pcall(api.nvim_win_close, win, true) then
      return vim.schedule(close)
    end
    if buf and api.nvim_buf_is_valid(buf) and not pcall(api.nvim_buf_delete, buf, { force = true }) then
      vim.schedule(close)
    end
  end
  close()
end

--- Hide one notification, or all of them.
function M.hide(id)
  for key, notif in pairs(queue) do
    if id == nil or key == id then
      queue[key] = nil
      close_notif(notif)
    end
  end
end

local function render(notif)
  if type(notif.opts) == "function" then
    notif.opts(notif)
  end
  local level = LEVELS[notif.level].name
  if not (notif.buf and api.nvim_buf_is_valid(notif.buf)) then
    notif.buf = api.nvim_create_buf(false, true)
    vim.keymap.set("n", "q", function()
      M.hide(notif.id)
    end, { buffer = notif.buf, nowait = true, desc = "Close" })
    local eventignore = vim.go.eventignore
    vim.go.eventignore = "all"
    vim.bo[notif.buf].filetype = "weld_notif"
    vim.go.eventignore = eventignore
    pcall(vim.treesitter.start, notif.buf, "markdown")
  end
  local lines = vim.split(notif.msg, "\n", { plain = true })
  vim.bo[notif.buf].modifiable = true
  api.nvim_buf_clear_namespace(notif.buf, NS, 0, -1)
  api.nvim_buf_set_lines(notif.buf, 0, -1, false, lines)
  vim.bo[notif.buf].modifiable = false
  if notif.highlight then
    notif.highlight(notif.buf, NS)
  end

  local title = vim.trim(notif.icon .. " " .. notif.title)
  local width = title == "" and 0 or vim.fn.strdisplaywidth(title) + 2
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line) + 2)
  end
  width = dim(width, WIDTH, vim.o.columns)
  local height = dim(#lines, HEIGHT, vim.o.lines)
  notif.config = {
    relative = "editor",
    style = "minimal",
    border = "rounded",
    title = title ~= "" and { { " " .. title .. " ", "SnacksNotifierTitle" .. level } } or nil,
    title_pos = title ~= "" and "center" or nil,
    footer = #lines > height and { { (" \u{2193} %d lines "):format(#lines - height), "SnacksNotifierFooter" .. level } } or "",
    footer_pos = "right",
    zindex = 100,
    width = width,
    height = height,
    col = vim.o.columns - width - 3,
  }
  notif.dirty = false
end

local function show(notif, row)
  notif.config.row = row - 1
  if notif.win and api.nvim_win_is_valid(notif.win) then
    api.nvim_win_set_config(notif.win, notif.config)
  else
    local config = vim.tbl_extend("force", notif.config, { noautocmd = true })
    notif.win = api.nvim_open_win(notif.buf, false, config)
    local level = LEVELS[notif.level].name
    for name, value in pairs({
      winblend = api.nvim_get_hl(0, { name = "Normal", link = false }).bg and 5 or 0,
      wrap = false,
      conceallevel = 2,
      list = true,
      listchars = "extends:\u{2026},tab:  ",
      statuscolumn = " ",
      winhighlight = ("Normal:SnacksNotifier%s,NormalNC:SnacksNotifier%s,FloatBorder:SnacksNotifierBorder%s"
        .. ",FloatTitle:SnacksNotifierTitle%s,FloatFooter:SnacksNotifierFooter%s"):format(level, level, level, level, level),
    }) do
      api.nvim_set_option_value(name, value, { scope = "local", win = notif.win })
    end
  end
  notif.shown = notif.shown or now()
  api.nvim__redraw({ win = notif.win, valid = false, flush = true, cursor = false })
end

--- Expire old notifications and stack the others from the top, errors first.
local function process()
  local keep_all = vim.fn.getcmdpos() > 0
  local time, tab = now(), api.nvim_get_current_tabpage()
  local notifs = {}
  for id, notif in pairs(queue) do
    local current = notif.buf and api.nvim_get_current_buf() == notif.buf
    if
      notif.shown
      and notif.timeout ~= 0
      and not keep_all
      and not current
      and not (notif.keep and notif.keep())
      and notif.shown + notif.timeout <= time
    then
      M.hide(id)
    else
      notifs[#notifs + 1] = notif
      if notif.win and api.nvim_win_is_valid(notif.win) and api.nvim_win_get_tabpage(notif.win) ~= tab then
        close_notif(notif) -- it follows to the current tab
      end
    end
  end
  table.sort(notifs, function(a, b)
    if a.level ~= b.level then
      return a.level > b.level
    end
    return a.added < b.added
  end)

  local used = { [1] = vim.o.showtabline > 0 and vim.o.tabline ~= "" }
  local last = vim.o.lines - (vim.o.laststatus == 0 and 0 or 1) - vim.o.cmdheight
  local function fits(row, height)
    for r = row, row + height - 1 do
      if used[r] or r > last then
        return false
      end
    end
    return true
  end
  for _, notif in ipairs(notifs) do
    local old = notif.win and notif.config
    if not old or notif.dirty or type(notif.opts) == "function" then
      render(notif)
    end
    local height, row = notif.config.height + 2, notif.row or 1
    while row <= last and not fits(row, height) do
      row = row + 1
    end
    if row <= last then
      for r = row, row + height - 1 do
        used[r] = true
      end
      if notif.config ~= old or notif.row ~= row or not api.nvim_win_is_valid(notif.win) then
        notif.row = row
        show(notif, row)
      end
    elseif notif.win then -- no room: comes back when there is
      notif.shown = nil
      close_notif(notif)
    end
  end
end

local function start_refresh()
  if refreshing then
    return
  end
  refreshing = true
  local running = false
  refresh_timer:start(REFRESH, REFRESH, function()
    if running then
      return
    end
    running = true
    vim.schedule(function()
      running = false
      if not next(queue) then
        refreshing = false
        return refresh_timer:stop()
      end
      if in_search() or leaving then
        return
      end
      local ok, err = pcall(process)
      -- E565/E11: windows cannot change right now, the next tick retries
      if not ok and not err:find("E565") and not err:find("E11:") then
        M.hide()
        api.nvim_echo({ { "weld.ui: " .. err, "ErrorMsg" } }, true, {})
      end
    end)
  end)
end

---@param msg string
---@param level? integer|string
---@param opts? table title, id (or replace) to update a notification, icon, timeout (false = keep), keep, history
---@return string|number? id
function M.notify(msg, level, opts)
  if vim.in_fast_event() then
    return vim.schedule(function()
      M.notify(msg, level, opts)
    end)
  end
  if leaving then
    return
  end
  opts = opts or {}
  local id = opts.id or (type(opts.replace) == "table" and opts.replace.id or opts.replace)
  if not id then
    next_id = next_id + 1
    id = next_id
  end
  level = level_number(level)
  local timeout = opts.timeout
  local notif = vim.tbl_extend("force", opts, {
    id = id,
    msg = tostring(msg == nil and "" or msg):gsub("\r", ""),
    title = tostring(opts.title or ""):gsub("\n", " "),
    level = level,
    icon = opts.icon or LEVELS[level].icon,
    timeout = timeout == false and 0 or type(timeout) == "number" and timeout or TIMEOUT,
    added = vim.uv.hrtime(),
    time = os.time(),
  })
  notif.replace = nil
  if opts.history ~= false then
    history[id] = notif
  end
  if headless() then
    local prefix = notif.title ~= "" and notif.title .. ": " or ""
    api.nvim_echo({ { prefix .. notif.msg, "Diagnostic" .. LEVELS[level].name } }, true, {})
    return id
  end
  local old = queue[id]
  if old then
    notif.added, notif.win, notif.buf, notif.row = old.added, old.win, old.buf, old.row
    notif.shown = old.shown and now()
    notif.config, notif.dirty = old.config, true
    if old.level ~= level then
      close_notif(old)
      notif.win, notif.buf = nil, nil
    end
  end
  queue[id] = notif
  start_refresh()
  if is_blocking() and not in_search() then
    pcall(process)
  end
  return id
end

--- Newest first: {time, level, title, msg, icon}.
function M.get_history()
  local items = vim.tbl_values(history)
  table.sort(items, function(a, b)
    return a.added > b.added
  end)
  return items
end

local function set_highlights()
  local groups = { History = "Normal", HistoryTitle = "Title", HistoryDateTime = "Special" }
  for _, level in pairs(LEVELS) do
    local name = level.name
    local quiet = (name == "Trace" or name == "Debug") and "NonText"
    groups[name] = "Normal"
    groups["Icon" .. name] = quiet or "DiagnosticSign" .. name
    for _, part in ipairs({ "Border", "Title", "Footer" }) do
      groups[part .. name] = quiet or "Diagnostic" .. name
    end
  end
  require("weld.hl").set("SnacksNotifier", groups)
  require("weld.hl").set("SnacksInput", {
    Icon = "DiagnosticHint",
    Normal = "Normal",
    Border = "DiagnosticInfo",
    Title = "DiagnosticInfo",
    Prompt = "SnacksInputTitle",
  })
end

-- Input -------------------------------------------------------------------------------------------

local input_state ---@type {buf: integer, completion?: string}?

--- Run `fn` once the prompt's Insert mode is over; headless scripts expect their answer right away.
local function after_insert(fn)
  if headless() then
    fn()
  else
    vim.schedule(fn)
  end
end

---@param opts? {prompt?: string, default?: string, completion?: string, highlight?: fun(text: string): table[]}
---@param on_confirm fun(value?: string)
function M.input(opts, on_confirm)
  opts = opts or {}
  local parent, mode = api.nvim_get_current_win(), api.nvim_get_mode().mode
  local prompt = vim.trim(opts.prompt or "Input"):gsub(":$", ""):gsub("%s+", " ")

  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "prompt"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "weld_input"
  vim.bo[buf].completefunc = "v:lua.require'weld.ui'.complete"
  vim.bo[buf].omnifunc = vim.bo[buf].completefunc
  vim.fn.prompt_setprompt(buf, "")
  input_state = { buf = buf, completion = opts.completion }

  local function text()
    return api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
  end
  local function config()
    local width = math.min(math.max(60, vim.fn.strdisplaywidth(text()) + 5), vim.o.columns - 2)
    return {
      relative = "editor",
      style = "minimal",
      border = "rounded",
      title = " " .. prompt .. " ",
      title_pos = "center",
      height = 1,
      width = width,
      row = 2,
      col = math.floor((vim.o.columns - width - 2) / 2),
      zindex = math.max((api.nvim_win_get_config(parent).zindex or 50) + 1, 50),
    }
  end

  api.nvim_buf_set_lines(buf, 0, -1, false, { ((opts.default or ""):gsub("\n", " ")) })
  local win = api.nvim_open_win(buf, true, config())
  for name, value in pairs({
    statuscolumn = " %#SnacksInputIcon#\u{f044} %* ",
    winhighlight = "Normal:SnacksInputNormal,FloatBorder:SnacksInputBorder,FloatTitle:SnacksInputTitle",
    cursorline = false,
    sidescrolloff = 0,
    wrap = false,
  }) do
    api.nvim_set_option_value(name, value, { scope = "local", win = win })
  end

  local done = false
  local function finish(value)
    if done then
      return
    end
    done = true
    if value and vim.trim(value) ~= "" then
      vim.fn.histadd("@", value)
    end
    input_state = nil
    vim.cmd.stopinsert()
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
    if leaving then
      return
    end
    after_insert(function()
      if api.nvim_win_is_valid(parent) then
        api.nvim_set_current_win(parent)
        if mode:sub(1, 1) == "i" then
          vim.cmd.startinsert()
        end
      end
      on_confirm(value)
    end)
  end

  local entry, draft = vim.fn.histnr("@") + 1, nil
  local function browse(step)
    return function()
      local last = vim.fn.histnr("@")
      local index = entry
      repeat
        index = index + step
      until index < 1 or index > last or vim.fn.histget("@", index) ~= ""
      if index < 1 or index > last + 1 then
        return
      end
      if entry > last then
        draft = text()
      end
      entry = index
      local value = entry > last and draft or vim.fn.histget("@", entry)
      api.nvim_buf_set_lines(buf, 0, -1, false, { value })
      api.nvim_win_set_cursor(win, { 1, #value })
    end
  end
  local function map(modes, lhs, rhs, expr)
    vim.keymap.set(modes, lhs, rhs, { buffer = buf, nowait = true, silent = true, expr = expr })
  end
  local function popup_or(key, fallback)
    return function()
      if vim.fn.pumvisible() == 1 then
        return key
      end
      return fallback()
    end
  end
  map(
    "i",
    "<Esc>",
    popup_or("<C-e>", function()
      return "<Esc>"
    end),
    true
  )
  map({ "i", "n" }, "<CR>", function()
    if vim.fn.pumvisible() == 1 then
      return api.nvim_feedkeys(vim.keycode("<C-y>"), "n", false)
    end
    finish(text())
  end)
  map(
    "i",
    "<Tab>",
    popup_or("<C-n>", function()
      return "<C-x><C-u>"
    end),
    true
  )
  map("i", "<C-w>", "<C-S-w>") -- buftype=prompt turns <C-w> into a window prefix
  map({ "i", "n" }, "<Up>", browse(-1))
  map({ "i", "n" }, "<Down>", browse(1))
  map("i", "<C-c>", function()
    finish()
  end)
  for _, lhs in ipairs({ "<Esc>", "q", "<C-c>" }) do
    map("n", lhs, function()
      finish()
    end)
  end

  local function highlight()
    if type(opts.highlight) ~= "function" then
      return
    end
    api.nvim_buf_clear_namespace(buf, NS, 0, -1)
    for _, hl in ipairs(opts.highlight(text())) do
      api.nvim_buf_set_extmark(buf, NS, 0, hl[1], { end_col = hl[2], hl_group = hl[3], strict = false })
    end
  end
  highlight()
  api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    buffer = buf,
    callback = function()
      if api.nvim_win_is_valid(win) then
        highlight()
        vim.bo[buf].modified = false
        api.nvim_win_set_config(win, config())
        vim.fn.winrestview({ leftcol = 0 })
      end
    end,
  })
  api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = function()
      finish()
    end,
  })
  api.nvim_win_set_cursor(win, { 1, #text() })
  vim.cmd("startinsert!")
end

--- 'completefunc' of the input window.
function M.complete(findstart, base)
  if not input_state then
    return findstart == 1 and -3 or {}
  end
  if findstart == 1 then
    local text = api.nvim_buf_get_lines(input_state.buf, 0, 1, false)[1] or ""
    return #text:gsub("%S+$", "")
  end
  local ok, results = pcall(vim.fn.getcompletion, base, input_state.completion or "")
  return ok and results or {}
end

function M.setup()
  vim.ui.input, vim.notify = M.input, M.notify
  vim.ui.select = function(...)
    require("weld.picker").select(...)
  end
  vim.keymap.set("n", "<leader>n", function()
    require("weld.picker").notifications(M.get_history())
  end, { desc = "Notification History" })
  vim.keymap.set("n", "<leader>un", function()
    M.hide()
  end, { desc = "Dismiss All Notifications" })

  set_highlights()
  local group = api.nvim_create_augroup("WeldUI", { clear = true })
  api.nvim_create_autocmd("VimResized", {
    group = group,
    callback = function()
      for _, notif in pairs(queue) do
        notif.dirty = true
      end
    end,
  })
  api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      leaving = true
      refresh_timer:stop()
      M.hide()
    end,
  })
end

return M
