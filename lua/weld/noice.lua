-- Derived from noice.nvim (Apache-2.0, folke), with the options LazyVim gives it.
-- `vim.ui_attach` hands us the command line and the messages; anything that goes wrong in here
-- detaches again, so Neovim's own command line is always one error away, never lost.
local M = {}

local api, fn, levels = vim.api, vim.fn, vim.log.levels
local NS = api.nvim_create_namespace("weld_noice")

---@alias weld.Chunk {[1]: string, [2]?: string|integer}
---@class weld.Message
---@field event string
---@field kind string
---@field lines weld.Chunk[][]
---@field level? integer
---@field title? string
---@field time integer
---@field cmdline? table the command line that was open or had just closed

local attached = false
local queue, processing = {}, false -- UI events waiting for a context where the API works
local pending = {} ---@type weld.Message[] messages waiting for the next update
local history = {} ---@type weld.Message[]
local status = {} ---@type table<string, string>
local queue_timer, update_timer = assert(vim.uv.new_timer()), assert(vim.uv.new_timer())

pcall(function()
  require("ffi").cdef("extern int textlock; extern bool need_wait_return;")
end)
--- Windows are forbidden, or Neovim is about to ask for <Enter> below messages it already printed.
local function textlocked()
  local ok, value = pcall(function()
    local C = require("ffi").C
    return C.textlock ~= 0 or C.need_wait_return
  end)
  return ok and value
end

-- Text --------------------------------------------------------------------------------------------

---@param text string|table[] a string or ext_messages content: [attr_id, text, hl_id]
---@param lines? weld.Chunk[][] append to these
local function to_lines(text, lines)
  lines = lines or { {} }
  for _, chunk in ipairs(type(text) == "string" and { { 0, text } } or text) do
    local content = chunk[2]:gsub("%^M", "\r"):gsub("\r\n", "\n")
    for i, part in ipairs(vim.split(content, "\n", { plain = true })) do
      if i > 1 then
        lines[#lines + 1] = {}
      end
      -- a carriage return starts the line over
      local cr = part:match("^.*()\r")
      if cr then
        lines[#lines], part = {}, part:sub(cr + 1)
      end
      if part ~= "" then
        table.insert(lines[#lines], { part, chunk[3] and chunk[3] ~= 0 and chunk[3] or nil })
      end
    end
  end
  return lines
end

local function trim_empty(lines)
  while #lines > 0 and #lines[1] == 0 do
    table.remove(lines, 1)
  end
  while #lines > 0 and #lines[#lines] == 0 do
    table.remove(lines)
  end
  return lines
end

local function line_text(line)
  return table.concat(vim.tbl_map(function(chunk)
    return chunk[1]
  end, line))
end

local function text_of(lines)
  return table.concat(vim.tbl_map(line_text, lines), "\n")
end

local function width_of(lines)
  local width = 0
  for _, line in ipairs(lines) do
    width = math.max(width, fn.strdisplaywidth(line_text(line)))
  end
  return width
end

local function highlight(buf, ns, lines, row)
  for i, line in ipairs(lines) do
    local col = 0
    for _, chunk in ipairs(line) do
      if chunk[2] then
        api.nvim_buf_set_extmark(buf, ns, (row or 0) + i - 1, col, {
          end_col = col + #chunk[1],
          hl_group = chunk[2],
          strict = false,
        })
      end
      col = col + #chunk[1]
    end
  end
end

-- Views -------------------------------------------------------------------------------------------

local views = {} ---@type table<string, {buf?: integer, win?: integer, lines?: weld.Chunk[][]}>

local function view_win(name)
  local win = views[name] and views[name].win
  return win and api.nvim_win_is_valid(win) and win or nil
end

local function hide(name)
  local view = views[name]
  if not view then
    return
  end
  views[name] = nil
  local function close()
    local ok = pcall(function()
      if view.win and api.nvim_win_is_valid(view.win) then
        api.nvim_win_close(view.win, true)
      end
      if view.buf and api.nvim_buf_is_valid(view.buf) then
        api.nvim_buf_delete(view.buf, { force = true })
      end
    end)
    if not ok then -- textlock or the command-line window: later
      vim.defer_fn(close, 30)
    end
  end
  close()
end

--- Show `lines` in the window called `name`, reusing it when it is there.
---@param opts {enter?: boolean, wo?: table<string, any>}
local function show(name, lines, config, opts)
  local view = views[name]
  if view and (not view_win(name) or api.nvim_win_get_tabpage(view.win) ~= api.nvim_get_current_tabpage()) then
    hide(name)
    view = nil
  end
  if not view then
    view = { buf = api.nvim_create_buf(false, true) }
    views[name] = view
    vim.bo[view.buf].filetype = "weld_noice"
  end
  if view.win then
    if not vim.deep_equal(config, view.config) and config.relative then
      api.nvim_win_set_config(view.win, config)
    end
  else
    local win_config = vim.tbl_extend("force", { noautocmd = not opts.enter or nil }, config)
    view.win = api.nvim_open_win(view.buf, opts.enter or false, win_config)
    local wo = vim.tbl_extend("force", { wrap = false, foldenable = false, scrolloff = 0, sidescrolloff = 0 }, opts.wo)
    for option, value in pairs(wo) do
      api.nvim_set_option_value(option, value, { scope = "local", win = view.win })
    end
  end
  -- After opening the window: Neovim draws it empty the other way round when `:q` asks to save
  view.lines = lines
  vim.bo[view.buf].modifiable = true
  api.nvim_buf_clear_namespace(view.buf, NS, 0, -1)
  api.nvim_buf_set_lines(
    view.buf,
    0,
    -1,
    false,
    vim.tbl_map(function(line)
      return (line_text(line):gsub("\n", "\0"))
    end, lines)
  )
  vim.bo[view.buf].modifiable = false
  highlight(view.buf, NS, lines)
  view.config = config
  return view
end

local cursor ---@type {win: integer, row: integer, col: integer}? while a command line is open

local function show_cursor()
  if cursor and api.nvim_win_is_valid(cursor.win) then
    api.nvim_win_set_cursor(cursor.win, { cursor.row, cursor.col })
    api.nvim__redraw({ cursor = true, win = cursor.win, flush = true })
  end
end

local function redraw()
  api.nvim__redraw({ flush = true, statusline = true })
  show_cursor()
end

local function close_with_q(name, buf)
  vim.keymap.set("n", "q", function()
    hide(name)
  end, { buffer = buf, nowait = true, desc = "Close" })
end

local function show_split(name, lines, enter)
  local old = not enter and view_win(name) and views[name].lines
  if old then -- another long message while the split is open goes below the first
    lines = vim.list_extend(vim.list_slice(old), lines)
  end
  local rows = vim.o.lines - vim.o.cmdheight - (vim.o.laststatus >= 2 and 1 or 0) - (vim.o.showtabline == 2 and 1 or 0)
  local view = show(name, lines, {
    split = "below",
    win = -1,
    height = math.max(1, math.floor(rows * 0.2)),
  }, {
    enter = enter,
    wo = { wrap = true, list = false, spell = false, winhighlight = "Normal:NoiceSplit,FloatBorder:NoiceSplitBorder" },
  })
  close_with_q(name, view.buf)
  api.nvim_win_set_cursor(view.win, { 1, 0 })
end

local function show_popup(lines)
  local width, height = math.min(120, vim.o.columns - 2), math.min(20, vim.o.lines - 3)
  hide("popup")
  local view = show("popup", lines, {
    relative = "editor",
    style = "minimal",
    border = "rounded",
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height - 2) / 2),
    col = math.floor((vim.o.columns - width - 2) / 2),
  }, { enter = true, wo = { winhighlight = "Normal:NoicePopup,FloatBorder:NoicePopupBorder" } })
  close_with_q("popup", view.buf)
  api.nvim_create_autocmd("BufLeave", {
    buffer = view.buf,
    once = true,
    callback = vim.schedule_wrap(function()
      if views.popup == view then
        hide("popup")
      end
    end),
  })
end

-- Mini: bottom right, newest first ---------------------------------------------------------------

local MINI_TIMEOUT = 2000
local SPINNER = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local mini = {} ---@type {message: weld.Message, expires?: number, progress?: table}[] oldest first
local mini_timer = assert(vim.uv.new_timer())

local function now()
  return vim.uv.hrtime() / 1e6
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

local function progress_line(progress)
  local line = {}
  local function add(value, hl)
    if value and value ~= "" then
      table.insert(line, { value .. " ", hl })
    end
  end
  if progress.kind == "end" then
    add("✔", "NoiceLspProgressSpinner")
  else
    local text = progress.message and progress.message .. " " or ""
    if type(progress.percentage) == "number" then
      local width = math.max(20, fn.strdisplaywidth(text) + 2)
      text = (" "):rep(width - fn.strdisplaywidth(text)) .. text
      local done = fn.byteidx(text, math.min(width, math.floor(progress.percentage / 100 * width + 0.5)))
      done = done < 0 and #text or done
      table.insert(line, { text:sub(1, done), "NoiceFormatProgressDone" })
      table.insert(line, { text:sub(done + 1), "NoiceFormatProgressTodo" })
      table.insert(line, { " (" .. progress.percentage .. "%) " })
    else
      add(progress.message and text)
    end
    add(SPINNER[math.floor(now() / 80) % #SPINNER + 1], "NoiceLspProgressSpinner")
  end
  add(progress.title, "NoiceLspProgressTitle")
  add(progress.client, "NoiceLspProgressClient")
  return line
end

local function mini_draw()
  local lines = {}
  for i = #mini, 1, -1 do
    local item = mini[i]
    vim.list_extend(lines, item.progress and { progress_line(item.progress) } or item.message.lines)
  end
  if #lines == 0 then
    return hide("mini")
  end
  local width = width_of(lines)
  for i, line in ipairs(lines) do
    local pad = (" "):rep(width - fn.strdisplaywidth(line_text(line)))
    lines[i] = vim.list_extend({ { pad } }, line)
  end
  width = math.min(width, vim.o.columns)
  local height = math.min(#lines, 10)
  local bottom = vim.o.lines - vim.o.cmdheight - (vim.o.laststatus == 0 and 0 or 1)
  show("mini", lines, {
    relative = "editor",
    style = "minimal",
    border = "none",
    focusable = false,
    zindex = 60,
    width = width,
    height = height,
    row = bottom - height,
    col = vim.o.columns - width,
  }, {
    wo = {
      winblend = api.nvim_get_hl(0, { name = "Normal", link = false }).bg and 30 or 0,
      eventignorewin = "all",
      winhighlight = "Normal:NoiceMini,IncSearch:,CurSearch:,Search:",
    },
  })
end

local function mini_tick()
  local time, changed = now(), false
  for i = #mini, 1, -1 do
    local item = mini[i]
    if item.progress and item.progress.kind ~= "end" then
      changed = true -- the spinner
      if not vim.lsp.get_client_by_id(item.progress.client_id) then
        item.progress.kind, item.expires = "end", time + MINI_TIMEOUT
      end
    elseif item.expires <= time and not is_blocking() then
      table.remove(mini, i)
      changed = true
    end
  end
  if #mini == 0 then
    mini_timer:stop()
  end
  if changed then
    pcall(mini_draw) -- textlock or the command-line window: the next tick draws it
  end
end

local function mini_add(item)
  mini[#mini + 1] = item
  if not mini_timer:is_active() then
    mini_timer:start(100, 100, vim.schedule_wrap(mini_tick))
  end
end

-- Command line ------------------------------------------------------------------------------------

---@class weld.CmdlineFormat
---@field name string
---@field patterns? string[]
---@field icon string
---@field lang? string
---@field search? boolean at the bottom of the screen
local FORMATS = {
  { name = "Cmdline", patterns = { "^:" }, icon = "\u{f054}", lang = "vim" },
  { name = "Search", patterns = { "^/" }, icon = "\u{f002} \u{f103}", lang = "regex", search = true },
  { name = "Search", patterns = { "^%?" }, icon = "\u{f002} \u{f102}", lang = "regex", search = true },
  { name = "Filter", patterns = { "^:%s*!" }, icon = "$", lang = "bash" },
  { name = "Lua", patterns = { "^:%s*lua%s+", "^:%s*lua%s*=%s*", "^:%s*=%s*" }, icon = "\u{e620}", lang = "lua" },
  { name = "Help", patterns = { "^:%s*he?l?p?%s+" }, icon = "\u{f128}" },
  { name = "Calculator", patterns = { "^=" }, icon = "\u{f1ec}" },
  { name = "IncRename", patterns = { "^:%s*IncRename%s+" }, icon = "\u{f044} " },
}
local INPUT = { name = "Input", icon = "\u{f097b} " }

local cmdlines = {} ---@type table<integer, {text: string, pos: integer, firstc: string, prompt: string}>
local last_cmdline ---@type table? the one that produced the messages arriving now
local position ---@type integer[]?
local confirm ---@type weld.Message? a question whose choices arrive as a command line

--- The most specific format, and how many bytes of the text its icon stands for.
local function format_of(cmdline)
  if cmdline.prompt ~= "" then
    return INPUT, 0
  end
  local best, offset = nil, 0
  for _, format in ipairs(FORMATS) do
    for _, pattern in ipairs(format.patterns) do
      local _, to = (cmdline.firstc .. cmdline.text):find(pattern)
      if to and to > offset and cmdline.pos >= to - 1 then
        best, offset = format, to
      end
    end
  end
  return best, math.max(offset - 1, 0)
end

local function syntax(lang, text)
  local ok, parser = pcall(vim.treesitter.get_string_parser, text, lang)
  if not ok or not parser then
    return {}
  end
  local marks = {}
  parser:parse(true)
  parser:for_each_tree(function(tree, language)
    local query = vim.treesitter.query.get(language:lang(), "highlights")
    for id, node in query and query:iter_captures(tree:root(), text) or function() end do
      local name = query.captures[id]
      local row, from, end_row, to = node:range()
      if name:sub(1, 1) ~= "_" and name ~= "spell" and row == 0 then
        marks[#marks + 1] = { from, end_row == 0 and to or #text, "@" .. name .. "." .. query.lang }
      end
    end
  end)
  return marks
end

--- Icon, prompt and text as shown; also returns the byte column where the text starts.
local function cmdline_lines(cmdline)
  local format, hidden = format_of(cmdline)
  local lines, title = { {} }, format and format.name or ""
  local titled = #cmdline.prompt <= 60 and not cmdline.prompt:find("\n")
  if format and (format ~= INPUT or titled) then
    lines[1] = { { format.icon, "NoiceCmdlineIcon" .. format.name }, { " " } }
  end
  if cmdline.prompt ~= "" then
    if titled then
      title = cmdline.prompt:gsub("%s*:%s*$", "")
    else
      to_lines({ { 0, cmdline.prompt, api.nvim_get_hl_id_by_name("NoiceCmdlinePrompt") } }, lines)
    end
  elseif not format then
    table.insert(lines[1], { cmdline.firstc })
  end
  local start = #line_text(lines[#lines])
  vim.list_extend(lines[#lines], { { cmdline.text:sub(hidden + 1) }, { " " } }) -- a cell for the cursor
  return lines, start, hidden, format, title
end

local function cmdline_draw()
  local cmdline = cmdlines[math.max(0, unpack(vim.tbl_keys(cmdlines)))]
  if not cmdline then
    cursor, position, vim.g.ui_cmdline_pos = nil, nil, nil
    return hide("cmdline")
  end
  local lines, start, hidden, format, title = cmdline_lines(cmdline)
  local bottom = format and format.search or false
  local text = cmdline.text:sub(hidden + 1)
  local config
  if bottom then
    config = {
      row = vim.o.lines - 1,
      col = 0,
      width = vim.o.columns,
      height = 1,
      border = "none",
    }
  else
    for _, line in ipairs(lines) do
      table.insert(line, 1, { " " })
    end
    start = start + 1
    local name = format and format.name or ""
    local rename = name == "IncRename"
    local width = math.min(math.max(rename and 20 or 60, width_of(lines) - 1) + 2, vim.o.columns - 2)
    title = title ~= "" and " " .. title .. " " or ""
    config = {
      row = 2,
      col = math.floor((vim.o.columns - width - 2) / 2),
      width = width,
      height = math.min(#lines, vim.o.lines - 4),
      border = "rounded",
      title = title ~= "" and { { title, "NoiceCmdlinePopupTitle" .. name } } or nil,
      title_pos = title ~= "" and "center" or nil,
    }
    if rename then
      config.relative, config.row, config.col = "cursor", -3, -2
    end
  end
  config = vim.tbl_extend("keep", config, {
    relative = "editor",
    style = "minimal",
    focusable = false,
    zindex = 200,
    _cmdline_offset = fn.strdisplaywidth(line_text(lines[#lines]):sub(1, start)) - hidden,
  })
  if views.cmdline and views.cmdline.bottom ~= bottom then
    hide("cmdline")
  end
  local view = show("cmdline", lines, config, { wo = { eventignorewin = "all" } })
  local winhighlight = bottom and "Normal:NoiceCmdline,IncSearch:,CurSearch:,Search:"
    or ("Normal:NoiceCmdlinePopup,FloatBorder:NoiceCmdlinePopupBorder%s,IncSearch:,CurSearch:,Search:"):format(
      format and format.name or ""
    )
  if view.winhighlight ~= winhighlight then
    view.winhighlight = winhighlight
    api.nvim_set_option_value("winhighlight", winhighlight, { scope = "local", win = view.win })
  end
  view.bottom = bottom
  if format and format.lang then
    for _, mark in ipairs(syntax(format.lang, text)) do
      api.nvim_buf_set_extmark(view.buf, NS, #lines - 1, start + mark[1], {
        end_col = start + mark[2],
        hl_group = mark[3],
        priority = 110,
        strict = false,
      })
    end
  end
  local screen = fn.screenpos(view.win, #lines, start + 1)
  if screen.row > 0 then
    position = { screen.row, screen.col - 2 }
    vim.g.ui_cmdline_pos = position
  end
  cursor = { win = view.win, row = #lines, col = start + math.max(0, cmdline.pos - hidden) }
  show_cursor()
end

local function confirm_draw(prompt)
  local lines = vim.deepcopy(confirm.lines)
  if not line_text(lines[#lines]):find("%s$") then
    to_lines(" ", lines)
  end
  to_lines(prompt, lines)
  local choices = confirm.kind == "confirm" and line_text(lines[#lines]):match("(.*):")
  if choices then
    lines[#lines] = nil
    if #trim_empty(lines) > 0 then
      lines[#lines + 1] = {}
    end
    local buttons = {}
    for _, choice in ipairs(vim.split(choices, ", ", { plain = true })) do
      local hl = choice:find("[", 1, true) and "NoiceFormatConfirmDefault" or "NoiceFormatConfirm"
      vim.list_extend(buttons, { { " " .. choice .. " ", hl }, { " " } })
    end
    buttons[#buttons] = nil
    local pad = math.floor((width_of(lines) - width_of({ buttons })) / 2)
    lines[#lines + 1] = vim.list_extend({ { (" "):rep(math.max(0, pad)) } }, buttons)
  end
  for _, line in ipairs(lines) do
    table.insert(line, 1, { " " })
  end
  local width = math.min(width_of(lines) + 1, vim.o.columns - 2)
  local height = 0
  for _, line in ipairs(lines) do
    height = height + math.max(1, math.ceil(width_of({ line }) / width))
  end
  local view = show(
    "confirm",
    lines,
    {
      relative = "editor",
      style = "minimal",
      border = "rounded",
      title = " Confirm ",
      title_pos = "center",
      focusable = false,
      zindex = 210,
      row = 2,
      col = math.floor((vim.o.columns - width - 2) / 2),
      width = width,
      height = math.min(height, vim.o.lines - 4),
    },
    {
      wo = {
        eventignorewin = "all",
        wrap = true,
        linebreak = false,
        winhighlight = "Normal:NoiceConfirm,FloatBorder:NoiceConfirmBorder",
      },
    }
  )
  cursor = { win = view.win, row = #lines, col = #line_text(lines[#lines]) - 1 }
  show_cursor()
end

--- Screen {row, col} of the command line's text for a completion menu, with the meaning of blink's
--- `vim.g.ui_cmdline_pos`: 1-based row, and the 0-based column left of the first character.
---@return integer[]?
function M.cmdline_pos()
  return position
end

-- Search count: virtual text on the cursor line, gone with the search highlight -------------------

local count_mark ---@type {buf: integer, id: integer}?
local count_timer = assert(vim.uv.new_timer())

local function hide_count()
  count_timer:stop()
  if count_mark and api.nvim_buf_is_valid(count_mark.buf) then
    api.nvim_buf_del_extmark(count_mark.buf, NS, count_mark.id)
  end
  count_mark = nil
end

local function show_count(message)
  hide_count()
  local buf, cursor = api.nvim_get_current_buf(), api.nvim_win_get_cursor(0)
  count_mark = {
    buf = buf,
    id = api.nvim_buf_set_extmark(buf, NS, cursor[1] - 1, 0, {
      virt_text = { { vim.trim(text_of(message.lines)), "NoiceVirtualText" } },
      virt_text_pos = "eol",
      hl_mode = "combine",
    }),
  }
  count_timer:start(
    30,
    30,
    vim.schedule_wrap(function()
      if vim.v.hlsearch == 0 then
        hide_count()
      end
    end)
  )
end

-- Message history ---------------------------------------------------------------------------------

local BADGES = {
  [levels.TRACE] = { "Trace", "NoiceFormatLevelTrace" },
  [levels.DEBUG] = { "Debug", "NoiceFormatLevelDebug" },
  [levels.INFO] = { "\u{f449}  Info", "NoiceFormatLevelInfo" },
  [levels.WARN] = { "\u{ea6c}  Warn", "NoiceFormatLevelWarn" },
  [levels.ERROR] = { "\u{ea87}  Error", "NoiceFormatLevelError" },
}

local function badge(message)
  local level = BADGES[message.level]
  return level and { { " " .. level[1] .. " ", level[2] }, { " " } } or {}
end

--- Level, time, origin and command in front of the message.
local function details(message)
  local head = badge(message)
  vim.list_extend(head, {
    { os.date("%X", message.time), "NoiceFormatDate" },
    { " " },
    { message.event .. (message.kind ~= "" and "." .. message.kind or ""), "NoiceFormatEvent" },
    { " " },
  })
  if message.title then
    vim.list_extend(head, { { message.title, "NoiceFormatTitle" }, { " " } })
  end
  if message.cmdline then
    vim.list_extend(head, cmdline_lines(message.cmdline)[1])
  end
  local lines = vim.list_slice(message.lines)
  lines[1] = vim.list_extend(head, lines[1] or {})
  return lines
end

local function remember(message)
  history[#history + 1] = message
  if #history > 1000 then -- shortcut: noice keeps everything, raise if a session needs more
    table.remove(history, 1)
  end
end

local function is_notable(message)
  return message.event == "notify"
    or (message.level or 0) >= levels.WARN
    or (message.event == "msg_show" and message.kind == "")
    or (message.event == "lsp" and message.kind == "message")
end

--- What `:Noice` lists, newest first: {time, level, title, msg}.
local function notifications()
  local items = {}
  for i = #history, 1, -1 do
    local message = history[i]
    if is_notable(message) then
      items[#items + 1] = {
        time = message.time,
        level = message.level or levels.INFO,
        title = message.title or "",
        msg = text_of(message.lines),
      }
    end
  end
  return items
end

-- Routing -----------------------------------------------------------------------------------------

local ERRORS = { emsg = true, echoerr = true, lua_error = true, rpc_error = true }
-- noice drops the shell_* and verbose kinds, which leaves `:!cmd` without any output
local ECHO = {}
for kind in (",echo,echomsg,lua_print,list_cmd,shell_out,shell_err,shell_ret,verbose"):gmatch("[^,]*") do
  ECHO[kind] = true
end

local function notify(messages, title, level, id)
  local lines = {}
  for _, message in ipairs(messages) do
    vim.list_extend(lines, message.lines)
  end
  require("weld.ui").notify(text_of(lines), level, {
    id = id,
    title = title,
    keep = is_blocking,
    highlight = function(buf, ns)
      highlight(buf, ns, lines)
    end,
  })
end

local captured ---@type weld.Message[]? messages of the command being redirected

--- Send the pending messages to their views.
local function update()
  update_timer:stop()
  if textlocked() then -- no window can open now
    return update_timer:start(33, 0, vim.schedule_wrap(update))
  end
  local messages = pending
  pending = {}
  local echo = {}
  for _, message in ipairs(messages) do
    local text = text_of(message.lines)
    if captured then
      captured[#captured + 1] = message
    elseif text:find("%d+L, %d+B") or text:find("; after #%d+") or text:find("; before #%d+") then
      mini_add({ message = message, expires = now() + MINI_TIMEOUT })
      mini_draw()
    elseif #message.lines >= 20 and pcall(show_split, "output", details(message)) then
      -- shown: a split cannot open from the command-line window, a notification can
    elseif ERRORS[message.kind] then
      notify({ message }, "Error", levels.ERROR)
    elseif message.kind == "wmsg" then
      notify({ message }, "Warning", levels.WARN)
    elseif ECHO[message.kind] then
      echo[#echo + 1] = message
    end
  end
  if #echo > 0 then
    notify(echo, "Messages", levels.INFO, "weld_messages")
  end
  redraw()
end

local function schedule_update()
  if not update_timer:is_active() then
    update_timer:start(33, 0, vim.schedule_wrap(M._guard(update)))
  end
end

-- UI events ---------------------------------------------------------------------------------------

local events = {}
local seen ---@type table? the last message event, repeated by Neovim on every redraw
local last ---@type weld.Message?

function events.msg_show(kind, content, replace_last, _, append, id)
  if kind == "confirm" or kind == "confirm_sub" or kind == "number_prompt" then
    confirm = { event = "msg_show", kind = kind, lines = trim_empty(to_lines(content)), time = os.time() }
    if #confirm.lines == 0 then
      confirm.lines = { {} }
    end
    return
  end
  local event = { kind, content, replace_last }
  if not append and vim.deep_equal(seen, event) then
    return
  end
  seen = event
  if kind == "search_count" then
    show_count({ lines = to_lines(content) })
    return schedule_update()
  end
  if last and append and last.kind == kind and pending[#pending] == last then
    to_lines(content, last.lines)
    return
  end
  if last and (replace_last or (id and last.id == id)) and pending[#pending] == last then
    pending[#pending] = nil
  end
  last = {
    event = "msg_show",
    kind = kind,
    id = id,
    lines = trim_empty(to_lines(content)),
    level = ERRORS[kind] and levels.ERROR or kind == "wmsg" and levels.WARN or nil,
    time = os.time(),
    cmdline = last_cmdline,
  }
  remember(last)
  if #last.lines > 0 then
    pending[#pending + 1] = last
    schedule_update()
  end
end

function events.msg_clear()
  seen, last = nil, nil
  hide_count()
end

function events.msg_history_show(entries)
  local lines = { {} }
  for i, entry in ipairs(entries) do
    if i > 1 and not entry[3] then
      lines[#lines + 1] = {}
    end
    to_lines(entry[2], lines)
  end
  hide("messages")
  vim.schedule(M._guard(function()
    show_split("messages", lines, true)
  end))
end

local function set_status(name, content, keep)
  local text = text_of(to_lines(content))
  if text == "" and keep then
    return
  end
  status[name] = text ~= "" and text or nil
  schedule_update()
end

function events.msg_showmode(content)
  set_status("mode", content)
end

function events.msg_showcmd(content)
  set_status("command", content, true)
end

function events.cmdline_show(content, pos, firstc, prompt, _, level)
  local text = table.concat(vim.tbl_map(function(chunk)
    return chunk[2]
  end, content))
  if confirm then
    return confirm_draw(prompt .. text)
  end
  local cmdline = { text = text, pos = pos, firstc = firstc, prompt = prompt }
  if not vim.deep_equal(cmdline, cmdlines[level]) then
    cmdlines[level], last_cmdline = cmdline, cmdline
    cmdline_draw()
  end
end

function events.cmdline_pos(pos, level)
  local cmdline = cmdlines[level]
  if cmdline and cmdline.pos ~= pos then
    cmdline.pos = pos
    cmdline_draw()
  end
end

function events.cmdline_hide(level)
  if confirm then
    confirm, cursor = nil, nil
    return hide("confirm")
  end
  if cmdlines[level] then
    local closed = cmdlines[level]
    cmdlines[level] = nil
    vim.defer_fn(function()
      if last_cmdline == closed then
        last_cmdline = nil
      end
    end, 100)
    cmdline_draw()
  end
end

--- Neovim's own command line takes over: for good after an error, or while windows are forbidden.
local function detach()
  if not attached then
    return
  end
  attached = false
  vim.ui_detach(NS)
  queue, cmdlines, confirm, seen, last, status = {}, {}, nil, nil, nil, {}
  cursor, position, vim.g.ui_cmdline_pos = nil, nil, nil
  hide("cmdline")
  hide("confirm")
  vim.o.cmdheight = 1
end

local function enable_when_free()
  local timer = assert(vim.uv.new_timer())
  timer:start(
    50,
    50,
    vim.schedule_wrap(function()
      if timer:is_active() and not is_blocking() and not textlocked() then
        timer:close()
        M.enable()
      end
    end)
  )
end

--- Native command line until this one is over, e.g. input() inside an <expr> mapping (E565).
local function go_native()
  detach()
  vim.cmd("redraw!")
  enable_when_free()
end

--- Wrap `f` so that an error gives the native UI back instead of repeating for every key.
function M._guard(f)
  return function(...)
    local ok, err = xpcall(f, debug.traceback, ...)
    if ok then
      return
    end
    local locked = err:find("E565:", 1, true) or err:find("E11:", 1, true)
    vim.schedule(function()
      if locked then
        return go_native()
      end
      detach()
      vim.cmd("redraw!")
      require("weld.ui").notify(
        "The native command line is back; `:Noice enable` tries again.\n" .. err,
        levels.ERROR,
        { title = "weld.noice" }
      )
    end)
  end
end

local function process()
  processing = true
  queue_timer:stop()
  while #queue > 0 do
    local item = table.remove(queue, 1)
    M._guard(events[item[1]])(unpack(item, 2, item.n))
  end
  processing = false
  if #pending > 0 and is_blocking() and not textlocked() then
    M._guard(update)() -- the timer may not get a turn before the answer
  end
end

local function on_event(event, ...)
  if event == "msg_show" and ... == "return_prompt" then
    api.nvim_input("<cr>")
    return true
  end
  if not events[event] then
    return
  end
  queue[#queue + 1] = vim.F.pack_len(event, ...)
  if vim.in_fast_event() then
    queue_timer:start(0, 0, vim.schedule_wrap(process))
  elseif not processing then
    process()
  end
  return true
end

-- Public API --------------------------------------------------------------------------------------

--- Partial command (showcmd) and mode message ("recording @q") for the statusline.
M.status = {
  command = function()
    return status.command
  end,
  mode = function()
    return status.mode
  end,
}

--- `vim.notify` that also lands in `:Noice`.
function M.notify(msg, level, opts)
  if vim.in_fast_event() then
    return vim.schedule(function()
      M.notify(msg, level, opts)
    end)
  end
  level = type(level) == "string" and levels[level:upper()] or level
  level = BADGES[level] and level or levels.INFO
  local title = level == levels.ERROR and "Error" or level == levels.WARN and "Warning" or "Notify"
  remember({
    event = "notify",
    kind = BADGES[level][1]:match("%a+$"):lower(),
    lines = to_lines(tostring(msg == nil and "" or msg)),
    level = level,
    title = opts and opts.title,
    time = os.time(),
  })
  return require("weld.ui").notify(msg, level, vim.tbl_extend("keep", opts or {}, { title = title }))
end

--- Scroll the hover or signature window of the current buffer.
---@return boolean? scrolled
function M.scroll(delta)
  local win = vim.b.lsp_floating_preview
  if not win or not api.nvim_win_is_valid(win) then
    return
  end
  vim.wo[win].scrolloff = 0
  vim.schedule(function() -- may be called from an <expr> mapping
    if api.nvim_win_is_valid(win) then
      api.nvim_win_call(win, function()
        vim.cmd("normal! " .. math.abs(delta) .. (delta > 0 and "\5" or "\25"))
      end)
      require("weld.lsp.float").settle(win)
    end
  end)
  return true
end

--- Run a command and show everything it prints in a popup.
---@param cmd string|function
function M.redirect(cmd)
  if not attached then
    return
  end
  update()
  captured = {}
  local ok, err = pcall(type(cmd) == "function" and cmd or vim.cmd, type(cmd) == "string" and cmd or nil)
  vim.cmd.redraw()
  process()
  update()
  local messages = captured
  captured = nil
  local lines = {}
  for _, message in ipairs(messages) do
    local message_lines = vim.list_slice(message.lines)
    message_lines[1] = vim.list_extend(badge(message), message_lines[1])
    vim.list_extend(lines, message_lines)
  end
  if #lines > 0 then
    show_popup(lines)
    redraw()
  end
  if not ok then
    M.notify(err, levels.ERROR, { title = "Noice" })
  end
end

local function list(filter)
  local lines = {}
  for _, message in ipairs(history) do
    if not filter or filter(message) then
      vim.list_extend(lines, details(message))
    end
  end
  return lines
end

local commands = {
  history = function()
    local lines = list(is_notable)
    if #lines > 0 then
      show_split("history", lines, true)
    end
  end,
  all = function()
    local lines = list()
    if #lines > 0 then
      show_split("history", lines, true)
    end
  end,
  last = function()
    for i = #history, 1, -1 do
      if is_notable(history[i]) then
        return show_popup(details(history[i]))
      end
    end
  end,
  errors = function()
    local lines = {}
    for i = #history, 1, -1 do
      if history[i].level == levels.ERROR then
        vim.list_extend(lines, details(history[i]))
      end
    end
    if #lines > 0 then
      show_popup(lines)
    end
  end,
  dismiss = function()
    pending, mini = {}, {}
    hide_count()
    for _, name in ipairs({ "mini", "output", "messages", "history", "popup" }) do
      hide(name)
    end
    require("weld.ui").hide()
  end,
  enable = function()
    M.enable()
  end,
  disable = function()
    M.disable()
  end,
}

function commands.pick()
  require("weld.picker").notifications(notifications())
end
commands.snacks = commands.pick

function M.cmd(name)
  (commands[name] or commands.history)()
end

function M.enable()
  if attached or #api.nvim_list_uis() == 0 then
    return
  end
  for _, ui in ipairs(api.nvim_list_uis()) do
    if ui.ext_cmdline or ui.ext_messages then
      return -- a GUI draws these itself
    end
  end
  attached = true
  vim.notify = M.notify
  vim.ui_attach(NS, { ext_cmdline = true, ext_messages = true }, on_event)
end

function M.disable()
  detach()
  vim.notify = require("weld.ui").notify
end

-- LSP ---------------------------------------------------------------------------------------------

local progress = {} ---@type table<string, table> running items by client and token

local function on_progress(args)
  local params = args.data.params
  local client = vim.lsp.get_client_by_id(args.data.client_id)
  if not attached or not client or type(params.value) ~= "table" then
    return
  end
  local id = client.id .. "." .. params.token
  local item = progress[id]
  if not item then
    item = { progress = { client_id = client.id, client = client.name } }
    progress[id] = item
    mini_add(item)
  end
  item.progress = vim.tbl_extend("force", item.progress, params.value)
  if params.value.kind == "end" then
    progress[id] = nil
    item.expires = now() + MINI_TIMEOUT
    pcall(mini_draw) -- the timer only redraws running items
  end
end

local LSP_LEVELS = { levels.ERROR, levels.WARN, levels.INFO, levels.DEBUG }

local function on_lsp_message(_, result, ctx)
  local client = vim.lsp.get_client_by_id(ctx.client_id)
  local title = ("LSP Message (%s)"):format(client and client.name or "lsp id=" .. ctx.client_id)
  local level = LSP_LEVELS[result.type] or levels.INFO
  remember({
    event = "lsp",
    kind = "message",
    lines = to_lines(result.message),
    level = level,
    title = title,
    time = os.time(),
  })
  require("weld.ui").notify(result.message, level, { title = title })
end

-- Setup -------------------------------------------------------------------------------------------

local function set_highlights()
  for name, link in pairs({
    Cmdline = "MsgArea",
    CmdlineIcon = "DiagnosticSignInfo",
    CmdlineIconSearch = "DiagnosticSignWarn",
    CmdlinePrompt = "Title",
    CmdlinePopup = "Normal",
    CmdlinePopupBorder = "DiagnosticSignInfo",
    CmdlinePopupTitle = "DiagnosticSignInfo",
    CmdlinePopupBorderSearch = "DiagnosticSignWarn",
    Confirm = "Normal",
    ConfirmBorder = "DiagnosticSignInfo",
    Mini = "MsgArea",
    Popup = "NormalFloat",
    PopupBorder = "FloatBorder",
    Split = "NormalFloat",
    SplitBorder = "FloatBorder",
    VirtualText = "DiagnosticVirtualTextInfo",
    FormatProgressTodo = "CursorLine",
    FormatEvent = "NonText",
    FormatDate = "Special",
    FormatConfirm = "CursorLine",
    FormatConfirmDefault = "Visual",
    FormatTitle = "Title",
    FormatLevelDebug = "NonText",
    FormatLevelTrace = "NonText",
    FormatLevelInfo = "DiagnosticVirtualTextInfo",
    FormatLevelWarn = "DiagnosticVirtualTextWarn",
    FormatLevelError = "DiagnosticVirtualTextError",
    LspProgressSpinner = "Constant",
    LspProgressTitle = "NonText",
    LspProgressClient = "Title",
  }) do
    api.nvim_set_hl(0, "Noice" .. name, { link = link, default = true })
  end
  -- a copy: views remap Search itself to nothing
  local search = api.nvim_get_hl(0, { name = "Search", link = false })
  search.default = true
  api.nvim_set_hl(0, "NoiceFormatProgressDone", search)
  for _, format in ipairs(vim.list_extend({ INPUT }, FORMATS)) do
    api.nvim_set_hl(0, "NoiceCmdlineIcon" .. format.name, { link = "NoiceCmdlineIcon", default = true })
    api.nvim_set_hl(0, "NoiceCmdlinePopupBorder" .. format.name, { link = "NoiceCmdlinePopupBorder", default = true })
    api.nvim_set_hl(0, "NoiceCmdlinePopupTitle" .. format.name, { link = "NoiceCmdlinePopupBorder" .. format.name, default = true })
  end
end

function M.setup()
  set_highlights()
  vim.lsp.handlers["window/showMessage"] = on_lsp_message
  vim.notify = M.notify

  local group = api.nvim_create_augroup("WeldNoice", { clear = true })
  local function autocmd(event, callback)
    api.nvim_create_autocmd(event, { group = group, callback = callback })
  end
  autocmd("ColorScheme", set_highlights)
  autocmd("LspProgress", on_progress)
  autocmd("UIEnter", function() -- never without a UI; startup prompts stay native
    if textlocked() then
      return enable_when_free()
    end
    M.enable()
  end)
  autocmd("VimLeavePre", M.disable)
  -- Neovim does not announce input() called by an <expr> mapping until something redraws
  autocmd("CmdlineEnter", function()
    vim.defer_fn(function()
      if attached and not next(cmdlines) and not confirm and fn.getcmdtype() == "@" then
        go_native()
      end
    end, 20)
  end)
  autocmd("SwapExists", function()
    if attached then
      M._guard(update)()
    end
  end)
  if vim.v.vim_did_enter == 1 then
    vim.schedule(M.enable)
  end

  local names = vim.tbl_keys(commands)
  table.sort(names)
  api.nvim_create_user_command("Noice", function(args)
    M.cmd(vim.trim(args.args))
  end, {
    nargs = "?",
    desc = "Noice",
    complete = function(prefix)
      return vim.tbl_filter(function(name)
        return vim.startswith(name, prefix)
      end, names)
    end,
  })
  for _, name in ipairs(names) do
    api.nvim_create_user_command("Noice" .. name:sub(1, 1):upper() .. name:sub(2), function()
      M.cmd(name)
    end, { desc = "Noice " .. name })
  end

  local map = vim.keymap.set
  map("n", "<leader>sn", "", { desc = "+noice" })
  for key, spec in pairs({
    l = { "last", "Noice Last Message" },
    h = { "history", "Noice History" },
    a = { "all", "Noice All" },
    d = { "dismiss", "Dismiss All" },
    t = { "pick", "Noice Picker" },
  }) do
    map("n", "<leader>sn" .. key, function()
      M.cmd(spec[1])
    end, { desc = spec[2] })
  end
  map("c", "<S-Enter>", function()
    M.redirect(fn.getcmdline())
  end, { desc = "Redirect Cmdline" })
  for key, spec in pairs({ ["<c-f>"] = { 4, "Scroll Forward" }, ["<c-b>"] = { -4, "Scroll Backward" } }) do
    map({ "i", "n", "s" }, key, function()
      if not M.scroll(spec[1]) then
        return key
      end
    end, { silent = true, expr = true, desc = spec[2] })
  end
end

return M
