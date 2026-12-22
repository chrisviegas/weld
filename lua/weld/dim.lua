-- Dim everything outside the active scope. Derived from snacks.nvim dim (Apache-2.0, Folke Lemaitre).
local M = {}
local api = vim.api
local animate = require("weld.animate")

local ns = api.nvim_create_namespace("weld_dim")
local enabled = false
local shown = {} ---@type table<integer, {buf:integer, from:integer, to:integer}>
local timer

local function redraw(win)
  if api.nvim_win_is_valid(win) then
    api.nvim__redraw({ win = win, valid = false, flush = false })
  end
end

local function update(win)
  local buf = api.nvim_win_get_buf(win)
  if vim.bo[buf].buftype ~= "" then
    return
  end
  require("weld.scope").get(function(scope)
    if not enabled or not scope or not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= buf then
      return
    end
    local state = shown[win]
    if not animate.enabled(buf, "dim") then
      shown[win] = { buf = buf, from = scope.from, to = scope.to }
      return redraw(win)
    end
    if not state or state.buf ~= buf then
      state = { buf = buf, from = vim.fn.line("w0", win), to = vim.fn.line("w$", win) }
      shown[win] = state
    end
    for _, edge in ipairs({ "from", "to" }) do
      animate.run(state[edge], scope[edge], function(value)
        state[edge] = value
        redraw(win)
      end, { id = ("dim_%s_%d"):format(edge, win), step = 20, total = 300, easing = "outQuad" })
    end
  end, { buf = buf, pos = api.nvim_win_get_cursor(win), min_size = 5, max_size = 20, siblings = true })
end

function M.is_enabled()
  return enabled
end

function M.set_enabled(state)
  if state == enabled then
    return
  end
  enabled = state
  local group = api.nvim_create_augroup("weld_dim", { clear = true })
  timer = timer or assert(vim.uv.new_timer())
  timer:stop()
  shown = {}
  if not state then
    vim.cmd("redraw!")
    return
  end

  api.nvim_set_hl(0, "WeldDim", { link = "DiagnosticUnnecessary", default = true })
  api.nvim_set_decoration_provider(ns, {
    on_win = function(_, win, buf, top, bottom)
      local range = enabled and shown[win]
      if not range or range.buf ~= buf then
        return
      end
      local function dim(first, last)
        if first <= last then
          api.nvim_buf_set_extmark(buf, ns, first - 1, 0, {
            end_row = last,
            end_col = 0,
            hl_group = "WeldDim",
            hl_eol = true,
            ephemeral = true,
            strict = false,
          })
        end
      end
      dim(top + 1, math.min(range.from - 1, bottom + 1))
      dim(math.max(range.to + 1, top + 1), bottom + 1)
    end,
  })
  api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "TextChanged", "TextChangedI", "WinEnter", "BufWinEnter" }, {
    group = group,
    callback = function()
      local win = api.nvim_get_current_win()
      timer:start(30, 0, vim.schedule_wrap(function()
        if enabled and api.nvim_win_is_valid(win) then
          update(win)
        end
      end))
    end,
  })
  update(api.nvim_get_current_win())
end

return M
