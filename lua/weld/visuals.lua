-- Colour previews: hex codes, #rgb shorthand and Tailwind classes shown on their own colour
-- (mini.hipatterns as LazyVim's extra sets it up). Also starts the markdown renderer.
local M = {}

local api = vim.api
local NS = api.nvim_create_namespace("weld_visuals_hex")
local DELAY_MS = 200

local TAILWIND_FT = {
  astro = true, css = true, heex = true, html = true, ["html-eex"] = true, javascript = true, javascriptreact = true,
  rust = true, svelte = true, typescript = true, typescriptreact = true, vue = true,
}
local MARKDOWN_FT = { markdown = true, norg = true, rmd = true, org = true, codecompanion = true }

local groups = {}
---@type table<integer, { timer: uv.uv_timer_t, first: integer?, last: integer? }>
local attached = {}

local function group(span)
  local name = "WeldColor" .. span.hex:sub(2) .. span.fg:sub(2)
  if not groups[name] then
    groups[name] = true
    api.nvim_set_hl(0, name, { fg = span.fg, bg = span.hex })
  end
  return name
end

---Highlight the colours of rows [first, last), the whole buffer by default.
function M.refresh(buf, first, last)
  buf = (buf == nil or buf == 0) and api.nvim_get_current_buf() or buf
  if not api.nvim_buf_is_loaded(buf) then
    return
  end
  first, last = first or 0, last or -1
  api.nvim_buf_clear_namespace(buf, NS, first, last)
  local lines = api.nvim_buf_get_lines(buf, first, last, false)
  for _, span in ipairs(require("weld.bridge").scan_colors(lines, TAILWIND_FT[vim.bo[buf].filetype] or false)) do
    api.nvim_buf_set_extmark(buf, NS, first + span.line, span.col, {
      end_col = span.end_col,
      hl_group = group(span),
      priority = 2000,
    })
  end
end

local function attach(buf)
  if attached[buf] or not api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= "" then
    return
  end
  local state = { timer = assert(vim.uv.new_timer()) }
  attached[buf] = state
  local function detach()
    attached[buf] = nil
    state.timer:close()
  end
  M.refresh(buf)
  api.nvim_buf_attach(buf, false, {
    on_lines = function(_, _, _, first, last_old, last_new)
      if state.first then
        local shifted = state.last >= last_old and state.last + last_new - last_old or last_new
        state.first, state.last = math.min(state.first, first), math.max(shifted, last_new)
      else
        state.first, state.last = first, last_new
      end
      state.timer:start(DELAY_MS, 0, vim.schedule_wrap(function()
        if attached[buf] == state and state.first and api.nvim_buf_is_valid(buf) then
          -- joined lines leave the marks of the removed ones on the next line
          local from, to = state.first, math.max(state.last, state.first + 1)
          state.first = nil
          M.refresh(buf, from, to)
        end
      end))
    end,
    on_reload = function()
      state.first = nil
      M.refresh(buf)
    end,
    on_detach = detach,
  })
end

function M.setup()
  local au = api.nvim_create_augroup("WeldVisuals", { clear = true })
  api.nvim_create_autocmd("BufEnter", {
    group = au,
    callback = vim.schedule_wrap(function(ev)
      if api.nvim_buf_is_valid(ev.buf) then
        attach(ev.buf)
      end
    end),
  })
  api.nvim_create_autocmd("FileType", {
    group = au,
    callback = function(ev)
      if attached[ev.buf] then
        M.refresh(ev.buf)
      end
      for ft in vim.gsplit(ev.match, ".", { plain = true }) do
        if MARKDOWN_FT[ft] then
          local markdown = require("weld.markdown")
          markdown.setup()
          return markdown.attach(ev.buf)
        end
      end
    end,
  })
  api.nvim_create_autocmd("ColorScheme", {
    group = au,
    callback = function()
      groups = {}
      for buf in pairs(attached) do
        M.refresh(buf)
      end
    end,
  })
end

return M
