-- Derived from noice.nvim (Apache-2.0, folke), with the options LazyVim gives it.
-- `vim.ui_attach` hands us the command line and the messages; anything that goes wrong in here
-- detaches again, so Neovim's own command line is always one error away, never lost.
local M = {}

local round, island = require("weld.round"), require("weld.statusline")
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
  local block = api.nvim_get_hl_id_by_name("ErrorMsg") -- in many colorschemes a block of colour
  for _, chunk in ipairs(type(text) == "string" and { { 0, text } } or text) do
    local hl = chunk[3] == block and "DiagnosticError" or chunk[3]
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
        table.insert(lines[#lines], { part, hl ~= 0 and hl or nil })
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
  island.leave(name)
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
  api.nvim__redraw({ flush = true, tabline = true })
  show_cursor()
end

local function close_with_q(name, buf)
  vim.keymap.set("n", "q", function()
    hide(name)
  end, { buffer = buf, nowait = true, desc = "Close" })
end

--- Window bar of a list: its name and how to leave it.
local function header(title)
  return ("  %%#WeldAccent#\u{25cf} %%#Bold#%s%%=%%#WeldMuted#q %%#WeldFaint#close  "):format(title)
end

local TITLES = { output = "Output", messages = "Messages", history = "Message history" }

local function show_split(name, lines, enter)
  local old = not enter and view_win(name) and views[name].lines
  if old then -- another long message while the split is open goes below the first
    lines = vim.list_extend(vim.list_slice(old), lines)
  end
  local view = show(name, lines, {
    split = "below",
    win = -1,
    height = math.max(1, math.floor(vim.o.lines * 0.2)) + 1,
  }, {
    enter = enter,
    wo = {
      wrap = true,
      list = false,
      spell = false,
      number = false,
      relativenumber = false,
      signcolumn = "no",
      colorcolumn = "",
      statuscolumn = "    ",
      winbar = header(TITLES[name]),
      winhighlight = "WinBar:Normal,WinBarNC:Normal",
    },
  })
  close_with_q(name, view.buf)
  api.nvim_win_set_cursor(view.win, { 1, 0 })
end

local function panel_highlight(tone)
  return ("Normal:%s,FloatBorder:WeldOutline,WinBar:%s,WinBarNC:%s"):format(tone, tone, tone)
end

local function show_popup(lines)
  hide("popup")
  local width = math.min(math.max(width_of(lines), 40), 112, vim.o.columns - 10)
  local height = 2 -- the header and a blank row
  for _, line in ipairs(lines) do
    height = height + math.max(1, math.ceil(width_of({ line }) / width))
  end
  height = math.min(height, 22, vim.o.lines - 3)
  local config, tone = island.panel(width + 6, height, math.floor((vim.o.lines - height - 2) / 2))
  local view = show("popup", lines, config, {
    enter = true,
    wo = {
      wrap = true,
      statuscolumn = "    ",
      winbar = header("Messages"),
      winhighlight = panel_highlight(tone),
    },
  })
  -- the blank row under the header
  api.nvim_buf_set_extmark(view.buf, NS, 0, 0, { virt_lines = { {} }, virt_lines_above = true })
  api.nvim_win_call(view.win, function()
    fn.winrestview({ topline = 1, topfill = 1 })
  end)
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
      table.insert(line, { (#line > 0 and " " or "") .. value, hl })
    end
  end
  local done = progress.kind == "end"
  add(done and "✓" or SPINNER[math.floor(now() / 80) % #SPINNER + 1], "WeldAccent")
  add(progress.title)
  add(not done and progress.message, "WeldMuted")
  add(not done and type(progress.percentage) == "number" and progress.percentage .. "%", "WeldMuted")
  add(progress.client, "WeldMuted")
  return line
end

local mini_edge ---@type integer? right column used by the visible mini window

local function mini_right(row)
  local right = round.right(row)
  return right == vim.o.columns and math.max(1, right - 1) or right
end

local function mini_draw()
  local notices = {} -- each one's lines, newest first
  for i = #mini, 1, -1 do
    local item = mini[i]
    notices[#notices + 1] = item.progress and { progress_line(item.progress) } or item.message.lines
  end
  if #notices == 0 then
    mini_edge = nil
    return hide("mini")
  end
  local width = 0
  for _, notice in ipairs(notices) do
    width = math.max(width, width_of(notice) + 4)
  end
  local lines = {}
  for _, notice in ipairs(notices) do
    local bubbles = {}
    for _, line in ipairs(notice) do
      local used = fn.strdisplaywidth(line_text(line))
      local chunks = { { " ", "WeldPanel" } }
      for _, chunk in ipairs(line) do
        chunks[#chunks + 1] = { chunk[1], { "WeldPanel", chunk[2] } }
      end
      chunks[#chunks + 1] = { " ", "WeldPanel" }
      local pad = { (" "):rep(width - used - 4) }
      local rows = #notice == 1 and round.bubble(chunks, used + 2, used + 4)
      if rows then
        for _, row in ipairs(rows) do
          bubbles[#bubbles + 1] = vim.list_extend({ pad }, row)
        end
      else -- a pill: several lines, or no images
        local pill = vim.list_extend({ pad, { round.LEFT, "WeldPanelEdge" } }, chunks)
        pill[#pill + 1] = { round.RIGHT, "WeldPanelEdge" }
        bubbles[#bubbles + 1] = pill
      end
    end
    if #lines > 0 and not round.filled() then
      lines[#lines + 1] = {} -- air between two notices; bubbles bring their own
    end
    vim.list_extend(lines, bubbles)
  end
  local height = math.min(#lines, 12)
  local bottom = vim.o.lines - vim.o.cmdheight - (vim.o.laststatus == 0 and 0 or 1)
  local row = bottom - height
  local right = mini_right(row)
  width = math.min(width, right)
  mini_edge = right
  show("mini", lines, {
    relative = "editor",
    style = "minimal",
    border = "none",
    focusable = false,
    zindex = 60,
    width = width,
    height = height,
    row = row,
    col = right - width,
  }, {
    wo = {
      eventignorewin = "all",
      winblend = 1, -- so the code shows through everything that is not a pill
      winhighlight = "Normal:WeldClear,IncSearch:,CurSearch:,Search:",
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
  elseif not changed and views.mini and views.mini.config then
    local bottom = vim.o.lines - vim.o.cmdheight - (vim.o.laststatus == 0 and 0 or 1)
    local row = bottom - views.mini.config.height
    if row ~= views.mini.config.row or mini_right(row) ~= mini_edge then
      changed = true
    end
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
---@field name string shown at the right
---@field patterns string[]
---@field lang? string
---@field search? boolean at the bottom of the screen
---@field rename? boolean at the cursor
local FORMATS = {
  { name = "Command", patterns = { "^:" }, lang = "vim" },
  { name = "Search", patterns = { "^/" }, lang = "regex", search = true },
  { name = "Search back", patterns = { "^%?" }, lang = "regex", search = true },
  { name = "Shell", patterns = { "^:%s*!" }, lang = "bash" },
  { name = "Lua", patterns = { "^:%s*lua%s+", "^:%s*lua%s*=%s*", "^:%s*=%s*" }, lang = "lua" },
  { name = "Help", patterns = { "^:%s*he?l?p?%s+" } },
  { name = "Calculator", patterns = { "^=" } },
  { name = "Rename", patterns = { "^:%s*IncRename%s+" }, rename = true },
}

local cmdlines = {} ---@type table<integer, {text: string, pos: integer, firstc: string, prompt: string}>
local last_cmdline ---@type table? the one that produced the messages arriving now
local position ---@type integer[]?
local confirm ---@type weld.Message? a question whose choices arrive as a command line

--- The most specific format, and how many bytes of the text its name stands for.
local function format_of(cmdline)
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

local function cmdline_draw()
  local cmdline = cmdlines[math.max(0, unpack(vim.tbl_keys(cmdlines)))]
  if not cmdline then
    cursor, position, vim.g.ui_cmdline_pos = nil, nil, nil
    return hide("cmdline")
  end
  local format, hidden
  local lines, name = { { { island.FIELD, "WeldAccent" } } }, ""
  if cmdline.prompt ~= "" then
    hidden = 0
    local prompt = cmdline.prompt
    if #prompt <= 60 and not prompt:find("\n") then
      prompt = prompt:gsub("%s*:%s*$", "") .. "  "
    end
    to_lines({ { 0, prompt, api.nvim_get_hl_id_by_name("WeldMuted") } }, lines)
    for i = 2, #lines do
      table.insert(lines[i], 1, { (" "):rep(fn.strdisplaywidth(island.FIELD)) })
    end
  else
    format, hidden = format_of(cmdline)
    name = format and format.name or cmdline.firstc
  end
  local start = #line_text(lines[#lines])
  local text = cmdline.text:sub(hidden + 1)
  vim.list_extend(lines[#lines], { { text }, { " " } }) -- a cell for the cursor

  local rename = format and format.rename
  local hint = name == "Command" -- says nothing once there is text
  local width = math.max(rename and 32 or 60, width_of(lines) + island.AIR + (hint and 0 or #name + 2))
  local config, tone
  if #lines > 1 then
    config, tone = island.cover("cmdline", width, math.min(#lines, vim.o.lines - 4))
  elseif rename then
    island.leave("cmdline")
    config, tone = island.field(nil, width)
    local above = fn.screenpos(0, fn.line("."), fn.col(".")).row > 4 -- never over the name, which changes meanwhile, or the island
    config.relative, config.row, config.col = "cursor", above and -3 or 1, -1 - fn.strdisplaywidth(island.FIELD)
  elseif format and format.search then
    island.leave("cmdline")
    config, tone = island.field(nil, width)
    config.row = vim.o.lines - 3
  else
    config, tone = island.field("cmdline", width)
  end
  config.focusable, config.zindex = false, 200
  config._cmdline_offset = fn.strdisplaywidth(line_text(lines[#lines]):sub(1, start)) - hidden
  local view = show("cmdline", lines, config, { wo = { eventignorewin = "all", sidescrolloff = island.SCROLL } })
  api.nvim_set_option_value(
    "winhighlight",
    ("Normal:%s,FloatBorder:WeldOutline,IncSearch:,CurSearch:,Search:"):format(tone),
    { scope = "local", win = view.win }
  )
  if #lines == 1 then
    island.hold(view.buf, NS, config.width)
  end
  if hint and text == "" then
    api.nvim_buf_set_extmark(view.buf, NS, #lines - 1, start, {
      virt_text = { { name, "WeldMuted" } },
      virt_text_pos = "overlay",
    })
  elseif not hint and name ~= "" and width_of(lines) + #name + island.AIR < config.width then
    api.nvim_buf_set_extmark(view.buf, NS, #lines - 1, 0, {
      virt_text = { { name .. (" "):rep(island.AIR), "WeldMuted" } },
      virt_text_pos = "right_align",
    })
  end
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
    position = { screen.row, screen.col - 2 - hidden, 2 }
    vim.g.ui_cmdline_pos = position
  end
  cursor = { win = view.win, row = #lines, col = start + math.max(0, cmdline.pos - hidden) }
  show_cursor()
end

--- "[Y]es", "(N)o": the key in the accent colour, the default one a pill.
local function button(choice, edge)
  local before, open, key, after = choice:match("^(.-)([%[%(])(.-)[%]%)](.*)$")
  if not key then
    return { { " " .. choice .. " " } }
  end
  local default = open == "["
  local function group(name)
    return default and { "WeldPill", name } or name
  end
  return {
    { default and round.LEFT or " ", default and edge or nil },
    { before, group("Bold") },
    { key, { default and "WeldPill" or "Bold", "WeldAccent", "Bold" } },
    { after, group("Bold") },
    { default and round.RIGHT or " ", default and edge or nil },
  }
end

local function confirm_draw(prompt)
  local lines = {}
  for i, line in ipairs(confirm.lines) do
    lines[i] = { { line_text(line) } }
  end
  local choices = confirm.kind == "confirm" and prompt:match("(.*):")
  if not choices then
    if not line_text(lines[#lines]):find("%s$") then
      to_lines(" ", lines)
    end
    to_lines(prompt, lines)
  end
  local texts = #lines[1][1][1] > 0 and #lines or 0
  if texts == 0 then
    lines = {}
  end
  for i, line in ipairs(lines) do
    table.insert(line, 1, i == 1 and { "  \u{25cf} ", "WeldAccent" } or { "    " })
  end
  if choices then
    if texts > 0 then
      lines[#lines + 1] = {}
    end
    local buttons = { { "   " } }
    for _, choice in ipairs(vim.split(choices, ", ", { plain = true })) do
      vim.list_extend(buttons, button(choice, round.filled() and "WeldPillEdge" or "WeldPillEdgeLoose"))
      buttons[#buttons + 1] = { " " }
    end
    lines[#lines + 1] = buttons
  end
  local width = math.min(math.max(width_of(lines) + 2, 36), round.right() - 2)
  local height = 0
  for _, line in ipairs(lines) do
    height = height + math.max(1, math.ceil((width_of({ line }) - 4) / math.max(width - 4, 1)))
  end
  local config, tone = island.cover("confirm", width, math.min(height, vim.o.lines - 4))
  config.focusable, config.zindex = false, 210
  local view = show("confirm", lines, config, {
    wo = {
      eventignorewin = "all",
      wrap = true,
      linebreak = false,
      breakindent = true,
      winhighlight = panel_highlight(tone),
    },
  })
  if texts > 0 then
    api.nvim_buf_set_extmark(view.buf, NS, 0, 0, { end_col = #line_text(lines[1]), hl_group = "Bold" })
  end
  cursor = { win = view.win, row = #lines, col = #line_text(lines[#lines]) - 1 }
  show_cursor()
end

--- Screen {row, col} of the command line's text for a completion menu, with the meaning of blink's
--- `vim.g.ui_cmdline_pos`: 1-based row, and the 0-based column left of the first character. Third, the rows to
--- leave free around that one: the edge of the field and one of air.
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
      virt_text = { { vim.trim(text_of(message.lines)), "WeldMuted" } },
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
  [levels.TRACE] = { "Trace", "WeldFaint" },
  [levels.DEBUG] = { "Debug", "WeldFaint" },
  [levels.INFO] = { "\u{f449} Info", "WeldAccent" },
  [levels.WARN] = { "\u{ea6c} Warn", "DiagnosticWarn" },
  [levels.ERROR] = { "\u{ea87} Error", "DiagnosticError" },
}

local function badge(message)
  local level = BADGES[message.level]
  return level and { { level[1], level[2] }, { "  " } } or {}
end

--- Level, time, origin and command in front of the message.
local function details(message)
  local head = badge(message)
  vim.list_extend(head, {
    { os.date("%X", message.time), "WeldMuted" },
    { "  " },
    { message.event .. (message.kind ~= "" and "." .. message.kind or ""), "WeldFaint" },
    { "  " },
  })
  if message.title then
    vim.list_extend(head, { { message.title, "Bold" }, { "  " } })
  end
  if message.cmdline then
    local cmdline = message.cmdline
    vim.list_extend(head, { { cmdline.prompt .. cmdline.firstc .. cmdline.text, "WeldMuted" }, { "  " } })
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
    highlight = level ~= levels.ERROR and function(buf, ns) -- the sign has the colour already
      highlight(buf, ns, lines)
    end or nil,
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

local function set_status(name, content)
  local text = text_of(to_lines(content))
  status[name] = text ~= "" and text or nil
  schedule_update()
end

function events.msg_showmode(content)
  set_status("mode", content)
end

function events.msg_showcmd(content)
  set_status("command", content)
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

--- Partial command (showcmd) and mode message ("recording @q") for the island.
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
  opts = vim.tbl_extend("keep", opts or {}, { title = title })
  remember({
    event = "notify",
    kind = BADGES[level][1]:match("%a+$"):lower(),
    lines = to_lines(tostring(msg == nil and "" or msg)),
    level = level,
    title = opts.title,
    time = os.time(),
  })
  return require("weld.ui").notify(msg, level, opts)
end

--- Scroll the hover or signature window of the current buffer.
---@return boolean? scrolled
function M.scroll(delta)
  local win = vim.b.lsp_floating_preview
  if not win or not api.nvim_win_is_valid(win) then
    return
  end
  vim.wo[win].scrolloff = 0
  local height = api.nvim_win_text_height(win, {}).all - api.nvim_win_get_height(win) + 1
  vim.schedule(function() -- may be called from an <expr> mapping
    if api.nvim_win_is_valid(win) then
      api.nvim_win_call(win, function()
        local top = math.max(1, math.min(fn.line("w0") + delta, height))
        fn.winrestview({ topline = top, lnum = top })
      end)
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

function M.setup()
  vim.lsp.handlers["window/showMessage"] = on_lsp_message
  vim.notify = M.notify

  local group = api.nvim_create_augroup("WeldNoice", { clear = true })
  local function autocmd(event, callback)
    api.nvim_create_autocmd(event, { group = group, callback = callback })
  end
  api.nvim_create_autocmd("User", {
    group = group,
    pattern = "WeldRound",
    callback = function() -- other images for the corners
      local win = view_win("popup")
      if win then
        local border, tone = round.border(api.nvim_win_get_width(win))
        api.nvim_win_set_config(win, border)
        api.nvim_set_option_value("winhighlight", panel_highlight(tone), { scope = "local", win = win })
      end
    end,
  })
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
