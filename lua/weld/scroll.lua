-- Smooth scrolling, off by default (user preference). Derived from snacks.nvim scroll (Apache-2.0, Folke Lemaitre).
local M = {}
local api = vim.api
local animate = require("weld.animate")

local UP, DOWN = vim.keycode("<c-y>"), vim.keycode("<c-e>")
local ns = api.nvim_create_namespace("weld_scroll")
local enabled, mouse = false, false
local states = {}

local function view_of(win)
  return api.nvim_win_call(win, vim.fn.winsaveview)
end

local function stop(state)
  animate.stop("scroll_" .. state.win)
  if api.nvim_win_is_valid(state.win) then
    for k, v in pairs(state.wo) do
      vim.wo[state.win][k] = v
    end
  end
  state.wo = {}
end

local function valid(state)
  return states[state.win] == state
    and api.nvim_win_is_valid(state.win)
    and api.nvim_win_get_buf(state.win) == state.buf
    and api.nvim_buf_get_changedtick(state.buf) == state.tick
end

local function get(win)
  local buf = api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win)
  if
    not buf
    or not enabled
    or vim.o.paste
    or vim.fn.reg_executing() ~= ""
    or vim.fn.reg_recording() ~= ""
    or vim.bo[buf].buftype == "terminal"
    or not animate.enabled(buf, "scroll")
  then
    states[win] = nil
    return
  end
  local view, state = view_of(win), states[win]
  if not (state and valid(state)) then
    if state then
      stop(state)
    end
    state = { win = win, buf = buf, tick = api.nvim_buf_get_changedtick(buf), current = view, last = 0, wo = {} }
    states[win] = state
  end
  return state, view
end

local function scroll_lines(win, from, to)
  if from.topline == to.topline then
    return math.abs(from.topfill - to.topfill)
  end
  if to.topline < from.topline then
    from, to = to, from
  end
  local first, last, offset = from.topline - 1, to.topline - 1, 0
  if from.topfill > 0 then
    first, offset = first + 1, from.topfill + 1
  end
  if to.topfill > 0 then
    offset = offset - to.topfill
  end
  return api.nvim_win_text_height(win, { start_row = first, end_row = last }).all + offset - 1
end

local function check(win)
  local state, view = get(win)
  if not state then
    return
  end
  if vim.wo[win].scrollbind and api.nvim_get_current_win() ~= win then
    return stop(state)
  end
  if mouse or math.abs(view.topline - state.current.topline) <= 1 then
    if mouse then
      stop(state)
      mouse = false
    end
    state.current = view
    return
  end

  stop(state)
  for k, v in pairs({ virtualedit = "all", scrolloff = 0 }) do
    state.wo[k] = vim.wo[win][k]
    vim.wo[win][k] = v
  end
  local now = vim.uv.hrtime()
  local fast = (now - state.last) / 1e6 <= 100
  state.last = now

  local lines, col_from, col_to, row_from, row_to
  api.nvim_win_call(win, function()
    row_to = vim.fn.winline()
    vim.fn.winrestview(state.current)
    row_from = vim.fn.winline()
    lines = scroll_lines(win, state.current, view)
    col_from = vim.fn.virtcol({ state.current.lnum, state.current.col })
    col_to = vim.fn.virtcol({ view.lnum, view.col })
  end)
  local down = view.topline > state.current.topline
    or (view.topline == state.current.topline and view.topfill < state.current.topfill)
  local scrolled = 0

  animate.run(0, lines, function(value, done)
    if not valid(state) then
      return stop(state)
    end
    api.nvim_win_call(win, function()
      if done then
        vim.fn.winrestview(view)
        state.current = vim.fn.winsaveview()
        return stop(state)
      end
      local count = vim.v.count
      local cmd = ""
      if value > scrolled then
        cmd = ("%d%s"):format(value - scrolled, down and DOWN or UP)
        scrolled = value
      end
      local move = math.floor(value * math.abs(row_to - row_from) / lines)
      cmd = cmd
        .. ("%dH%d|"):format(
          row_from + (row_to < row_from and -move or move),
          math.floor(col_from + (col_to - col_from) * value / lines) + 1
        )
      vim.cmd("keepjumps normal! " .. cmd)
      if vim.v.count ~= count then
        local cursor = api.nvim_win_get_cursor(win)
        vim.cmd(("keepjumps normal! %dzh"):format(count))
        api.nvim_win_set_cursor(win, cursor)
      end
      state.current = vim.fn.winsaveview()
    end)
  end, { id = "scroll_" .. win, step = fast and 5 or 10, total = fast and 50 or 200, easing = "linear" })
end

function M.is_enabled()
  return enabled
end

function M.set_enabled(state)
  if state == enabled then
    return
  end
  enabled = state
  local group = api.nvim_create_augroup("weld_scroll", { clear = true })
  if not state then
    vim.on_key(nil, ns)
    for _, s in pairs(states) do
      stop(s)
    end
    states = {}
    return
  end

  for _, win in ipairs(api.nvim_list_wins()) do
    get(win)
  end
  local wheel = { [vim.keycode("<ScrollWheelDown>")] = true, [vim.keycode("<ScrollWheelUp>")] = true }
  vim.on_key(function(key)
    if wheel[key] then
      mouse = true
    end
  end, ns)

  local function on(events, fn)
    api.nvim_create_autocmd(events, { group = group, callback = fn })
  end
  local function each_win(fn)
    return function(ev)
      for _, win in ipairs(vim.fn.win_findbuf(ev.buf)) do
        fn(win, ev)
      end
    end
  end
  on("BufWinEnter", vim.schedule_wrap(each_win(get)))
  on({ "InsertLeave", "TextChanged", "TextChangedI" }, each_win(get))
  on({ "CursorMoved", "CursorMovedI" }, vim.schedule_wrap(each_win(function(win)
    if states[win] then
      states[win].current = view_of(win)
    end
  end)))
  on("CmdlineLeave", each_win(function(win, ev)
    if (ev.file == "/" or ev.file == "?") and vim.o.incsearch and states[win] then
      stop(states[win])
      states[win] = nil
    end
  end))
  on("WinScrolled", function()
    for win, changes in pairs(vim.v.event) do
      win = tonumber(win)
      if win and changes.topline ~= 0 then
        check(win)
      end
    end
  end)
end

return M
