-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/core/{picker,finder,main,actions}.lua and picker/resume.lua
local api, uv = vim.api, vim.uv
local U = require("weld.picker.util")
local C = require("weld.picker.config")
local H = require("weld.picker.highlight")
local store = require("weld.picker.store")
local bridge = require("weld.bridge")
local native = require("weld.native").load()

local M = {}

local MATCH_NOW = 20000 -- rank on the main loop up to this many items, on a worker above it
local PUSH = 4000 -- items per call into Rust, which can hold about 8000 Lua strings at a time
local BUDGET_NS = 5e6 -- finder time per main loop tick

--- Run: one execution of the finder. The corpus lives in Rust; Lua items are only built when shown.

local Run = {}
Run.__index = Run

local function new_run()
  return setmetatable({ corpus = native.picker_corpus(), items = {}, pending = {}, procs = {}, fields = {} }, Run)
end

function Run:count()
  return self.corpus:count()
end

function Run:total()
  return self.corpus:total()
end

function Run:item(idx)
  local item = self.items[idx]
  if not item and self.make then
    item = self.make(self.corpus:get(idx))
    item.idx = idx
    self.items[idx] = item
  end
  return item
end

function Run:at(rank)
  local idx = self.corpus:at(rank)
  return idx and self:item(idx)
end

function Run:abort()
  self.aborted = true
  self.running = false
  if self.job then
    bridge.cancel(self.job)
  end
  if self.matching then
    bridge.cancel(self.matching)
    self.matching = nil
  end
  for proc in pairs(self.procs) do
    proc:kill("sigterm")
  end
end

-- Hand the collected items over to the corpus.
function Run:flush()
  if #self.pending == 0 then
    return
  end
  local pending = self.pending
  self.pending = {}
  for from = 1, #pending, PUSH do
    local texts, files, adds = {}, {}, {}
    for i = from, math.min(from + PUSH - 1, #pending) do
      local item, at = pending[i], i - from + 1
      self.items[#self.items + 1] = item
      item.idx = #self.items
      texts[at], files[at], adds[at] = item.text, item.file ~= nil, item.score_add or 0
    end
    self.corpus:push(texts, files, adds)
  end
end

-- Values for `field:pattern` terms. Native corpora only know `file`, which needs no copy.
function Run:set_fields(names)
  for _, name in ipairs(self.make and {} or names) do
    if self.fields[name] == #self.items then
      return
    end
    self.fields[name] = #self.items
    local values = {}
    for i, item in ipairs(self.items) do
      local v = item[name]
      values[i] = (type(v) == "string" or type(v) == "number") and tostring(v) or false
    end
    self.corpus:set_field(name, values)
  end
end

--- Ctx: what a finder sees. Finders that return a function run as a coroutine on the main loop.

local Ctx = {}
Ctx.__index = Ctx

function Ctx:cwd()
  return self.filter.cwd
end

function Ctx:git_root()
  return U.git_root(self:cwd()) or self:cwd()
end

-- Suspend the finder until `start(resume)` calls `resume`.
function Ctx:await(start)
  local done, waiting = false, false
  start(vim.schedule_wrap(function()
    if done then
      return
    end
    done = true
    if waiting then
      self.step()
    end
  end))
  while not done do
    waiting = true
    coroutine.yield()
  end
end

-- Stream the output of a command as items. `transform(item)` may return false to skip one.
function Ctx:proc(spec)
  return function(cb)
    local cmd = vim.list_extend({ spec.cmd }, spec.args or {})
    local chunks, res, waiting = {}, nil, false
    local wake = vim.schedule_wrap(function()
      if waiting then
        waiting = false
        self.step()
      end
    end)
    local ok, proc = pcall(vim.system, cmd, {
      cwd = spec.cwd,
      env = spec.env,
      stdout = function(_, data)
        chunks[#chunks + 1] = data
        wake()
      end,
    }, function(r)
      res = r
      wake()
    end)
    if not ok then
      return U.error(("Failed to run `%s`: %s"):format(spec.cmd, proc))
    end
    self.run.procs[proc] = true

    local function emit(line)
      local item = { text = line:gsub("\r$", "") }
      if not (spec.transform and spec.transform(item) == false) then
        cb(item)
      end
    end
    local sep, rest = spec.sep or "\n", ""
    while true do
      local data = rest .. table.concat(chunks)
      chunks = {}
      local from = 1
      while true do
        local nl = data:find(sep, from, true)
        if not nl then
          break
        end
        emit(data:sub(from, nl - 1))
        from = nl + 1
      end
      rest = data:sub(from)
      if #chunks == 0 then
        if res then
          break
        end
        waiting = true
        coroutine.yield()
      end
    end
    if rest ~= "" then
      emit(rest)
    end
    self.run.procs[proc] = nil
    if res.code ~= 0 and spec.notify ~= false then
      U.error(("Command failed:\n- cmd: `%s`\n%s"):format(table.concat(cmd, " "), vim.trim(res.stderr or "")))
    end
  end
end

--- Picker

local Picker = {}

function Picker:__index(key)
  if key == "main" then
    if not (self._main and api.nvim_win_is_valid(self._main)) then
      self._main = self:find_main()
    end
    return self._main
  end
  return Picker[key]
end

function Picker:__newindex(key, value)
  rawset(self, key == "main" and "_main" or key, value)
end

local active = {}
local resume = {}

-- The open picker of a source on the current tab.
function M.get(source)
  for picker in pairs(active) do
    if picker.opts.source == source and picker.layout.root:on_current_tab() then
      return picker
    end
  end
end

-- Open a picker. Opening a source that is already open closes it.
function M.open(opts)
  local current = opts.source and M.get(opts.source)
  if current then
    current:close()
    return
  end
  local self = setmetatable({}, Picker)
  self.init_opts = opts
  self.opts = C.get(opts)
  self.history = store.history(self.opts.source or "custom")
  self.visual = U.visual()
  self.start_time = uv.hrtime()
  self.main = self:find_main()
  self.title = self.opts.title or U.title(self.opts.source or "search")
  self.format = C.format(self.opts)
  self.previewer = C.preview(self.opts)
  self.finder = C.finder(self.opts)
  self.run = new_run()
  self.view = self.run

  local actions = setmetatable({}, {
    __index = function(t, name)
      local action = self:resolve_action(name)
      t[name] = action and {
        desc = action.desc,
        action = function()
          return action.action(self, self:current(), action)
        end,
      } or false
      return rawget(t, name)
    end,
  })
  for _, win in pairs(self.opts.win) do
    win.actions = actions
  end

  active[self] = true
  self.resolved_layout = C.layout(self.opts)
  self.list = require("weld.picker.list").new(self)
  self.input = require("weld.picker.input").new(self)
  self.preview = require("weld.picker.previewer").new(self)
  self:init_layout(self.resolved_layout)
  self.throttled_preview = U.throttle(function()
    self:_show_preview()
  end, 60)
  self:find()
  return self
end

-- An action is a function, a name, a table with `action`, or a list of those.
function Picker:resolve_action(action, name, seen)
  seen = seen or {}
  if type(action) == "string" then
    if seen[action] then -- `confirm` wrapping the default confirm
      action = "jump"
    end
    seen[action] = true
    local spec = (self.opts.actions or {})[action] or C.action(action)
    return spec and self:resolve_action(spec, action, seen)
  elseif type(action) == "function" then
    return { action = action, desc = name }
  elseif vim.islist(action) then
    local list = vim.tbl_map(function(a)
      return self:resolve_action(a, nil, seen)
    end, action)
    return {
      desc = table.concat(
        vim.tbl_map(function(a)
          return a.desc or "unknown"
        end, list),
        ", "
      ),
      action = function(p, item)
        for _, a in ipairs(list) do
          a.action(p, item, a)
        end
      end,
    }
  end
  local ret = vim.tbl_extend("keep", {}, action)
  ret.desc = ret.desc or name
  if type(action.action) ~= "function" then
    ret.action = self:resolve_action(action.action, nil, seen).action
  end
  return ret
end

-- The window to open things in: the current one, or the last used window with a file.
function Picker:find_main()
  local current = api.nvim_get_current_win()
  if self.opts.main and self.opts.main.current then
    return current
  end
  local all = api.nvim_tabpage_list_wins(0)
  local function lastused(win)
    return vim.fn.getbufinfo(api.nvim_win_get_buf(win))[1].lastused
  end
  table.sort(all, function(a, b)
    return lastused(a) > lastused(b)
  end)
  local non_float
  for _, win in ipairs(vim.list_extend({ current, vim.fn.win_getid(vim.fn.winnr("#")) }, all)) do
    if win ~= 0 and api.nvim_win_is_valid(win) and not U.is_float(win) and not vim.w[win].weld_picker_layout then
      if vim.bo[api.nvim_win_get_buf(win)].buftype == "" then
        return win
      end
      non_float = win
    end
  end
  return non_float or current
end

function Picker:is_focused()
  return self:current_win() ~= nil
end

function Picker:current_win()
  local current = api.nvim_get_current_win()
  for name, win in pairs(self.layout and self.layout.wins or {}) do
    if win.win == current then
      return name
    end
  end
end

-- Run the callback in normal mode.
function Picker:norm(cb)
  if vim.fn.mode():sub(1, 1) == "i" then
    vim.cmd.stopinsert()
    vim.schedule(cb)
    return
  end
  cb()
end

function Picker:init_layout(layout)
  self.resolved_layout = vim.deepcopy(layout)
  layout = vim.deepcopy(layout) -- the windows change their copy
  self.preview:update(self)
  if self.preview.main then
    layout.layout.backdrop = false
  end
  H.winhl("SnacksPicker") -- the groups that the ones of each window link to
  require("weld.hl").set("Snacks", { Title = "FloatTitle", Footer = "FloatFooter" })
  self.layout = require("weld.picker.layout").new({
    layout = layout.layout,
    fullscreen = layout.fullscreen,
    hidden = layout.hidden,
    -- snacks puts its default window style over the box groups, so the title and footer are the general ones
    box_wo = { winhighlight = H.winhl("SnacksPickerBox") .. ",FloatTitle:SnacksTitle,FloatFooter:SnacksFooter" },
    wins = { input = self.input.win, list = self.list.win, preview = self.preview.win },
    on_close = function()
      self:close()
    end,
    on_update_pre = function()
      self:update_titles()
    end,
    on_update = function()
      self.preview:refresh(self)
      self.input:update()
      self.list:update({ force = true })
      self:update_titles()
    end,
  })
  self:attach()
end

function Picker:attach()
  local root = self.layout.root
  -- Another preset may fit the new size
  root:on("VimResized", function()
    vim.schedule(function()
      if not self.closed then
        self:set_layout(C.layout(self.opts))
      end
    end)
  end)

  -- close if we enter a window that is not part of the picker
  local preview = false
  root:on("WinEnter", function()
    if self.closed or vim.v.vim_did_enter == 0 or U.is_float() then
      return
    end
    if self:is_focused() then
      if preview then -- re-open preview when needed
        self:toggle("preview", { enable = true })
        preview = false
      end
      return
    end
    -- close main preview when auto_close is disabled
    if self.opts.auto_close == false then
      if self.preview.main and self.preview.win:valid() then
        self:toggle("preview", { enable = false })
        preview = true
      end
      return
    end
    vim.schedule(function()
      self:close()
    end)
  end)

  for _, win in pairs(self.layout.box_wins) do -- reached with the mouse
    if win ~= root or not self.layout.split then
      win:on("WinEnter", function()
        self:focus()
      end, { buf = true, nested = true })
    end
  end
  if not self.layout.split then
    return
  end
  -- prevent entering the root window of split layouts
  local left_picker = true
  local last_win
  root:on("WinLeave", function()
    left_picker = self:is_focused()
  end)
  root:on("WinEnter", function()
    if self:is_focused() then
      last_win = api.nvim_get_current_win()
    end
  end)
  root:on("WinEnter", function()
    if left_picker then
      vim.cmd("wincmd " .. ({ left = "l", right = "h", top = "j", bottom = "k" })[root.opts.position])
    elseif last_win and api.nvim_win_is_valid(last_win) then
      api.nvim_set_current_win(last_win)
    else
      self:focus()
    end
  end, { buf = true, nested = true })
end

function Picker:set_layout(layout)
  if vim.deep_equal(layout, self.resolved_layout) then
    return
  end
  self.layout.opts.on_close = nil -- prevent closing the picker when changing layout
  self.layout:close({ wins = false })
  self:init_layout(layout)
  self.layout:update()
end

-- Expand `{title} {live} {flags}` and `{preview}` in the window titles.
function Picker:update_titles()
  local data = {
    title = self.title,
    live = self.opts.live and self.opts.icons.ui.live or "",
    preview = vim.trim(self.preview.title or ""),
    flags = "",
  }
  local toggles = {}
  for _, toggle in ipairs(C.toggles) do
    if self.opts[toggle.name] == toggle.value then
      toggles[#toggles + 1] = { " " .. toggle.icon .. " ", "SnacksPickerToggle" }
      toggles[#toggles + 1] = { " ", "FloatTitle" }
    end
  end
  local wins = vim.list_extend(vim.tbl_values(self.layout.wins), vim.tbl_values(self.layout.box_wins))
  for _, win in ipairs(wins) do
    if win.opts.title then
      local tpl = win.meta.title_tpl or win.opts.title
      win.meta.title_tpl = tpl
      local text = vim.trim(U.tpl(tpl, data)):gsub("([%w%p])%s+", "%1 ")
      local ret = {}
      if text ~= "" then
        -- extra space when the last char is an icon
        text = text:sub(-1):match("[%w%p]") and text or text .. " "
        ret = { { " ", "FloatTitle" }, { text, "FloatTitle" }, { " ", "FloatTitle" } }
      end
      win:set_title(tpl:find("{flags}", 1, true) and vim.list_extend(ret, toggles) or ret)
    end
  end
end

function Picker:_show_preview()
  if self.closed then
    return
  end
  if self.opts.on_change then
    self.opts.on_change(self, self:current())
  end
  if self.preview.win:valid() then
    self.preview:show(self)
    self:update_titles()
  end
end

-- The first preview is instant, the next ones are throttled.
function Picker:show_preview()
  if self.closed or self.list.target then
    return
  end
  if not self.preview.item then
    return self:_show_preview()
  end
  return self.throttled_preview()
end

function Picker:show()
  if self.shown or self.closed then
    return
  end
  self.shown = true
  self.layout:update()
  self:focus()
  if self.opts.on_show then
    self.opts.on_show(self)
  end
end

-- Focus a window; the first visible one when it is hidden (unless `show`).
function Picker:focus(win, opts)
  if win and opts and opts.show and self.layout:is_hidden(win) then
    return self:toggle(win, { enable = true, focus = true })
  end
  for _, name in ipairs({ win or self.opts.focus, "input", "list", "preview" }) do
    local w = self.layout.wins[name]
    if w:valid() and not self.layout:is_hidden(name) then
      return w:focus()
    end
  end
end

function Picker:toggle(win, opts)
  opts = opts or {}
  self.layout:toggle(win, opts.enable, function(enabled)
    local focus = opts.focus and win or self:current_win()
    if not focus then
      return
    end
    if not enabled then
      -- make sure we don't lose focus when toggling off
      return self:focus(focus)
    end
    vim.schedule(function()
      self:focus(focus)
    end)
  end)
end

function Picker:resolve(item)
  -- `file:12:3` in the prompt goes to that position
  if item and item.file and (item.match_pos or not item.pos) then
    local _, line, col = native.picker_pattern(self.input.filter.pattern)
    item.match_pos = line ~= nil
    item.pos = line and { line, math.max((col or 1) - 1, 0) } or nil
  end
  return U.resolve_loc(U.resolve(item))
end

-- The filtered items, in order.
function Picker:items()
  local ret = {}
  for i = 1, self.list:count() do
    ret[i] = self:resolve(self.list:get(i))
  end
  return ret
end

function Picker:current(opts)
  local item = self.list:current()
  return (opts and opts.resolve == false) and item or self:resolve(item)
end

function Picker:selected(opts)
  local ret = vim.list_slice(self.list.selected)
  if #ret == 0 and opts and opts.fallback then
    ret = { self:current() }
  end
  return vim.tbl_map(function(item)
    return self:resolve(item)
  end, ret)
end

function Picker:count()
  return self.run:total() + #self.run.pending
end

function Picker:cwd()
  return self.input.filter.cwd
end

function Picker:set_cwd(cwd)
  self.input.filter:set_cwd(cwd)
  self.opts.cwd = cwd
end

function Picker:dir()
  local item = self:current()
  return item and U.path(item) and U.dir(item) or self:cwd()
end

function Picker:filter()
  return self.input.filter:clone()
end

function Picker:word()
  return self.visual and self.visual.text or vim.fn.expand("<cword>")
end

function Picker:action(actions)
  return self.input.win:execute(actions)
end

function Picker:record(force)
  local filter = self.input.filter
  self.history:record({ pattern = filter.pattern, search = filter.search, live = self.opts.live or false }, force)
end

function Picker:hist(forward)
  self:record()
  local entry = self.history:move(forward and 1 or -1)
  if entry then
    self.opts.live = entry.live
    self.input:set(entry.pattern, entry.search)
  end
end

function Picker:close()
  self.input:stopinsert()
  if self.closed then
    return
  end
  if self.opts.on_close then
    self.opts.on_close(self)
  end
  self:record(true)
  self.closed = true
  active[self] = nil

  local source = self.opts.source or "custom"
  for _, toggle in ipairs(C.toggles) do
    self.init_opts[toggle.name] = self.opts[toggle.name]
  end
  self.init_opts.live = self.opts.live
  resume[source] = {
    opts = self.init_opts,
    selected = self:selected(),
    cursor = self.list.cursor,
    top = self.list.top,
    filter = self.input.filter,
    added = uv.hrtime(),
    items = source:find("^lsp_") and self.run.items or nil,
  }

  if self:is_focused() and api.nvim_win_is_valid(self.main) then
    pcall(api.nvim_set_current_win, self.main)
  end
  self.run:abort()
  if self.view ~= self.run then
    self.view:abort()
  end
  self.layout:close()
  self.preview.item = nil
end

function Picker:is_active()
  return self.run.running or self.run.matching ~= nil
end

-- Forget the selection, keep the cursor and run the finder again.
function Picker:refresh()
  if self.closed then
    return
  end
  self.list:set_selected()
  self.list:set_target()
  self:find()
end

-- Run the finder when the search changed (or `refresh`), and rank when the pattern changed.
function Picker:find(opts)
  if self.closed then
    return
  end
  local filter = self.input.filter:clone({ trim = true })
  self:record()
  if not (opts and opts.refresh == false) or self.search ~= filter.search then
    self.search, self.pattern = filter.search, filter.pattern
    self:start(filter)
  elseif self.pattern ~= filter.pattern then
    self.pattern = filter.pattern
    self:match()
  end
end

function Picker:start(filter)
  self.run:abort()
  local run = new_run()
  if self.shown and self.view:count() > 0 then
    -- keep showing the old results until the new ones are there
    vim.defer_fn(function()
      if self.run == run then
        self:swap()
      end
    end, 2000)
  else
    self.view = run
  end
  self.run = run
  run.reset = true
  self:update_titles()
  local ctx = setmetatable({ picker = self, filter = filter, run = run }, Ctx)
  local found = self.finder(self.opts, ctx) or {}
  if type(found) == "table" and found.job then
    -- Rust fills the corpus: { job = method, opts = walk options, make = fields -> item }
    run.make, run.running = found.make, true
    run.job = bridge.submit_picker(run.corpus, found.job, found.opts, function(ev)
      run.running = ev.progress
      if ev.error and not self.opts.live then -- a search that is still being typed is often invalid
        U.error(ev.error)
      end
      self:match()
    end)
  elseif type(found) == "table" then
    run.pending = found
    run:flush()
    self:match()
    return
  else
    self:collect(run, ctx, found)
  end
  self:update()
  self:tick()
end

-- Drive a coroutine finder, a few milliseconds at a time.
function Picker:collect(run, ctx, finder)
  local limit = self.opts.live and self.opts.limit_live or math.huge
  local started
  run.running = true
  local co = coroutine.create(function()
    finder(function(item)
      if #run.items + #run.pending >= limit then
        run.full = true
        return coroutine.yield()
      end
      run.pending[#run.pending + 1] = item
      if uv.hrtime() - started > BUDGET_NS then
        vim.schedule(ctx.step)
        coroutine.yield()
      end
    end)
  end)
  function ctx.step()
    if run.aborted or run.full or coroutine.status(co) ~= "suspended" then
      return
    end
    started = uv.hrtime()
    local ok, err = coroutine.resume(co)
    if not ok then
      U.error(debug.traceback(co, err))
    end
    run.running = ok and coroutine.status(co) ~= "dead" and not run.full
    run:flush()
    if run.full then
      for proc in pairs(run.procs) do
        proc:kill("sigterm")
      end
    end
    self:match()
  end
  ctx.step()
end

function Picker:match()
  local run = self.run
  if self.closed then
    return
  end
  local opts = {
    pattern = self.pattern,
    sort = self.opts.sort,
    sort_empty = self.opts.matcher.sort_empty,
  }
  run:set_fields((native.picker_pattern(self.pattern)))
  if run.matching and run.ranked ~= self.pattern then
    bridge.cancel(run.matching)
    run.matching = nil
  end
  if run.ranked ~= self.pattern then
    run.ranked, run.reset = self.pattern, true
  end
  if self.pattern == "" or run:total() <= MATCH_NOW then
    run.corpus:match_now(opts)
  elseif run.matching then
    run.again = true
    return
  else
    run.matching = bridge.submit_picker(run.corpus, "submit_match", opts, function()
      run.matching = nil
      if run.again then
        run.again = false
        self:match()
      end
      self:update()
    end)
    self:tick()
    return
  end
  self:update()
end

-- Show the results of the latest run.
function Picker:swap()
  if self.view ~= self.run then
    self.view = self.run
    self.list.dirty = true
  end
  if self.run.reset then
    self.run.reset = false
    self.list.top, self.list.cursor = 1, 1
  end
end

function Picker:update()
  if self.closed then
    return
  end
  local count, running = self.run:count(), self:is_active()
  if not running or count > 3 or self.view == self.run then
    self:swap()
  end
  if not self.shown then
    if self.opts.live or self.opts.show_empty then
      self:show()
    elseif not running and count == 0 and self.run:total() == 0 then
      U.warn(("No results found for `%s`"):format(self.opts.source or self.title))
      self:close()
      return
    elseif not running and count == 1 and self.opts.auto_confirm then
      self:action("confirm")
      self:close()
      return
    elseif not running or count > 1 or uv.hrtime() - self.start_time > self.opts.show_delay * 1e6 then
      self:show()
    end
  end
  if self.shown then
    self.input:update()
    self.list:update()
  end
end

-- Spinner and delayed show while a job is running.
function Picker:tick()
  if self.ticking or self.closed or not self:is_active() then
    return
  end
  self.ticking = true
  vim.defer_fn(function()
    self.ticking = false
    self.waiting = self:is_active()
    self:update()
    self:tick()
  end, 80)
end

-- Reopen the last picker (of a source) with its input, results position and selection.
function M.resume(source)
  local last
  for name, state in pairs(resume) do
    if (not source or name == source) and (not last or state.added > last.added) then
      last = state
    end
  end
  if not last then
    U.error("No picker to resume")
    return
  end
  local opts = last.opts
  opts.pattern, opts.search = last.filter.pattern, last.filter.search
  if last.items then
    opts.finder = function()
      return last.items
    end
  end
  local self = M.open(opts)
  if self and not self.closed then
    self.list:set_selected(last.selected)
    self.list:set_target(last.cursor, last.top, { force = true })
    self.list:update()
  end
  return self
end

return M
