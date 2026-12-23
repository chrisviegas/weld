-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): indent guides plus the animated current scope
local M = {}

local ns = vim.api.nvim_create_namespace("weld_indent")
local enabled = false
local cache_extmarks = {}
local states = {}
local scopes -- scope listener
local timers = {} -- running scope animation per window

for group, link in pairs({ SnacksIndent = "NonText", SnacksIndentScope = "Special" }) do
  vim.api.nvim_set_hl(0, group, { link = link, default = true })
end

local function redraw_range(win, from, to)
  if vim.api.nvim_win_is_valid(win) then
    vim.api.nvim__redraw({ win = win, range = { from - 1, to }, valid = true, flush = false })
  end
end

--- Get the virtual text for the indent guide with
--- the given indent level, left column and shiftwidth
local function get_extmarks(indent, state)
  local key = ("%d:%d:%d:%s"):format(indent, state.leftcol, state.shiftwidth, state.breakindent)
  if cache_extmarks[key] then
    return cache_extmarks[key]
  end
  local sw = state.shiftwidth
  indent = math.floor(indent / sw) -- full visible indents
  cache_extmarks[key] = {}

  for i = 1, indent do
    local col = (i - 1) * sw - state.leftcol
    if col >= 0 then
      table.insert(cache_extmarks[key], {
        virt_text = { { "│", "SnacksIndent" } },
        virt_text_pos = "overlay",
        virt_text_win_col = col,
        hl_mode = "combine",
        priority = 1,
        ephemeral = true,
        virt_text_repeat_linebreak = state.breakindent or nil,
      })
    end
  end
  return cache_extmarks[key]
end

local function get_state(win, buf, top, bottom)
  local prev, changedtick = states[win], vim.b[buf].changedtick
  if not (prev and prev.buf == buf and prev.changedtick == changedtick) then
    prev = nil
  end
  local state = {
    win = win,
    buf = buf,
    changedtick = changedtick,
    top = top,
    bottom = bottom,
    leftcol = vim.api.nvim_buf_call(buf, vim.fn.winsaveview).leftcol,
    shiftwidth = vim.bo[buf].shiftwidth,
    indents = prev and prev.indents or { [0] = 0 },
    blanks = prev and prev.blanks or {},
    breakindent = vim.wo[win].breakindent and vim.wo[win].wrap,
  }
  state.shiftwidth = state.shiftwidth == 0 and vim.bo[buf].tabstop or state.shiftwidth
  states[win] = state
  return state
end

local function bounds(scope, state)
  local from, to = scope.from, scope.to
  if scope.animate then
    from = math.max(scope.animate.from, scope.from)
    to = math.min(scope.animate.to, scope.to)
  end
  from = math.max(from, state.top)
  to = math.min(to, state.bottom)
  return from, to
end

--- Render the scope overlapping the given range
local function render_scope(scope, state)
  local indent = scope.indent or 2
  local from, to = bounds(scope, state)
  local col = indent - state.leftcol

  if col < 0 then -- scope is hidden
    return
  end

  for l = from, to do
    local i = state.indents[l]
    if (i and i > indent) or state.blanks[l] then
      vim.api.nvim_buf_set_extmark(scope.buf, ns, l - 1, 0, {
        virt_text = { { "│", "SnacksIndentScope" } },
        virt_text_pos = "overlay",
        virt_text_win_col = col,
        hl_mode = "combine",
        priority = 200,
        strict = false,
        ephemeral = true,
        virt_text_repeat_linebreak = state.breakindent or nil,
      })
    end
  end
end

--- Called during every redraw cycle, so it should be fast.
--- Everything that can be cached should be cached.
local function on_win(win, buf, top, bottom)
  local state = get_state(win, buf, top, bottom)

  local scope = scopes and scopes:get(win)
  vim.api.nvim_buf_call(buf, function()
    if scope and vim.fn.foldclosed(scope.from) ~= -1 then
      scope = nil
    end
  end)

  -- Calculate and render indents
  local indents = state.indents
  vim.api.nvim_buf_call(buf, function()
    local parent_indent, current_indent
    for l = state.top, state.bottom do
      local indent = indents[l]
      if not indent then
        local next = vim.fn.nextnonblank(l)
        -- Indent for a blank line is the minimum of the previous and next non-blank line.
        -- If the previous and next non-blank lines have different indents, add shiftwidth.
        if next ~= l then
          state.blanks[l] = true
          local prev = vim.fn.prevnonblank(l)
          indents[prev] = indents[prev] or vim.fn.indent(prev)
          indents[next] = indents[next] or vim.fn.indent(next)
          indent = math.min(indents[prev], indents[next])
          if indents[prev] ~= indents[next] and indent > 0 then
            indent = indent + state.shiftwidth
          end
        else
          indent = vim.fn.indent(l)
        end
        indents[l] = indent
      end
      if indent ~= current_indent then
        parent_indent = current_indent or indent
        current_indent = indent
      end
      indent = math.min(indent, parent_indent + state.shiftwidth)
      local extmarks = indent > 0 and get_extmarks(indent, state)
      for _, opts in ipairs(extmarks or {}) do
        vim.api.nvim_buf_set_extmark(buf, ns, l - 1, 0, opts)
      end
    end
  end)

  -- Render scope
  if scope and scope:size() > 1 then
    render_scope(scope, state)
  end
end

local function step(scope, value)
  if not vim.api.nvim_win_is_valid(scope.win) then
    return
  end
  local cursor = vim.api.nvim_win_get_cursor(scope.win)
  local line = math.min(math.max(scope.from, cursor[1]), scope.to)
  scope.animate = {
    from = math.max(scope.from, line - value),
    to = math.min(scope.to, line + value),
  }
  redraw_range(scope.win, scope.animate.from, scope.animate.to)
end

local function stop_animation(win)
  local timer = timers[win]
  timers[win] = nil
  if timer and not timer:is_closing() then
    timer:close()
  end
end

-- Grow the scope outwards from the cursor: 20ms per line, 500ms at most
local function animate(scope)
  local win, size = scope.win, scope.to - scope.from
  stop_animation(win)
  step(scope, 0)
  if size == 0 then
    return
  end
  local duration = math.min(20 * size, 500)
  local count = math.max(math.floor(duration / math.max(duration / size, 1000 / 120) + 0.5), 10)
  local lines = math.max(1, math.floor(size / count + 0.5))
  count = math.floor(size / lines + 0.5)

  local i = 0
  local timer = assert(vim.uv.new_timer())
  timers[win] = timer
  timer:start(0, math.floor(duration / count), vim.schedule_wrap(function()
    if timers[win] ~= timer then
      return
    end
    i = i + 1
    if not scopes or scopes:get(win) ~= scope then
      return stop_animation(win)
    end
    step(scope, i >= count and size or i * lines)
    if i >= count then
      stop_animation(win)
    end
  end))
end

local function animations_enabled(buf)
  if vim.b[buf].snacks_animate ~= nil then
    return vim.b[buf].snacks_animate
  end
  return vim.g.snacks_animate ~= false
end

-- Called when the scope changes
local function on_scope(win, buf, scope, prev)
  if scope then
    scope.win = win
    local animated = animations_enabled(buf)
    vim.api.nvim_buf_call(buf, function()
      -- skip animation if new lines have been added before or inside the scope
      if prev and vim.fn.nextnonblank(prev.from) == scope.from then
        animated = false
      end
    end)
    if animated then
      animate(scope)
    else
      redraw_range(win, scope.from, scope.to)
    end
  end
  if prev then -- clear previous scope
    redraw_range(win, prev.from, prev.to)
  end
end

function M.is_enabled()
  return enabled
end

function M.set_enabled(state)
  if state == enabled then
    return
  end
  enabled = state
  if not state then
    scopes:disable()
    states = {}
    vim.cmd("redraw!")
    return
  end

  vim.api.nvim_set_decoration_provider(ns, {
    on_win = function(_, win, buf, top, bottom)
      if enabled and vim.bo[buf].buftype == "" and vim.b[buf].weld_indent ~= false and vim.w[win].weld_indent ~= false then
        on_win(win, buf, top + 1, bottom + 1)
      end
    end,
  })
  if scopes then
    scopes:enable()
  else
    scopes = require("weld.scope").attach(on_scope)
  end
  vim.cmd("redraw!")
end

function M.setup()
  vim.api.nvim_create_autocmd({ "WinClosed", "BufDelete", "BufWipeout" }, {
    group = vim.api.nvim_create_augroup("weld_indent", { clear = true }),
    callback = function()
      for win in pairs(states) do
        if not vim.api.nvim_win_is_valid(win) then
          states[win] = nil
        end
      end
    end,
  })
  M.set_enabled(true)
end

return M
