-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- Unified diffs: a window shows the lines that its buffer lacks from another one as virtual lines.
local M = {}

local api = vim.api
local buffers = require("weld.git.buffers")
local git = require("weld.git")
local preview = require("weld.git.preview")
local Repo = require("weld.git.repo")

-- By window: {buf, base, base_ref, ns, hunks, previews = {{hunk, lines}}, textoff, numberwidth}
local views = {}
local watched = {}

local function textoff(win)
  return vim.fn.getwininfo(win)[1].textoff
end

--- Stop showing the diff in a window. `keep_base` is a buffer not to delete with it.
function M.close(win, keep_base)
  local view = views[win]
  if not view then
    return
  end
  views[win] = nil
  -- Leave it alone when someone changed it since.
  if view.numberwidth and api.nvim_win_is_valid(win) and vim.wo[win].numberwidth == view.min_numberwidth then
    vim.wo[win].numberwidth = view.numberwidth
  end
  if api.nvim_buf_is_valid(view.buf) then
    api.nvim_buf_clear_namespace(view.buf, view.ns, 0, -1)
  end
  view.base_ref:release(view.base == keep_base)
end

function M.get_view(win)
  win = win or api.nvim_get_current_win()
  local view = views[win]
  return view and api.nvim_win_get_buf(win) == view.buf and view or nil
end

--- Whether a window shows the diff of buf (with `base`).
function M.is_active(buf, base)
  return vim.iter(pairs(views)):any(function(_, view)
    return view.buf == buf and (not base or view.base == base)
  end)
end

--- Scroll the lines removed above the first line into view.
function M.reveal(win)
  win = win or api.nvim_get_current_win()
  local view = M.get_view(win)
  local first = view and view.hunks and view.hunks[1]
  if first and first.added.start <= 1 and first.removed.count > 0 then
    api.nvim_win_call(win, function()
      -- A large deletion can push any other cursor line out of the window.
      if api.nvim_win_get_cursor(win)[1] == 1 and vim.fn.line("w0") == 1 then
        vim.cmd.normal({ first.removed.count .. "\25", bang = true })
      end
    end)
  end
end

local function render(win, view)
  view.textoff = textoff(win)
  for _, p in ipairs(view.previews) do
    local top = p.hunk.added.start == 0
    p.id = api.nvim_buf_set_extmark(view.buf, view.ns, top and 0 or p.hunk.added.start - 1, -1, {
      id = p.id,
      virt_lines = preview.removed_virt_lines(win, p.hunk, p.lines, true),
      virt_lines_above = p.hunk.type ~= "delete" or top,
      virt_lines_leftcol = true,
      virt_lines_overflow = "scroll",
    })
  end
end

--- Diff the two buffers; the index that git signs compare with can be something else.
local function update(win)
  local view = views[win]
  if not view then
    return
  elseif not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= view.buf then
    return M.close(win)
  end
  local tick, base_tick = api.nvim_buf_get_changedtick(view.buf), api.nvim_buf_get_changedtick(view.base)
  local hunks = git.run_diff(git.file_lines(view.base), git.file_lines(view.buf))
  if
    views[win] ~= view
    or not api.nvim_buf_is_valid(view.buf)
    or not api.nvim_buf_is_valid(view.base)
    or api.nvim_buf_get_changedtick(view.buf) ~= tick
    or api.nvim_buf_get_changedtick(view.base) ~= base_tick
  then
    return
  end
  -- The number column has to fit the numbers of the removed lines too.
  local numberwidth = vim.wo[win].numberwidth
  local min_numberwidth = #tostring(api.nvim_buf_line_count(view.base)) + 1
  if numberwidth < min_numberwidth then
    if numberwidth ~= view.min_numberwidth then
      view.numberwidth = numberwidth
    end
    view.min_numberwidth = min_numberwidth
    vim.wo[win].numberwidth = min_numberwidth
  end

  view.hunks, view.previews = hunks, {}
  api.nvim_buf_clear_namespace(view.buf, view.ns, 0, -1)
  local old = api.nvim_buf_get_lines(view.base, 0, -1, false)
  for _, hunk in ipairs(hunks) do
    local new = api.nvim_buf_get_lines(view.buf, hunk.added.start - 1, hunk.added.start - 1 + hunk.added.count, false)
    local lines, adds = preview.removed_lines(hunk, old, new, vim.bo[view.buf].filetype)
    preview.highlight_added(view.buf, view.ns, hunk.added.start, hunk.added.count, adds)
    if hunk.removed.count > 0 then
      table.insert(view.previews, { hunk = hunk, lines = lines })
    end
  end
  render(win, view)
  M.reveal(win)
end

local function watch(buf)
  if watched[buf] then
    return
  end
  watched[buf] = true
  local function each_view(fn)
    local used = false
    for win, view in pairs(views) do
      if view.buf == buf or view.base == buf then
        used = true
        fn(win, view)
      end
    end
    return used
  end
  local function changed()
    local used = each_view(function(win, view)
      view.previews = {} -- they are where the hunks were
      if not view.pending then
        view.pending = true
        vim.schedule(function()
          view.pending = nil
          Repo.async(update, win)
        end)
      end
    end)
    if not used then
      watched[buf] = nil
      return true
    end
  end
  api.nvim_buf_attach(buf, false, {
    on_lines = changed,
    on_reload = changed,
    on_detach = function()
      watched[buf] = nil
      vim.schedule(function()
        each_view(M.close)
      end)
    end,
  })
end

--- Show in win how its buffer differs from `base`. Must run in a task.
function M.show(win, base)
  local ref = buffers.hold(base)
  M.close(win)
  local view = {
    buf = api.nvim_win_get_buf(win),
    base = base,
    base_ref = ref,
    ns = api.nvim_create_namespace("gitsigns_unified_" .. win),
    previews = {},
  }
  api.nvim__ns_set(view.ns, { wins = { win } })
  views[win] = view
  preview.clear_inline()
  watch(view.buf)
  watch(base)
  update(win)
  return view
end

api.nvim_set_decoration_provider(api.nvim_create_namespace("weld_git_unified"), {
  on_win = function(_, win)
    local view = views[win]
    if view and view.textoff and view.textoff ~= textoff(win) then
      -- A sign made the columns left of the text wider.
      vim.schedule(function()
        if views[win] == view and M.get_view(win) then
          render(win, view)
        end
      end)
    end
    return false
  end,
})

local group = api.nvim_create_augroup("WeldGitUnified", {})
api.nvim_create_autocmd("WinClosed", {
  group = group,
  callback = function(ev)
    M.close(tonumber(ev.match))
  end,
})
api.nvim_create_autocmd("BufWinLeave", {
  group = group,
  callback = function(ev)
    local view = views[api.nvim_get_current_win()]
    if view and view.buf == ev.buf then
      M.close(api.nvim_get_current_win())
    end
  end,
})

return M
