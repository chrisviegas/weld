-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): win.lua
local api = vim.api
local U = require("weld.picker.util")

local M = {}
M.__index = M

local SCROLL_UP, SCROLL_DOWN = U.keycode("<c-y>"), U.keycode("<c-e>")

-- stylua: ignore
local minimal = {
  cursorcolumn = false, cursorline = false, cursorlineopt = "both", colorcolumn = "",
  fillchars = "eob: ,lastline:…", foldcolumn = "0", list = false, listchars = "extends:…,tab:  ",
  number = false, relativenumber = false, signcolumn = "no", spell = false, winbar = "",
  statuscolumn = "", wrap = false, sidescrolloff = 0,
}

local split_commands = {
  top = "topleft",
  right = "vertical botright",
  bottom = "botright",
  left = "vertical topleft",
}

local borders = {
  left = { "", "", "", "", "", "", "", "│" },
  right = { "", "", "", "│", "", "", "", "" },
  top = { "", "─", "", "", "", "", "", "" },
  bottom = { "", "", "", "", "", "─", "", "" },
  top_bottom = { "", "─", "", "", "", "─", "", "" },
  hpad = { "", "", "", " ", "", "", "", " " },
}

local id = 0
local event_stack = {}

local function is_transparent()
  return not api.nvim_get_hl(0, { name = "Normal", link = false }).bg
end

-- Windows open lazily: `show()` creates the buffer and the window from `opts`.
function M.new(opts)
  local self = setmetatable({}, M)
  id = id + 1
  self.id = id
  opts = U.merge({
    position = "float",
    title_pos = "center",
    zindex = 50,
    bo = {},
    keys = {},
    wo = vim.deepcopy(opts.minimal and minimal or {}),
  }, opts)
  self.opts = opts
  self.meta = {}
  self.keys = {}
  self.events = {}
  for key, spec in pairs(opts.keys) do
    if spec then
      if type(spec) ~= "table" then
        spec = { key, spec }
      elseif not spec[2] then
        spec = vim.deepcopy(spec)
        spec[1], spec[2] = key, spec[1]
      end
      table.insert(self.keys, spec)
    end
  end
  -- last defined mapping is found first, so for `nowait` to work,
  -- we need to sort in reverse order
  table.sort(self.keys, function(a, b)
    return a[1] > b[1]
  end)

  self:on("WinClosed", self.on_close, { win = true })
  self:on("VimResized", function()
    if self.opts.resize ~= false then
      self:update()
    end
  end)
  return self
end

-- Actions run in order until one returns something; unknown names are returned as keys.
function M:action(actions)
  actions = type(actions) == "table" and actions or { actions }
  local desc = {}
  for a, name in ipairs(actions) do
    local action = type(name) == "string" and self.opts.actions and self.opts.actions[name]
    desc[a] = action and action.desc or type(name) == "string" and name:gsub("_", " ") or nil
  end
  return function()
    for _, name in ipairs(actions) do
      local action = type(name) == "table" and name or self.opts.actions and self.opts.actions[name]
      if not action then
        return name
      end
      local ret = action.action(self)
      if ret then
        return type(ret) == "string" and ret or nil
      end
    end
  end, table.concat(desc, ", ")
end

function M:map()
  if not self:buf_valid() then
    return
  end
  for _, spec in ipairs(self.keys) do
    local rhs, desc = self:action(spec[2])
    vim.keymap.set(spec.mode or "n", spec[1], rhs, {
      buffer = self.buf,
      nowait = true,
      expr = spec.expr,
      desc = spec.desc or desc,
    })
  end
end

function M:redraw()
  api.nvim__redraw({ win = self.win, valid = false, flush = true, cursor = false })
end

function M:line()
  return self:buf_valid() and api.nvim_buf_get_lines(self.buf, 0, 1, false)[1] or ""
end

function M:text()
  return table.concat(api.nvim_buf_get_lines(self.buf, 0, -1, false), "\n")
end

function M:execute(actions)
  return self:action(actions)()
end

function M:toggle_help()
  local col_width, key_width = 30, 10
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local buf = api.nvim_win_get_buf(win)
    if vim.bo[buf].filetype == "weld_picker_help" then
      api.nvim_win_close(win, true)
      return
    end
  end
  local ns = api.nvim_create_namespace("weld.picker.help")
  require("weld.hl").set("Snacks", {
    Normal = "NormalFloat",
    NormalNC = "NormalFloat",
    WinKey = "Keyword",
    WinKeySep = "NonText",
    WinKeyDesc = "Function",
  })
  local win = M.new({
    minimal = true,
    border = "top",
    row = -1,
    width = 0,
    height = 0.3,
    focusable = false,
    zindex = self.opts.zindex + 1,
    bo = { filetype = "weld_picker_help" },
    wo = { winhighlight = "Normal:SnacksNormal,NormalNC:SnacksNormalNC" },
  })
  self:on("WinClosed", function()
    win:close()
  end, { win = true })
  self:on("BufLeave", function()
    win:close()
  end, { buf = true })
  local dim = win:dim()

  -- NOTE: we use the actual buffer keymaps instead of self.keys,
  -- since we want to show all keymaps, not just the ones we've defined on the window
  local keys = {}
  vim.list_extend(keys, api.nvim_buf_get_keymap(self.buf, "n"))
  vim.list_extend(keys, api.nvim_buf_get_keymap(self.buf, "i"))
  table.sort(keys, function(a, b)
    return (a.desc or a.lhs or "") < (b.desc or b.lhs or "")
  end)

  local done = {}
  keys = vim.tbl_filter(function(keymap)
    local key = U.normkey(keymap.lhs or "")
    if done[key] or (keymap.desc and keymap.desc:find("which%-key")) then
      return false
    end
    done[key] = true
    return true
  end, keys)

  local cols = math.floor((dim.width - 1) / col_width)
  local rows = math.ceil(#keys / cols)
  win.opts.height = rows
  local help = {}
  local row, col = 0, 1

  local function trunc(str, len, align)
    local w = api.nvim_strwidth(str)
    if w > len then
      return vim.fn.strcharpart(str, 0, len - 1) .. "…"
    end
    return align == "right" and (string.rep(" ", len - w) .. str) or (str .. string.rep(" ", len - w))
  end

  for _, keymap in ipairs(keys) do
    local key = U.normkey(keymap.lhs or "")
    row = row + 1
    if row > rows then
      row, col = 1, col + 1
    end
    help[row] = help[row] or {}
    vim.list_extend(help[row], {
      { trunc(key, key_width, "right"), "SnacksWinKey" },
      { " " },
      { "➜", "SnacksWinKeySep" },
      { " " },
      { trunc(keymap.desc or "", col_width - key_width - 3), "SnacksWinKeyDesc" },
    })
  end
  win:show()
  for l, line in ipairs(help) do
    api.nvim_buf_set_lines(win.buf, l - 1, l, false, { "" })
    api.nvim_buf_set_extmark(win.buf, ns, l - 1, 0, {
      virt_text = line,
      virt_text_pos = "overlay",
    })
  end
end

function M:on(event, cb, opts)
  opts = opts or {}
  opts.callback = cb
  table.insert(self.events, vim.tbl_extend("keep", { event = event }, opts))
  if self:valid() then
    self:_on(event, opts)
  end
end

function M:_on(event, opts)
  local event_opts = {}
  local skip = { "buf", "win", "event" }
  for k, v in pairs(opts) do
    if not vim.tbl_contains(skip, k) then
      event_opts[k] = v
    end
  end
  event_opts.group = event_opts.group or self.augroup
  event_opts.callback = function(ev)
    table.insert(event_stack, ev.event)
    local ok, err = pcall(opts.callback, self, ev)
    table.remove(event_stack)
    return not ok and error(err) or err
  end
  if event_opts.pattern or event_opts.buffer then
    -- don't alter the pattern or buffer
  elseif opts.win then
    event_opts.pattern = self.win .. ""
  elseif opts.buf then
    event_opts.buffer = self.buf
  end
  api.nvim_create_autocmd(event, event_opts)
end

function M:focus()
  if self:valid() then
    api.nvim_set_current_win(self.win)
  end
end

function M:scroll(up)
  api.nvim_win_call(self.win, function()
    vim.cmd(("normal! %d%s"):format(vim.wo[self.win].scroll, up and SCROLL_UP or SCROLL_DOWN))
  end)
end

function M:update()
  if self:valid() then
    self:bo()
    U.wo(self.win, self.opts.wo)
    if self:is_floating() then
      local opts = self:win_opts()
      opts.noautocmd = nil
      api.nvim_win_set_config(self.win, opts)
    end
  end
end

function M:on_current_tab()
  return self:win_valid() and api.nvim_get_current_tabpage() == api.nvim_win_get_tabpage(self.win)
end

function M:fixbuf()
  -- window closes, so delete the autocmd
  if not self:win_valid() then
    return true
  end

  if not self:buf_valid() then
    return
  end

  if not self:on_current_tab() then
    return
  end

  local buf = api.nvim_win_get_buf(self.win)

  -- same buffer
  if buf == self.buf then
    return
  end

  -- another buffer was opened in this window
  -- find another window to swap with
  local main
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local win_buf = api.nvim_win_get_buf(win)
    local is_float = api.nvim_win_get_config(win).zindex ~= nil
    if win ~= self.win and not is_float then
      if vim.bo[win_buf].buftype == "" then
        main = win
        break
      end
    end
  end

  if main then
    api.nvim_win_set_buf(self.win, self.buf)
    api.nvim_win_set_buf(main, buf)
    api.nvim_set_current_win(main)
    vim.cmd.stopinsert()
  else
    -- no main window found, so close this window
    api.nvim_win_set_buf(self.win, self.buf)
    vim.schedule(function()
      vim.cmd.stopinsert()
      vim.cmd("sbuffer " .. buf)
      if self.win and api.nvim_win_is_valid(self.win) then
        api.nvim_win_close(self.win, true)
      end
    end)
  end
end

function M:set_buf(buf)
  assert(self:valid(), "Window is not valid")
  self.buf = buf
  api.nvim_win_set_buf(self.win, buf)
  U.wo(self.win, self.opts.wo)
end

function M:on_close()
  -- close the backdrop
  if self.backdrop then
    self.backdrop:close()
    self.backdrop = nil
  end
  if self.closed then
    return
  end
  self.closed = true
  -- Go back to the previous window when closing,
  -- and it's the current window
  if api.nvim_get_current_win() == self.win then
    pcall(vim.cmd.wincmd, "p")
  end
end

function M:is_floating()
  return self:valid() and api.nvim_win_get_config(self.win).zindex ~= nil
end

function M:parent_size()
  if self.opts.relative == "win" and api.nvim_win_is_valid(self.opts.win) then
    return {
      height = api.nvim_win_get_height(self.opts.win),
      width = api.nvim_win_get_width(self.opts.win),
    }
  end
  return {
    height = vim.o.lines,
    width = vim.o.columns,
  }
end

function M:has_border()
  return self:border() ~= nil
end

-- Calculate the size of the border
function M:border_size()
  -- Eight characters, clockwise from the top-left corner.
  local border = self:border() or { "" }
  border = type(border) == "string" and borders[border] or border
  border = type(border) == "string" and { "x" } or border
  border = vim.deepcopy(border)
  while #border < 8 do
    vim.list_extend(border, border)
  end
  -- remove border hl groups
  border = vim.tbl_map(function(b)
    return type(b) == "table" and b[1] or b
  end, border)
  local function size(from, to)
    for i = from, to do
      if border[i] ~= "" then
        return 1
      end
    end
    return 0
  end
  return {
    top = size(1, 3),
    right = size(3, 5),
    bottom = size(5, 7),
    left = math.max(size(7, 8), size(1, 1)),
  }
end

function M:buf_valid()
  return self.buf and api.nvim_buf_is_valid(self.buf)
end

function M:win_valid()
  return self.win and api.nvim_win_is_valid(self.win)
end

function M:valid()
  return self:win_valid() and self:buf_valid() and api.nvim_win_get_buf(self.win) == self.buf
end

function M:dim(parent)
  parent = parent or self:parent_size()
  local ret = {
    height = 0,
    width = 0,
    col = 0,
    row = 0,
    border = self:has_border(),
  }

  local function size(s, ps, border_offset)
    s = s or 0
    if s == 0 then -- full size
      return ps - border_offset
    elseif s < 1 then -- relative size
      return math.floor(ps * s) - border_offset
    end
    return s
  end

  local function pos(p, s, ps, border_from, border_to)
    if not p then -- center
      return math.floor((ps - s) / 2) - border_from
    end
    if p < 0 then -- negative position
      return ps - s + p - border_from - border_to
    elseif p < 1 and p > 0 then -- relative position
      return math.floor(ps * p) + border_from
    end
    return p
  end

  local border = self:border_size()

  ret.height = size(self.opts.height, parent.height, border.top + border.bottom)
  ret.height = math.max(ret.height, self.opts.min_height or 0, 1)
  ret.height = math.min(ret.height, self.opts.max_height or ret.height, parent.height)
  ret.height = math.max(ret.height, 1)

  ret.width = size(self.opts.width, parent.width, border.left + border.right)
  ret.width = math.max(ret.width, self.opts.min_width or 0, 1)
  ret.width = math.min(ret.width, self.opts.max_width or ret.width, parent.width)
  ret.width = math.max(ret.width, 1)

  ret.row = pos(self.opts.row, ret.height, parent.height, border.top, border.bottom)
  ret.col = pos(self.opts.col, ret.width, parent.width, border.left, border.right)

  return ret
end

function M:close()
  local win = self.win
  local bufs = { self.scratch_buf }
  self:on_close()
  self.win, self.buf, self.scratch_buf = nil, nil, nil

  local function close()
    if win and api.nvim_win_is_valid(win) then
      local ok, err = pcall(api.nvim_win_close, win, true)
      if not ok and err and err:find("E444") then
        -- last window, so create a split and close it again
        vim.cmd("silent! vsplit")
        pcall(api.nvim_win_close, win, true)
      elseif not ok then
        error(err)
      end
    end
    for _, buf in pairs(bufs) do
      if api.nvim_buf_is_valid(buf) then
        api.nvim_buf_delete(buf, { force = true })
      end
    end
    if self.augroup then
      pcall(api.nvim_del_augroup_by_id, self.augroup)
      self.augroup = nil
    end
  end

  -- WinClosed is not recursive and the command window (E11) and text lock (E565) refuse to close.
  local retries = 0
  local function try_close()
    local ok, err = pcall(close)
    if not ok and retries < 100 then
      retries = retries + 1
      vim.defer_fn(try_close, 50)
    elseif not ok then
      U.error("Failed to close window: " .. err)
    end
  end
  if vim.tbl_contains(event_stack, "WinClosed") or not pcall(close) then
    vim.schedule(try_close)
  end
end

function M:destroy()
  pcall(self.close, self)
  self.events = {}
  self.keys = {}
end

function M:set_title(title)
  if not self:has_border() then
    return
  end
  title = #title == 0 and "" or title
  if vim.deep_equal(self.opts.title, title) then
    return
  end
  self.opts.title = title
  if not self:valid() then
    return
  end
  -- Don't try to update if the relative window is invalid.
  -- It will be fixed once a full update is done.
  local relative_win = api.nvim_win_get_config(self.win).win
  if relative_win and not api.nvim_win_is_valid(relative_win) then
    return
  end
  api.nvim_win_set_config(self.win, { title = title, title_pos = self.opts.title_pos })
end

function M:scratch()
  if self.buf == self.scratch_buf and self:buf_valid() then
    return
  end
  self.buf = api.nvim_create_buf(false, true)
  vim.bo[self.buf].swapfile = false
  self.scratch_buf = self.buf
  if self.opts.scratch_ft then
    vim.bo[self.buf].filetype = self.opts.scratch_ft
    vim.bo[self.buf].syntax = ""
  end
  if self:win_valid() then
    api.nvim_win_set_buf(self.win, self.buf)
  end
end

function M:open_win()
  local opts = self:win_opts()
  if self.opts.position == "float" then
    self.win = api.nvim_open_win(self.buf, false, opts)
    return
  end
  local vertical = self.opts.position == "left" or self.opts.position == "right"
  self.opts.wo.winfixheight, self.opts.wo.winfixwidth = not vertical, vertical
  local cmd = ("silent noswapfile %s sbuffer %d | %sresize %d"):format(
    split_commands[self.opts.position],
    self.buf,
    vertical and "vertical " or "",
    vertical and opts.width or opts.height
  )
  api.nvim_win_call(0, function()
    vim.cmd(cmd)
    self.win = api.nvim_get_current_win()
  end)
end

function M:show()
  if self:valid() then
    return self:update()
  end
  if not self.opts.drawn then
    return self:_show()
  end
  -- borders and the backdrop: no text in them, so nobody has to hear about the window
  local ei = vim.o.eventignore
  vim.o.eventignore = "all"
  local ok, err = pcall(self._show, self)
  vim.o.eventignore = ei
  assert(ok, err)
end

function M:_show()
  self.augroup = api.nvim_create_augroup("weld_picker_win_" .. self.id, { clear = true })
  if not self:buf_valid() then
    self:scratch()
  end

  -- keep treesitter and syntax from attaching on FileType
  vim.b[self.buf].ts_highlight = true
  self:bo()
  vim.b[self.buf].ts_highlight = nil

  if self.opts.on_buf then
    self.opts.on_buf(self)
  end
  self:open_win()
  self.closed = false
  for k, v in pairs(self.opts.w or {}) do
    vim.w[self.win][k] = v
  end
  if is_transparent() then
    self.opts.wo.winblend = 0
  end
  U.wo(self.win, self.opts.wo)
  if self.opts.on_win then
    self.opts.on_win(self)
  end
  if self.opts.ft then
    local lang = vim.treesitter.language.get_lang(self.opts.ft)
    if not (lang and pcall(vim.treesitter.start, self.buf, lang)) then
      vim.bo[self.buf].syntax = self.opts.ft
    end
  end
  for _, event in ipairs(self.events) do
    self:_on(event.event, event)
  end

  -- swap buffers when opening a new buffer in the same window
  api.nvim_create_autocmd("BufWinEnter", {
    group = self.augroup,
    nested = true,
    callback = function()
      return self:fixbuf()
    end,
  })
  self:map()
  self:open_backdrop()
end

function M:bo()
  for k, v in pairs(self.opts.bo) do
    api.nvim_set_option_value(k, v, { buf = self.buf })
  end
end

function M:open_backdrop()
  if not self.opts.backdrop or is_transparent() or not vim.o.termguicolors or not self:is_floating() then
    return
  end
  api.nvim_set_hl(0, "SnacksBackdrop_000000", { bg = "#000000" })
  self.backdrop = M.new({
    relative = "editor",
    height = 0,
    width = 0,
    row = 0,
    col = 0,
    minimal = true,
    focusable = false,
    drawn = true,
    zindex = self.opts.zindex - 1,
    wo = { winhighlight = "Normal:SnacksBackdrop_000000", winblend = 60 },
    bo = { buftype = "nofile", filetype = "weld_picker_backdrop" },
  })
  self.backdrop:show()
end

function M:win_opts()
  local opts = {}
  for _, k in ipairs({ "focusable", "mouse", "noautocmd", "relative", "title", "title_pos", "win", "zindex" }) do
    opts[k] = self.opts[k]
  end
  opts.relative = opts.relative or "editor"
  local border = self:border()
  opts.border = border and (borders[border] or border) or "none"
  if not (border and opts.title) then
    opts.title, opts.title_pos = nil, nil
  end
  local dim = self:dim()
  opts.height, opts.width, opts.row, opts.col = dim.height, dim.width, dim.row, dim.col
  return opts
end

function M:border()
  local border = self.opts.border
  if border == true then
    border = vim.o.winborder
    border = border:find(",") and vim.split(border, ",") or border
    return border ~= "" and border ~= "none" and border or "rounded"
  end
  return border and border ~= "" and border ~= "none" and border or nil
end

return M
