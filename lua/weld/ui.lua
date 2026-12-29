-- Derived from snacks.nvim (Apache-2.0, folke): notifier, input and ui_select.
local M = {}

local api, levels = vim.api, vim.log.levels
local round, prompts = require("weld.round"), require("weld.prompts")
local NS, LOOK = api.nvim_create_namespace("weld_ui"), api.nvim_create_namespace("weld_ui_look")
local leaving = false

local function headless()
  return #api.nvim_list_uis() == 0
end

-- Notifier ----------------------------------------------------------------------------------------

local TIMEOUT, REFRESH = 3000, 50
local MIN, WIDTH, HEIGHT = 40, 0.4, 0.6 -- cells at least, and shares of the screen at most

local LEVELS = {
  [levels.TRACE] = { name = "Trace", icon = "\u{eda6}" },
  [levels.DEBUG] = { name = "Debug", icon = "\u{f188}" },
  [levels.INFO] = { name = "Info", icon = "\u{f05a}" },
  [levels.WARN] = { name = "Warn", icon = "\u{f071}" },
  [levels.ERROR] = { name = "Error", icon = "\u{f057}" },
}
local PLAIN = { Notify = true, Messages = true, Warning = true, Error = true } -- titles that say what the sign says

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
---@field lines? string[]
---@field text? integer width of the longest line
---@field sign? string
---@field source? string
---@field top? integer the row it keeps while it is shown

local queue = {} ---@type table<string|number, weld.Notif>
local history = {} ---@type table<string|number, weld.Notif>
local next_id = 0
local refresh_timer = assert(vim.uv.new_timer())
local refreshing = false
local stale, drawn = false, nil ---@type boolean, string? something changed; where the notices are now

local function now()
  return vim.uv.hrtime() / 1e6
end

local function level_number(level)
  if type(level) == "string" then
    level = levels[level:upper()]
  end
  return LEVELS[level] and level or levels.INFO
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

---@param notif weld.Notif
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
      queue[key], stale = nil, true
      close_notif(notif)
    end
  end
end

local function render(notif)
  if type(notif.opts) == "function" then
    notif.opts(notif)
  end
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
  notif.lines = vim.split(notif.msg, "\n", { plain = true })
  vim.bo[notif.buf].modifiable = true
  api.nvim_buf_clear_namespace(notif.buf, NS, 0, -1)
  api.nvim_buf_set_lines(notif.buf, 0, -1, false, notif.lines)
  vim.bo[notif.buf].modifiable = false
  if notif.highlight then
    notif.highlight(notif.buf, NS)
  end
  notif.text = 0
  for _, line in ipairs(notif.lines) do
    notif.text = math.max(notif.text, vim.fn.strdisplaywidth(line))
  end
  notif.sign = vim.trim(notif.icon) .. "  "
  notif.source = PLAIN[notif.title] and "" or vim.trim(notif.title)
  notif.dirty = false
end

local function columns(text)
  return api.nvim_strwidth(text)
end

--- Cells for the whole notice on one row.
local function row_width(notif)
  return columns(notif.sign) + notif.text + (notif.source ~= "" and 3 + columns(notif.source) or 0)
end

--- Now, also while Neovim waits for a key.
local function redraw(wins)
  for _, win in ipairs(wins) do
    api.nvim__redraw({ win = win, valid = false })
  end
  api.nvim__redraw({ flush = true, cursor = false })
end

local function set_options(win, options)
  for name, value in pairs(options) do
    api.nvim_set_option_value(name, value, { scope = "local", win = win })
  end
end

local function open(notif, config, options)
  if notif.win and api.nvim_win_is_valid(notif.win) then
    api.nvim_win_set_config(notif.win, config)
  else
    notif.win = api.nvim_open_win(notif.buf, false, vim.tbl_extend("force", config, { noautocmd = true }))
  end
  set_options(notif.win, options)
end

--- The window of a notice. `head`: its source gets a row of its own above the text.
local function show(notif, config, tone, head)
  local group = "WeldNotice" .. LEVELS[notif.level].name
  local sign = ("%%#%sSign# %s"):format(group, (notif.sign:gsub("%%", "%%%%")))
  local blank = " " .. (" "):rep(columns(notif.sign))
  open(notif, config, {
    wrap = true,
    linebreak = true,
    conceallevel = 2,
    list = false,
    statuscolumn = head and blank
      or ("%%{%%v:lnum==1&&v:virtnum==0?'%s':'%s'%%}"):format((sign:gsub("'", "''")), blank),
    winbar = head and sign .. "%#Bold#" .. notif.source:gsub("%%", "%%%%") .. "%#WeldMuted#%=" .. head or "",
    winhighlight = ("Normal:%s,NormalNC:%s,LineNr:%s,CursorLineNr:%s,WinBar:%s,WinBarNC:%s,FloatBorder:%sSign,IncSearch:,CurSearch:,Search:"):format(
      tone,
      tone,
      tone,
      tone,
      tone,
      tone,
      group
    ),
  })
  api.nvim_buf_clear_namespace(notif.buf, LOOK, 0, -1)
  if #notif.lines == 1 and not head then
    api.nvim_buf_set_extmark(notif.buf, LOOK, 0, 0, {
      end_col = #notif.lines[1],
      hl_group = "Bold",
      virt_text = notif.source ~= "" and { { notif.source .. " ", "WeldMuted" } } or nil,
      virt_text_pos = "right_align",
    })
  end
end

--- The notices as cards at the top right, one below the other, as many as fit. Each keeps its row while it is shown,
--- unless a worse one takes it.
local function stack(notifs, right)
  local top = #api.nvim_list_tabpages() > 1 and vim.o.showtabline > 0 and 1 or vim.o.showtabline == 2 and 1 or 0
  local last = round.bottom()
  local most = math.max(MIN, math.floor(vim.o.columns * WIDTH))
  local taken, wins = {}, {}
  --- First row from `from` on with `height` free ones.
  local function find(height, from)
    for row = from, last - height do
      local free = true
      for i = row, row + height - 1 do
        free = free and not taken[i]
      end
      if free then
        return row
      end
    end
  end
  for _, notif in ipairs(notifs) do
    local alone = #notif.lines == 1 and row_width(notif) + 2 <= most
    local width = alone and row_width(notif) or columns(notif.sign) + notif.text
    width = math.min(math.max(width + 2, MIN), most, right - 2)
    local head = not alone and notif.source ~= "" and "" or nil
    local config, tone = round.border(width, false, "WeldNotice" .. LEVELS[notif.level].name)
    config = vim.tbl_extend("error", config, {
      relative = "editor", style = "minimal", row = 0, col = right - width - 2, width = width, height = 2, zindex = 100,
    })
    show(notif, config, tone, head)
    local text = alone and 1 or api.nvim_win_text_height(notif.win, {}).all
    local limit = math.max(3, math.floor(vim.o.lines * HEIGHT))
    config.height = math.min(text + (head and 1 or 0), limit)
    if config.height < text + (head and 1 or 0) then
      show(notif, config, tone, ("%d more lines "):format(text - limit + 1))
    end
    notif.top = find(config.height + 2, notif.top or top)
    if notif.top then
      for i = notif.top, notif.top + config.height + 1 do
        taken[i] = true
      end
      config.row = notif.top
      api.nvim_win_set_config(notif.win, config)
      round.behind(notif.win)
      notif.shown = notif.shown or now()
      wins[#wins + 1] = notif.win
    else -- comes back when there is room
      notif.shown = nil
      close_notif(notif)
    end
  end
  redraw(wins)
end

--- Expire old notifications and show the others, the worst first.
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
      if notif.win and not (api.nvim_win_is_valid(notif.win) and api.nvim_win_get_tabpage(notif.win) == tab) then
        close_notif(notif)
        stale = true
      end
      if notif.dirty or not notif.buf or type(notif.opts) == "function" then
        render(notif)
        stale = true
      end
    end
  end
  if #notifs == 0 then
    return
  end
  local right = round.right()
  right = (right < 50 or right == vim.o.columns) and vim.o.columns - 1 or right
  local place = ("%d %d %d %d"):format(#api.nvim_list_tabpages(), right, vim.o.columns, vim.o.lines)
  if not stale and place == drawn then
    return
  end
  table.sort(notifs, function(a, b)
    if a.level ~= b.level then
      return a.level > b.level
    end
    return a.added < b.added
  end)
  stack(notifs, right)
  stale, drawn = false, place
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
    notif.added, notif.win, notif.buf, notif.top = old.added, old.win, old.buf, old.top
    notif.shown, notif.dirty = old.shown and now(), true
  end
  stale = true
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
  local c = round.colors()
  for _, level in pairs(LEVELS) do
    local color = ({ Error = c.error, Warn = c.warn, Info = c.accent })[level.name]
    local tint = color and round.mix(c.panel, color, 0.18) or c.panel
    local group = "WeldNotice" .. level.name
    api.nvim_set_hl(0, group, { fg = c.text, bg = tint })
    api.nvim_set_hl(0, group .. "Sign", { fg = color or c.muted })
  end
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
  prompt = columns(prompt) > vim.o.columns - 30 and vim.fn.strcharpart(prompt, 0, vim.o.columns - 31) .. "\u{2026}"
    or prompt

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
    local width = columns(prompts.FIELD .. prompt) + 2 + vim.fn.strdisplaywidth(text()) + 1 + prompts.AIR
    local ret, tone = prompts.field("input", math.max(60, width))
    ret.zindex = math.max((api.nvim_win_get_config(parent).zindex or 50) + 1, 101) -- over the notices
    return ret, tone
  end

  api.nvim_buf_set_lines(buf, 0, -1, false, { ((opts.default or ""):gsub("\n", " ")) })
  api.nvim_buf_set_extmark(buf, LOOK, 0, 0, {
    virt_text = { { prompts.FIELD, "WeldAccent" }, { prompt .. (prompt ~= "" and "  " or ""), "WeldMuted" } },
    virt_text_pos = "inline",
    right_gravity = false,
  })
  local place, tone = config()
  local win = api.nvim_open_win(buf, true, place)
  round.behind(win)
  prompts.hold(buf, LOOK, place.width)
  set_options(win, {
    winhighlight = ("Normal:%s,FloatBorder:WeldOutline"):format(tone),
    cursorline = false,
    wrap = false,
    sidescrolloff = prompts.SCROLL,
  })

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
    prompts.leave("input")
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
        place = config()
        api.nvim_win_set_config(win, place)
        round.behind(win)
        prompts.hold(buf, LOOK, place.width)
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
  api.nvim_create_autocmd("ColorScheme", { group = group, callback = set_highlights })
  api.nvim_create_autocmd("User", {
    group = group,
    pattern = "WeldRound",
    callback = function()
      stale = true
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
