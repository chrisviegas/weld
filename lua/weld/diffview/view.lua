-- A tab page with a panel that lists files and the windows with the diff of one of them.
-- files.lua and history.lua fill in what the panel lists.
local M = {}

local api = vim.api
local dv = require("weld.diffview.git")
local Repo = require("weld.git.repo")
local async = Repo.async
local ns = api.nvim_create_namespace("weld_diffview")

local View = {}
View.__index = View
M.View = View

local views = {} -- by tab page
local count = 0

--- The view of the current tab page.
function M.current()
  return views[api.nvim_get_current_tabpage()]
end

--- Tell the user's autocommands what happened: "User Diffview…".
local function emit(name)
  api.nvim_exec_autocmds("User", { pattern = "Diffview" .. name, modeline = false })
end

-- Layouts ------------------------------------------------------------------------------------

-- Sides from the top down; a list is a row of windows.
-- a: left or ours, b: right or the file, c: theirs, d: common ancestor
local layouts = {
  plain = { { { "a", "b" } }, { "a", "b" } },
  conflicting = { { { "a", "b", "c" } }, { "a", "b", "c" }, { { "a", "c" }, "b" }, { { "a", "d", "c" }, "b" }, { "b" } },
}

local diff_options = {
  diff = true, scrollbind = true, cursorbind = true, foldmethod = "diff", foldcolumn = "1", foldlevel = 0,
  foldenable = true, cursorline = true,
  winhighlight = "DiffAdd:DiffviewDiffAdd,DiffDelete:DiffviewDiffDelete,DiffChange:DiffviewDiffChange,DiffText:DiffviewDiffText",
}

local function set_options(win, options)
  for name, value in pairs(options) do
    api.nvim_set_option_value(name, value, { win = win, scope = "local" })
  end
end

local function valid(win)
  return win ~= nil and api.nvim_win_is_valid(win)
end

--- A window of this tab page that can hold a diff.
function View:spare_window()
  for _, win in ipairs(api.nvim_tabpage_list_wins(self.tab)) do
    if win ~= self.panel.win and api.nvim_win_get_config(win).relative == "" then
      return win
    end
  end
  return api.nvim_open_win(self:null_buffer(), false, { win = self.panel.win, split = self.side == "left" and "right" or "above" })
end

--- Make the windows of a layout.
function View:arrange(layout)
  local ok = self.layout == layout
  for _, win in pairs(self.wins) do
    ok = ok and valid(win)
  end
  if ok and next(self.wins) then
    return
  end
  local first = vim.iter(vim.tbl_values(self.wins)):find(valid) or self:spare_window()
  for _, win in pairs(self.wins) do
    if win ~= first and valid(win) then
      api.nvim_win_close(win, true)
    end
  end
  local null, wins, above = self:null_buffer(), {}, nil
  -- Rows first: the splits of a row then leave the ones below at full width.
  for _, row in ipairs(layout) do
    above = above and api.nvim_open_win(null, false, { win = above, split = "below" }) or first
    wins[type(row) == "table" and row[1] or row] = above
  end
  for _, row in ipairs(layout) do
    for i = 2, type(row) == "table" and #row or 0 do
      wins[row[i]] = api.nvim_open_win(null, false, { win = wins[row[i - 1]], split = "right" })
    end
  end
  self.layout, self.wins = layout, wins
  api.nvim_win_call(wins.b, function()
    vim.cmd.wincmd("=")
  end)
  -- The first diff of two sides leaves the user in the panel; another layout doesn't.
  if self.opened or self.entry and self.entry.kind == "conflicting" then
    api.nvim_set_current_win(wins.b)
  end
end

function M.cycle_layout(view)
  local entry = view.entry
  if not entry then
    return
  end
  local group = entry.kind == "conflicting" and "conflicting" or "plain"
  view.chosen[group] = view.chosen[group] % #layouts[group] + 1
  view:show(entry)
end

-- Buffers ------------------------------------------------------------------------------------

--- An empty buffer for a side that has no file.
function View:null_buffer()
  local buf = vim.fn.bufnr("^diffview://null$")
  if buf == -1 then
    buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_name(buf, "diffview://null")
    vim.bo[buf].modifiable = false
  end
  return buf
end

--- The buffer for a side of a file. Runs in a task.
function View:buffer(side)
  if not side then
    return self:null_buffer()
  elseif side.rev == "LOCAL" then
    local path = self.repo.toplevel .. "/" .. side.path
    if (vim.uv.fs_stat(path) or {}).type ~= "file" then
      return self:null_buffer()
    end
    local buf = vim.fn.bufadd(path)
    vim.fn.bufload(buf)
    vim.bo[buf].buflisted = true
    return buf
  end
  local shown = self.buffers[side.rev .. ":" .. side.path]
  if shown and api.nvim_buf_is_valid(shown) and vim.b[shown].weld_oid ~= side.oid and not vim.bo[shown].modified then
    vim.b[shown].weld_revision = nil -- the index moved on: read it again
  end
  local diffthis = require("weld.git.diffthis")
  local buf = diffthis.revision_buf(self.repo, side.rev, side.path, nil, "diffview")
  if not buf then
    return self:null_buffer()
  end
  vim.b[buf].weld_oid = side.oid
  vim.bo[buf].bufhidden = "hide"
  self.buffers[side.rev .. ":" .. side.path] = buf
  return buf
end

--- Prepare the windows for the view: options, keys, no diagnostics in a conflict.
function View:acquire()
  self.undo = self.undo or {}
  for side, win in pairs(self.wins) do
    if valid(win) then
      local buf, saved = api.nvim_win_get_buf(win), {}
      for name in pairs(diff_options) do
        saved[name] = api.nvim_get_option_value(name, { win = win })
      end
      saved.winbar = api.nvim_get_option_value("winbar", { win = win, scope = "local" })
      if self.entry.kind ~= "none" then
        set_options(win, diff_options)
      end
      if self.entry.kind == "conflicting" then
        set_options(win, { winbar = ((self.titles or {})[side] or ""):gsub("%%", "%%%%") })
      end
      if self.entry.folds then
        self:fold(win, self.entry.folds[side])
      end
      local unmap = M.map(buf, self:keys("view"))
      local quiet = self.entry.kind == "conflicting" and side == "b" and vim.diagnostic.is_enabled({ bufnr = buf })
      if quiet then
        vim.diagnostic.enable(false, { bufnr = buf })
      end
      table.insert(self.undo, function()
        unmap()
        if quiet and api.nvim_buf_is_valid(buf) then
          vim.diagnostic.enable(true, { bufnr = buf })
        end
        if valid(win) and api.nvim_win_get_buf(win) == buf then
          set_options(win, saved)
        end
      end)
    end
  end
end

--- The diff windows from the left to the right.
function View:diff_wins()
  local wins = {}
  for _, side in ipairs({ "a", "d", "b", "c" }) do
    wins[#wins + 1] = valid(self.wins[side]) and self.wins[side] or nil
  end
  return wins
end

function View:announce()
  for _, win in ipairs(self:diff_wins()) do
    if valid(win) then
      api.nvim_win_call(win, function()
        local buf = api.nvim_get_current_buf()
        emit("DiffBufWinEnter")
        if not self.read[buf] then
          self.read[buf] = true
          emit("DiffBufRead")
        end
      end)
    end
  end
end

--- Give the buffers back as they were, so other windows do not inherit the diff.
function View:release()
  for _, undo in ipairs(self.undo or {}) do
    undo()
  end
  self.undo = nil
end

--- Only the lines in ranges stay unfolded.
function View:fold(win, ranges)
  set_options(win, { foldmethod = "manual" })
  api.nvim_win_call(win, function()
    vim.cmd("normal! zE")
    local from = 1
    for _, r in ipairs(ranges) do
      if r[1] > from then
        vim.cmd(("%d,%dfold"):format(from, r[1] - 1))
      end
      from = math.max(from, r[1] + r[2])
    end
    if from <= vim.fn.line("$") then
      vim.cmd(("%d,$fold"):format(from))
    end
  end)
end

--- Show the diff of a file.
function View:show(entry)
  self.entry = entry
  self:render()
  local group = entry.kind == "conflicting" and "conflicting" or "plain"
  local layout = layouts[group][self.chosen[group]]
  local token = {}
  self.showing = token
  async(function()
    local bufs = {}
    for _, side in ipairs({ "a", "b", "c", "d" }) do
      if vim.tbl_contains(vim.iter(layout):flatten():totable(), side) then
        bufs[side] = self:buffer(entry.sides[side])
      end
    end
    if self.showing ~= token or not api.nvim_tabpage_is_valid(self.tab) then
      return
    end
    self:release()
    self:arrange(layout)
    for side, win in pairs(self.wins) do
      vim.wo[win].diff = false
      if api.nvim_win_get_buf(win) ~= bufs[side] then
        api.nvim_win_set_buf(win, bufs[side])
      end
    end
    if api.nvim_get_current_tabpage() ~= self.tab then
      return -- entering the tab page prepares the windows
    end
    self:acquire()
    local main = self.wins.b
    local key = ("%s:%s:%s"):format(entry.kind, entry.path, entry.commit and entry.commit.oid)
    local first = not self.seen[key]
    self.seen[key] = true
    local cursor = first and { 1, 0 } or api.nvim_win_get_cursor(main)
    for _, win in pairs(self.wins) do
      api.nvim_win_set_cursor(win, { math.min(cursor[1], api.nvim_buf_line_count(api.nvim_win_get_buf(win))), cursor[2] })
    end
    if first then
      if entry.kind == "conflicting" then
        M.jump_conflict(1)(self)
        api.nvim_win_call(main, function()
          vim.cmd("normal! zz")
        end)
      end
    end
    self:sync()
    if entry.kind == "conflicting" then
      self:watch_conflicts(entry, bufs.b)
    end
    self.opened = true
    self:announce()
  end)
end

function View:longest()
  local target, longest = nil, 0
  for _, win in ipairs(self:diff_wins()) do
    local lines = api.nvim_buf_line_count(api.nvim_win_get_buf(win))
    if lines > longest then
      target, longest = win, lines
    end
  end
  return target
end

--- Scroll the other windows to where the longest one is.
function View:sync()
  local win = self:longest()
  if win then
    api.nvim_win_call(win, function()
      local saved = vim.fn.winsaveview()
      vim.cmd.syncbind()
      vim.cmd("normal! 0") -- the scroll check after :syncbind is skipped once
      vim.cmd("normal! " .. vim.keycode("<c-e><c-y>"))
      vim.fn.winrestview(saved)
    end)
  end
end

-- Panel --------------------------------------------------------------------------------------

local panel_options = {
  relativenumber = false, number = false, list = false, winfixwidth = true, winfixheight = true, foldenable = false,
  spell = false, wrap = false, signcolumn = "yes", colorcolumn = "", foldmethod = "manual", foldcolumn = "0",
  scrollbind = false, cursorbind = false, diff = false, cursorline = true,
  winhighlight = "EndOfBuffer:DiffviewEndOfBuffer,Normal:DiffviewNormal,CursorLine:DiffviewCursorLine,"
    .. "WinSeparator:DiffviewWinSeparator,SignColumn:DiffviewNormal,StatusLine:DiffviewStatusLine,StatusLineNC:DiffviewStatusLineNC",
}

--- A scratch buffer for a panel.
function M.panel_buffer(name, filetype)
  local buf = api.nvim_create_buf(false, true)
  count = count + 1
  api.nvim_buf_set_name(buf, ("diffview:///panels/%d/%s"):format(count, name))
  vim.bo[buf].modifiable = false
  vim.bo[buf].undolevels = -1
  vim.bo[buf].filetype = filetype
  return buf
end

--- Open a panel as a split along an edge. size: columns on the left, rows at the bottom
function M.panel_window(buf, side, size, focus)
  -- Sized after the split, which first makes all windows equal.
  local win = api.nvim_open_win(buf, focus, { win = -1, split = side })
  if focus then
    vim.cmd.wincmd("=")
  end
  api[side == "left" and "nvim_win_set_width" or "nvim_win_set_height"](win, size)
  set_options(win, panel_options)
  return win
end

function View:open_panel(focus)
  if not valid(self.panel.win) then
    self.panel.win = M.panel_window(self.panel.buf, self.side, self.side == "left" and 35 or 16, false)
    if self.side == "left" and valid(self.wins.b) then
      api.nvim_win_call(self.wins.b, function()
        vim.cmd.wincmd("=")
      end)
    end
  end
  if focus then
    api.nvim_set_current_win(self.panel.win)
  end
end

function M.focus_panel(view)
  view:open_panel(true)
end

function M.previous_window()
  vim.cmd.wincmd({ "p", mods = { emsg_silent = true } })
end

function M.toggle_panel(view)
  if valid(view.panel.win) then
    view:spare_window() -- the tab page needs another one
    if view:in_panel() then
      M.previous_window()
    end
    api.nvim_win_close(view.panel.win, true)
  else
    view:open_panel(true)
  end
end

function View:in_panel()
  return api.nvim_get_current_win() == self.panel.win
end

--- Write lines of {text, highlight} segments; a line's .item is what the cursor is on there.
function M.draw(buf, lines)
  local text, marks = {}, {}
  for i, segs in ipairs(lines) do
    local col, parts = 0, {}
    for j, seg in ipairs(segs) do
      parts[j] = seg[1]
      if seg[2] then
        marks[#marks + 1] = { i - 1, col, { end_col = col + #seg[1], hl_group = seg[2] } }
      end
      col = col + #seg[1]
    end
    text[i] = table.concat(parts)
  end
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, text)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, m in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, ns, m[1], m[2], m[3])
  end
end

function View:render()
  if not api.nvim_buf_is_valid(self.panel.buf) then
    return
  end
  local win = valid(self.panel.win) and self.panel.win or nil
  local cursor = win and api.nvim_win_get_cursor(win)
  self.lines = self:panel_lines()
  M.draw(self.panel.buf, self.lines)
  if cursor then
    api.nvim_win_set_cursor(win, { math.min(cursor[1], #self.lines), 0 })
  end
end

--- What the panel's cursor is on.
function View:item()
  return valid(self.panel.win) and self.lines[api.nvim_win_get_cursor(self.panel.win)[1]].item or nil
end

--- Move the panel's cursor over n items; 0 takes it to the closest one.
function View:walk(n)
  if not valid(self.panel.win) then
    return
  end
  local line, rows, at = api.nvim_win_get_cursor(self.panel.win)[1], {}, 0
  for i, l in ipairs(self.lines) do
    if l.item then
      rows[#rows + 1] = i
      at = i <= line and #rows or at
    end
  end
  if #rows > 0 then
    if n < 0 and rows[at] ~= line then
      n = n + 1
    end
    api.nvim_win_set_cursor(self.panel.win, { rows[math.max(1, math.min(#rows, at + n))], 0 })
  end
end

--- Put the panel's cursor on an item.
function View:reveal(item)
  if valid(self.panel.win) then
    for i, l in ipairs(self.lines) do
      if l.item == item then
        api.nvim_win_set_cursor(self.panel.win, { i, 0 })
      end
    end
  end
end

--- "~/a/long/path" → "…/long/path"
function M.shorten(path, width)
  if vim.fn.strdisplaywidth(path) <= width then
    return path
  end
  local tail
  for i = 1, #path do
    if path:sub(i, i) == "/" and vim.fn.strdisplaywidth(path:sub(i)) + 1 <= width then
      tail = path:sub(i)
      break
    end
  end
  return "…" .. (tail or vim.fn.strcharpart(path, vim.fn.strchars(path) - width + 1))
end

local status_hl = {
  A = "Added", ["?"] = "Untracked", M = "Modified", R = "Renamed", C = "Copied", T = "TypeChange", U = "Unmerged",
  X = "Unknown", D = "Deleted", B = "Broken",
}

function M.status_hl(status)
  return "DiffviewStatus" .. (status_hl[status] or "Unknown")
end

--- Icon, name and counts of a file.
function View:file_segments(file, active)
  local icon, icon_hl = require("weld.icons").file(file.path)
  local segs = {
    { icon .. " ", icon_hl },
    { vim.fs.basename(file.path), active and "DiffviewFilePanelSelected" or "DiffviewFilePanelFileName" },
  }
  if file.adds then
    vim.list_extend(segs, {
      { " " .. file.adds, "DiffviewFilePanelInsertions" }, { ", " }, { tostring(file.dels), "DiffviewFilePanelDeletions" },
    })
  end
  return segs
end

-- Keys ---------------------------------------------------------------------------------------

--- Set keys {modes, lhs, fn, desc} in a buffer; returns the function that brings back the old ones.
function M.map(buf, keys)
  local undo = {}
  for _, key in ipairs(keys) do
    local modes, lhs, fn, desc = unpack(key)
    for mode in modes:gmatch(".") do
      local old = api.nvim_buf_call(buf, function()
        return vim.fn.maparg(lhs, mode, false, true)
      end)
      vim.keymap.set(mode, lhs, function()
        local view = M.current()
        if view then
          fn(view)
        end
      end, { buffer = buf, desc = desc, silent = true })
      undo[#undo + 1] = function()
        pcall(vim.keymap.del, mode, lhs, { buffer = buf })
        if old.buffer == 1 then
          vim.fn.mapset(old)
        end
      end
    end
  end
  return function()
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_call(buf, function()
        for _, fn in ipairs(undo) do
          fn()
        end
      end)
    end
  end
end

--- Open the file as it is on disk. how: "edit" (previous tab page), "split" or "tab"
local function go_to_file(how)
  return function(view)
    local file = view:file()
    if not file or not file.path then
      return
    end
    local path = view.repo.toplevel .. "/" .. file.path
    if not vim.uv.fs_stat(path) then
      dv.error(("File does not exist on disk: '%s'"):format(vim.fn.fnamemodify(path, ":.")))
      return
    end
    local cursor = file == view.entry and valid(view.wins.b) and api.nvim_win_get_cursor(view.wins.b)
    local tab
    if how == "edit" then
      local tabs = api.nvim_list_tabpages()
      table.insert(tabs, 1, tabs[vim.fn.tabpagenr("#")])
      tab = vim.iter(tabs):find(function(t)
        return not views[t]
      end)
    end
    if tab then
      api.nvim_set_current_tabpage(tab)
      vim.cmd.edit(vim.fn.fnameescape(path))
    elseif how == "split" then
      vim.cmd.new({ mods = { keepalt = true } })
      vim.bo.bufhidden = "wipe"
      vim.cmd.edit(vim.fn.fnameescape(path))
      -- It inherits the options of the diff window when the same file is there.
      for name in pairs(diff_options) do
        vim.cmd("setlocal " .. name .. "<")
      end
      vim.cmd("setlocal winbar<")
    else
      vim.cmd.tabedit(vim.fn.fnameescape(path))
    end
    if cursor then
      pcall(api.nvim_win_set_cursor, 0, cursor)
    end
  end
end

--- Scroll the longest diff window by a share of its height.
local function scroll(share)
  return function(view)
    local win = view:longest()
    if win then
      api.nvim_win_call(win, function()
        local n = math.max(1, math.floor(api.nvim_win_get_height(0) * math.abs(share) + 0.5))
        vim.cmd("normal! " .. n .. vim.keycode(share > 0 and "<c-e>" or "<c-y>"))
        vim.cmd.syncbind()
      end)
    end
  end
end

local function walk(n)
  return function(view)
    view:walk(n * vim.v.count1)
  end
end

local function next_file(n)
  return function(view)
    view:step(n * vim.v.count1)
  end
end

local function edge_file(last)
  return function(view)
    local files = view:files()
    if #files > 0 then
      view:select(files[last and #files or 1])
    end
  end
end

local function select_item(view)
  if view:item() then
    view:open_item(view:item())
  end
end

--- Show the commits of the open diff.
function M.commit_log(view)
  local range = view:log_range()
  if not range then
    dv.notify("Changes not committed yet. No log available for these changes.")
    return
  end
  async(function()
    local out, err = view.repo:git({ "log", "--first-parent", "--stat", range })
    if err then
      dv.error("Failed to open log!\n" .. err)
      return
    elseif out == "" then
      dv.notify("No log content available for these changes.")
      return
    end
    local buf = M.panel_buffer("commit_log", "git")
    vim.bo[buf].bufhidden = "wipe"
    M.draw(buf, vim.tbl_map(function(l)
      return { { l } }
    end, Repo.lines(out)))
    if valid(view.log_win) then
      api.nvim_win_set_buf(view.log_win, buf)
      api.nvim_set_current_win(view.log_win)
    else
      local width, height = math.min(100, vim.o.columns), math.min(24, vim.o.lines)
      view.log_win = api.nvim_open_win(buf, true, {
        relative = "editor", width = width, height = height, style = "minimal", border = "single", zindex = 50,
        col = math.floor((vim.o.columns - width) / 2), row = math.floor((vim.o.lines - height) / 2),
      })
      set_options(view.log_win, vim.tbl_extend("force", panel_options, { wrap = true, breakindent = true }))
    end
  end)
end

local share_keys = {
  { "n", "<tab>", next_file(1), "Open the diff for the next file" },
  { "n", "<s-tab>", next_file(-1), "Open the diff for the previous file" },
  { "n", "[F", edge_file(false), "Open the diff for the first file" },
  { "n", "]F", edge_file(true), "Open the diff for the last file" },
  { "n", "gf", go_to_file("edit"), "Open the file in the previous tabpage" },
  { "n", "<C-w><C-f>", go_to_file("split"), "Open the file in a new split" },
  { "n", "<C-w>gf", go_to_file("tab"), "Open the file in a new tabpage" },
  { "n", "<leader>e", M.focus_panel, "Bring focus to the file panel" },
  { "n", "<leader>b", M.toggle_panel, "Toggle the file panel" },
  { "n", "g<C-x>", M.cycle_layout, "Cycle available layouts" },
}

M.panel_keys = vim.list_extend({
  { "n", "j", walk(1), "Bring the cursor to the next file entry" },
  { "n", "<down>", walk(1), "Bring the cursor to the next file entry" },
  { "n", "k", walk(-1), "Bring the cursor to the previous file entry" },
  { "n", "<up>", walk(-1), "Bring the cursor to the previous file entry" },
  { "n", "<cr>", select_item, "Open the diff for the selected entry" },
  { "n", "o", select_item, "Open the diff for the selected entry" },
  { "n", "l", select_item, "Open the diff for the selected entry" },
  { "n", "<2-LeftMouse>", select_item, "Open the diff for the selected entry" },
  { "n", "<c-b>", scroll(-0.25), "Scroll the view up" },
  { "n", "<c-f>", scroll(0.25), "Scroll the view down" },
}, share_keys)

-- Conflicts ----------------------------------------------------------------------------------

--- The conflicts of the open file, and the one the cursor is in.
local function conflicts_at_cursor(view)
  local win = view.wins.b
  if not (view.entry and view.entry.kind == "conflicting" and valid(win)) then
    return {}
  end
  local list = dv.conflicts(api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false))
  local line = api.nvim_win_get_cursor(win)[1]
  return list, vim.iter(list):find(function(c)
    return line >= c.first and line <= c.last
  end), line
end

function M.jump_conflict(direction)
  return function(view)
    local list, _, line = conflicts_at_cursor(view)
    if #list == 0 then
      return
    end
    local target = direction > 0 and 1 or #list
    for i = direction > 0 and #list or 1, direction > 0 and 1 or #list, -direction do
      if direction > 0 and list[i].first > line or direction < 0 and list[i].last < line then
        target = i
      end
    end
    api.nvim_win_set_cursor(view.wins.b, { list[target].first, 0 })
    if api.nvim_get_current_win() ~= view.wins.b then
      view:sync()
    end
    api.nvim_echo({ { ("Conflict [%d/%d]"):format(target, #list) } }, false, {})
  end
end

--- Replace conflicts with the lines of a version, from the last to the first.
local function resolve(view, list, version)
  local win = view.wins.b
  local buf, line, last_col = api.nvim_win_get_buf(win), nil, nil
  for i = #list, 1, -1 do
    local c = list[i]
    local text = version == "all" and vim.iter({ c.ours, c.base, c.theirs }):flatten():totable() or c[version] or {}
    api.nvim_buf_set_lines(buf, c.first - 1, c.last, false, text)
    if line then
      line = line + #text - (c.last - c.first + 1)
    else
      line, last_col = c.first - 1 + #text, #(text[#text] or "")
    end
  end
  if line then
    api.nvim_win_set_cursor(win, { math.max(1, line), last_col })
    view:sync()
  end
end

local function choose(version)
  return function(view)
    local _, current = conflicts_at_cursor(view)
    resolve(view, { current }, version)
  end
end

local function choose_all(version)
  return function(view)
    local file = view:file()
    if file and file ~= view.entry and file.kind == "conflicting" then
      view:select(file)
      vim.wait(1000, function()
        return view.entry == file and view.undo ~= nil and api.nvim_buf_get_name(api.nvim_win_get_buf(view.wins.b)):sub(-#file.path) == file.path
      end, 10)
    end
    resolve(view, (conflicts_at_cursor(view)), version)
  end
end

--- Take the hunk under the cursor or selection from another window.
local function take(side)
  return function(view)
    local win = view.wins[side]
    if not valid(win) then
      return
    end
    local range = ""
    if vim.fn.mode():match("^[vV]") then
      local from, to = vim.fn.line("v"), vim.fn.line(".")
      range = ("%d,%d"):format(math.min(from, to), math.max(from, to))
      vim.cmd("normal! " .. vim.keycode("<esc>"))
    end
    vim.cmd(range .. "diffget " .. api.nvim_win_get_buf(win))
  end
end

--- Keep the count of conflicts left in the panel up to date.
function View:watch_conflicts(entry, buf)
  local function update()
    if api.nvim_buf_is_valid(buf) then
      self.conflicts[entry.path] = #dv.conflicts(api.nvim_buf_get_lines(buf, 0, -1, false))
      self:render()
    end
  end
  update()
  local pending = false
  local id = api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    buffer = buf,
    callback = function()
      if not pending then
        pending = true
        vim.defer_fn(function()
          pending = false
          update()
        end, 200)
      end
    end,
  })
  table.insert(self.undo, function()
    pcall(api.nvim_del_autocmd, id)
  end)
end

local all_keys = {
  { "n", "<leader>cO", choose_all("ours"), "Choose the OURS version of a conflict for the whole file" },
  { "n", "<leader>cT", choose_all("theirs"), "Choose the THEIRS version of a conflict for the whole file" },
  { "n", "<leader>cB", choose_all("base"), "Choose the BASE version of a conflict for the whole file" },
  { "n", "<leader>cA", choose_all("all"), "Choose all the versions of a conflict for the whole file" },
  { "n", "dX", choose_all("none"), "Delete the conflict region for the whole file" },
}

M.conflict_keys = vim.list_extend({
  { "n", "[x", M.jump_conflict(-1), "Go to the previous conflict" },
  { "n", "]x", M.jump_conflict(1), "Go to the next conflict" },
}, all_keys)

local view_keys = vim.iter({
  share_keys,
  {
    { "n", "[x", M.jump_conflict(-1), "In the merge-tool: jump to the previous conflict" },
    { "n", "]x", M.jump_conflict(1), "In the merge-tool: jump to the next conflict" },
    { "n", "<leader>co", choose("ours"), "Choose the OURS version of a conflict" },
    { "n", "<leader>ct", choose("theirs"), "Choose the THEIRS version of a conflict" },
    { "n", "<leader>cb", choose("base"), "Choose the BASE version of a conflict" },
    { "n", "<leader>ca", choose("all"), "Choose all the versions of a conflict" },
    { "n", "dx", choose("none"), "Delete the conflict region" },
  },
  all_keys,
}):flatten(1):totable()

local ours = { "nx", "2do", take("a"), "Obtain the diff hunk from the OURS version of the file" }
local theirs = { "nx", "3do", take("c"), "Obtain the diff hunk from the THEIRS version of the file" }
local base = { "nx", "1do", take("d"), "Obtain the diff hunk from the BASE version of the file" }

--- A window over the others with the keys of some groups {title, keys}; <cr> presses one.
function M.help(groups)
  local width, rows = 50, {}
  for _, group in ipairs(groups) do
    local keys = vim.tbl_filter(function(k)
      return k[1]:find("n") ~= nil
    end, group[2])
    table.sort(keys, function(x, y)
      return x[4] < y[4]
    end)
    vim.list_extend(rows, { {}, { title = group[1] }, { { ("%14s    CALLBACK"):format("KEYS"), "DiffviewFilePanelCounter" } } })
    for _, k in ipairs(keys) do
      width = math.max(width, 14 + 4 + #k[4] + 2)
      rows[#rows + 1] = { { ("%14s"):format(k[2]), "DiffviewSecondary" }, { " -> ", "DiffviewNonText" }, { k[4] }, item = k[2] }
    end
  end
  local function centred(text, hl)
    return { { (" "):rep(math.floor(width / 2 - vim.fn.strchars(text) / 2)) .. text, hl } }
  end
  table.insert(rows, 1, centred("Keymap Overview — <CR> To Use", "DiffviewFilePanelTitle"))
  for i, row in ipairs(rows) do
    rows[i] = row.title and centred(row.title, "Statement") or row
  end
  local buf = M.panel_buffer("DiffviewHelpPanel", "DiffviewHelp")
  vim.bo[buf].bufhidden = "wipe"
  M.draw(buf, rows)
  local height = math.min(#rows, vim.o.lines - 3)
  local previous = api.nvim_get_current_win()
  local win = api.nvim_open_win(buf, true, {
    relative = "editor", width = width, height = height, style = "minimal", border = "single", zindex = 50,
    col = math.floor((vim.o.columns - width) / 2), row = math.max(0, math.floor((vim.o.lines - #rows) / 2)),
  })
  set_options(win, vim.tbl_extend("force", panel_options, { signcolumn = "no" }))
  local function close()
    if valid(win) then
      api.nvim_win_close(win, true)
    end
  end
  api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = vim.schedule_wrap(close) })
  for _, lhs in ipairs({ "q", "<esc>" }) do
    vim.keymap.set("n", lhs, close, { buffer = buf, nowait = true, desc = "Close help menu" })
  end
  vim.keymap.set("n", "<cr>", function()
    local lhs = rows[api.nvim_win_get_cursor(win)[1]].item
    if lhs then
      close()
      api.nvim_set_current_win(previous)
      api.nvim_feedkeys(vim.keycode(lhs), "m", false)
    end
  end, { buffer = buf, nowait = true })
end

--- The keys for the diff windows ("view") or the panel, with the one that lists them.
function View:keys(where)
  local groups
  if where == "view" then
    local n = vim.tbl_count(self.wins)
    groups = {
      { "VIEW", view_keys },
      { "DIFF" .. n, n == 3 and { ours, theirs } or n == 4 and { base, ours, theirs } or {} },
    }
  else
    groups = { { self.title, self.own_keys } }
  end
  local help = { "n", "g?", function()
    M.help(groups)
  end, "Open the help panel" }
  groups[#groups] = { groups[#groups][1], vim.list_extend({ help }, groups[#groups][2]) }
  return vim.iter(groups):map(function(g)
    return g[2]
  end):flatten(1):totable()
end

-- Life ---------------------------------------------------------------------------------------

local function links(group)
  local function fg(name, bold)
    return { fg = api.nvim_get_hl(0, { name = name, link = false }).fg, bold = bold, default = true }
  end
  local hl = {
    DiffviewPrimary = fg("Function", true), DiffviewFilePanelTitle = fg("Function", true),
    DiffviewSecondary = fg("String"), DiffviewFilePanelCounter = fg("Identifier"), DiffviewDim1 = fg("Comment"),
    DiffviewFilePanelPath = fg("Comment"), DiffviewFilePanelFileName = fg("Normal"),
    DiffviewFilePanelInsertions = fg("diffAdded"), DiffviewFilePanelDeletions = fg("diffRemoved"),
  }
  for name, from in pairs({
    Added = "diffAdded", Untracked = "diffChanged", Modified = "diffChanged", Renamed = "diffChanged",
    Copied = "diffChanged", TypeChange = "diffChanged", Unmerged = "DiagnosticWarn", Unknown = "diffRemoved",
    Deleted = "diffRemoved", Broken = "diffRemoved",
  }) do
    hl["DiffviewStatus" .. name] = fg(from)
  end
  for name, link in pairs({
    Normal = "Normal", NonText = "NonText", CursorLine = "CursorLine", WinSeparator = "WinSeparator",
    EndOfBuffer = "EndOfBuffer", StatusLine = "StatusLine", StatusLineNC = "StatusLineNC",
    FilePanelRootPath = "DiffviewFilePanelTitle", FilePanelSelected = "Type", FilePanelConflicts = "DiagnosticSignWarn",
    FolderName = "Directory", FolderSign = "PreProc", Hash = "Identifier", Reference = "Function",
    ReflogSelector = "Special", StatusIgnored = "Comment", DiffAdd = "DiffAdd", DiffDelete = "DiffDelete",
    DiffChange = "DiffChange", DiffText = "DiffText",
  }) do
    hl["Diffview" .. name] = { link = link, default = true }
  end
  for name, spec in pairs(hl) do
    api.nvim_set_hl(0, name, spec)
  end
  return group
end

local function prepare()
  if M.group then
    return
  end
  M.group = links(api.nvim_create_augroup("weld_diffview", {}))
  local function on(event, fn)
    api.nvim_create_autocmd(event, { group = M.group, callback = fn })
  end
  on("ColorScheme", function()
    links()
  end)
  on("TabLeave", function()
    local view = M.current()
    if view then
      if not view.closing then
        emit("ViewLeave")
      end
      view:release()
    end
  end)
  on("TabEnter", function()
    local view = M.current()
    if view then
      if view.entry and not view.undo then
        view:acquire()
        view:announce()
      end
      emit("ViewEnter")
      view:outdated()
    end
  end)
  on("TabClosed", vim.schedule_wrap(function()
    for tab, view in pairs(views) do
      if not api.nvim_tabpage_is_valid(tab) then
        views[tab] = nil
        view:dispose()
        emit("ViewClosed")
      end
    end
  end))
  on("BufWritePost", vim.schedule_wrap(function()
    local view = M.current()
    if view then
      view:outdated()
    end
  end))
end

--- Open a view in a tab page of its own. v: repo, side, title, filetype, own_keys and the view's fields
function M.open(class, v)
  prepare()
  local view = setmetatable(v, class)
  view.wins, view.lines, view.buffers, view.seen, view.read, view.conflicts = {}, {}, {}, {}, {}, {}
  view.chosen = { plain = 1, conflicting = 1 }
  vim.cmd("tab split")
  view.tab = api.nvim_get_current_tabpage()
  views[view.tab] = view
  api.nvim_win_set_buf(0, view:null_buffer())
  view.panel = { buf = M.panel_buffer(view.buffer_name, view.filetype) }
  M.map(view.panel.buf, view:keys("panel"))
  view:render()
  view:open_panel()
  view:arrange(layouts.plain[1])
  api.nvim_set_current_win(view.wins.b) -- where closing the panel leads
  view:open_panel(true)
  emit("ViewPostLayout")
  emit("ViewOpened")
  emit("ViewEnter")
  view.stop = view.repo:on_update(function()
    if M.current() == view then -- entering the tab page does it otherwise
      view:outdated()
    end
  end)
  view:refresh()
  return view
end

function View:dispose()
  self.showing = nil
  self.stop()
  for _, buf in pairs(self.buffers) do
    if api.nvim_buf_is_valid(buf) and #vim.fn.win_findbuf(buf) == 0 then
      api.nvim_buf_delete(buf, { force = true })
    end
  end
  if api.nvim_buf_is_valid(self.panel.buf) then
    api.nvim_buf_delete(self.panel.buf, { force = true })
  end
  self.repo:unref()
end

--- Close the view of the current tab page.
function M.close()
  local view = M.current()
  if view then
    if #api.nvim_list_tabpages() == 1 then
      vim.cmd.tabnew()
    end
    if M.current() == view then
      emit("ViewLeave") -- while the windows are still there
      view.closing = true
    end
    vim.cmd.tabclose({ args = { tostring(api.nvim_tabpage_get_number(view.tab)) }, bang = true })
  end
end

return M
