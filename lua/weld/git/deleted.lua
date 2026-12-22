-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- The lines that hunks removed, as virtual lines, while `toggle_deleted` is on.
local M = {}

local api = vim.api
local git = require("weld.git")
local preview = require("weld.git.preview")

-- By window: {ns, buf, key}. Line numbers can be relative to the cursor, so windows do not share them.
local windows = {}

local function clear(win)
  local w = windows[win]
  if w then
    if api.nvim_buf_is_valid(w.buf) then
      api.nvim_buf_clear_namespace(w.buf, w.ns, 0, -1)
    end
    windows[win] = nil
  end
end

--- Bring the virtual lines of a window up to date. For on_win, which runs on every redraw.
function M.draw(s, win, buf, top, bot)
  local unified = package.loaded["weld.git.unified"]
  if not git.config.show_deleted or not s or not s.hunks or (unified and unified.get_view(win)) then
    return clear(win)
  end
  local w = windows[win]
  if not w or w.buf ~= buf then
    clear(win)
    w = { ns = api.nvim_create_namespace("gitsigns_removed_win_" .. win), buf = buf }
    windows[win] = w
    api.nvim__ns_set(w.ns, { wins = { win } })
  end
  local relative = vim.wo[win].relativenumber and api.nvim_win_get_cursor(win)[1]
  local key = { s.hunks, relative, vim.fn.getwininfo(win)[1].textoff, top, bot, git.config.word_diff }
  if w.key and vim.iter(ipairs(key)):all(function(i, v) return w.key[i] == v end) then
    return
  end
  w.key = key
  -- The text below moves, which a redraw that has begun does not take into account.
  vim.schedule(function()
    if windows[win] ~= w or w.key ~= key or not api.nvim_win_is_valid(win) or not api.nvim_buf_is_valid(buf) then
      return
    end
    api.nvim_buf_clear_namespace(buf, w.ns, 0, -1)
    local line_count = api.nvim_buf_line_count(buf)
    for _, hunk in ipairs(s.hunks) do
      local topdelete = hunk.added.start == 0 and hunk.type == "delete"
      local row = topdelete and 0 or hunk.added.start - 1
      local above = hunk.type ~= "delete" or topdelete
      if above and row > 0 then
        row, above = row - 1, false
      end
      if hunk.removed.count > 0 and row >= top - 1 and row <= bot and row < line_count then
        hunk.removed_lines = hunk.removed_lines or preview.removed_lines(
          hunk,
          git.to_buffer(s, s.base, s.base[#s.base] ~= ""),
          git.config.word_diff and git.to_buffer(s, hunk.added.lines, hunk.added.no_nl_at_eof),
          vim.bo[buf].filetype
        )
        api.nvim_buf_set_extmark(buf, w.ns, row, -1, {
          priority = 1000,
          virt_lines = preview.removed_virt_lines(win, hunk, hunk.removed_lines),
          virt_lines_above = above,
          virt_lines_leftcol = true,
          virt_lines_overflow = "scroll",
        })
      end
    end
  end)
end

api.nvim_create_autocmd("WinClosed", {
  group = api.nvim_create_augroup("WeldGitDeleted", {}),
  callback = function(ev)
    clear(tonumber(ev.match))
  end,
})

return M
