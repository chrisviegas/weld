-- Derived from neogit (MIT, NeogitOrg)
-- Views: buffers drawn from a tree of nodes that know their fold, commit, file or hunk.
--
-- A line is {segs = {{text, hl}, ...}}; a block is {children = {...}}. Any node may carry:
--   line_hl, virt (right-aligned chunks), fold (tag), folded, on_open, context,
--   key (names the fold across renders), section, item, hunk, diff, oid, yank, ref, interactive
local M = {}

local api = vim.api
local look = require("weld.git.look")
local round = require("weld.round")
local ns = api.nvim_create_namespace("weld_neogit")
local ns_context = api.nvim_create_namespace("weld_neogit_context")
local ns_active = api.nvim_create_namespace("weld_neogit_active")

local View = {}
View.__index = View
M.View = View
M.views = {} -- by buffer

-- Windows ------------------------------------------------------------------------------------

local splits = {
  split = { split = "below" },
  split_below = { split = "below" },
  split_above = { split = "above" },
  split_above_all = { split = "above", win = -1 },
  split_below_all = { split = "below", win = -1 },
  vsplit = { split = "right" },
  vsplit_left = { split = "left" },
}

--- Show a buffer as neogit's `kind`, and return the window. float: title, hints and pill of a panel over the others
function M.window(buf, kind, float)
  local previous = api.nvim_get_current_win()
  if kind == "auto" then
    kind = vim.o.columns / 2 < 80 and "split" or "vsplit"
  end
  if splits[kind] and api.nvim_win_get_config(0).relative ~= "" then
    kind = "floating" -- a float can't be split
  end
  local win
  if kind == "tab" then
    vim.cmd("tab sb " .. buf)
    win = api.nvim_get_current_win()
  elseif kind == "replace" then
    api.nvim_win_set_buf(0, buf)
    win = api.nvim_get_current_win()
  elseif kind == "floating" then
    local width, height = math.floor(vim.o.columns * 0.8), math.floor(vim.o.lines * 0.7)
    win = look.float(buf, true, vim.tbl_extend("error", { width = width, height = height }, float or {}))
  elseif kind == "popup" or kind == "floating_console" then
    win = look.float(buf, true, vim.tbl_extend("error", {
      width = math.floor(vim.o.columns * 0.8),
      height = math.max(1, math.floor(vim.o.lines * 0.3)),
    }, float or {}))
  else
    win = api.nvim_open_win(buf, true, splits[kind] or splits.split)
  end
  vim.w[win].weld_neogit = { kind = kind, previous = previous }
  local wo = vim.wo[win][0]
  local page = api.nvim_win_get_config(win).relative == ""
  if page then
    wo.winhighlight = table.concat({
      "Normal:NeogitNormal", "Folded:NeogitFold", "SignColumn:NeogitSignColumn", "WinSeparator:NeogitWinSeparator",
      "CursorLineNr:NeogitCursorLineNr", "CursorLine:NeogitCursorLine", "WinBar:NeogitNormal", "WinBarNC:NeogitNormal",
    }, ",")
    wo.statuscolumn = ""
  end
  wo.number, wo.relativenumber = false, false
  wo.foldcolumn = "0"
  wo.signcolumn = page and "yes" or "no"
  wo.foldenable, wo.foldlevel, wo.foldminlines, wo.foldtext, wo.foldmethod = true, 99, 0, "", "manual"
  wo.fillchars = "eob: ,fold: "
  wo.list, wo.wrap, wo.spell, wo.colorcolumn = false, false, false, ""
  return win
end

--- Close a window opened by window().
function M.close_window(win, buf)
  if not api.nvim_win_is_valid(win) then
    return
  end
  local info = vim.w[win].weld_neogit or {}
  local previous = info.previous
  if info.kind == "replace" then
    local alt = vim.fn.bufnr("#")
    if alt > 0 and alt ~= buf and api.nvim_buf_is_loaded(alt) then
      api.nvim_win_set_buf(win, alt)
    else
      api.nvim_win_call(win, vim.cmd.enew)
    end
  elseif info.kind == "tab" and #api.nvim_list_tabpages() > 1 then
    vim.cmd.tabclose(api.nvim_tabpage_get_number(api.nvim_win_get_tabpage(win)))
  elseif not pcall(api.nvim_win_close, win, true) then
    vim.cmd("silent! bdelete! " .. buf) -- the last window
  end
  if previous and api.nvim_win_is_valid(previous) then
    api.nvim_set_current_win(previous)
  end
end

-- Nodes --------------------------------------------------------------------------------------

function M.line(segs, node)
  node = node or {}
  node.segs = segs
  return node
end

function M.block(children, node)
  node = node or {}
  node.children = children
  return node
end

function M.blank()
  return { segs = {} }
end

local function hunk_line_hl(line, width)
  if line:match("^..<<<<<<<") or line:match("^..|||||||") or line:match("^..=======") or line:match("^..>>>>>>>") then
    return "NeogitHunkMergeHeader"
  end
  local prefix = line:sub(1, width)
  return prefix:find("+", 1, true) and "NeogitDiffAdd" or prefix:find("-", 1, true) and "NeogitDiffDelete" or "NeogitDiffContext"
end

--- Info lines and hunks of a parsed diff.
function M.diff_nodes(diff)
  local out = {}
  for _, l in ipairs(diff.info) do
    out[#out + 1] = M.line({ { l } })
  end
  for _, h in ipairs(diff.hunks) do
    local width = #h.line:match("^@+") - 1
    local lines = { M.line({ { h.line } }, { line_hl = "NeogitHunkHeader" }) }
    for _, l in ipairs(h.lines) do
      lines[#lines + 1] = M.line({ { l } }, { line_hl = hunk_line_hl(l, width) })
    end
    out[#out + 1] = M.block(lines, { fold = "Hunk", hunk = h, key = h.hash, context = true })
  end
  return out
end

--- A whole file of a commit or of the staged changes.
function M.diff_node(diff)
  return M.block(
    { M.line({ { diff.kind .. " " .. diff.file } }, { line_hl = "NeogitDiffHeader" }), unpack(M.diff_nodes(diff)) },
    { fold = "Diff", diff = diff, context = true }
  )
end

--- One line per file of --stat; width pads the paths.
function M.overview(files, width)
  return vim.tbl_map(function(f)
    return M.line({
      { ("%-" .. (width or 0) .. "s"):format(f.path), "NeogitFilePath" },
      { ("  %5s  "):format(f.changes), "NeogitSubtleText" },
      { f.insertions, "NeogitDiffAdditions" },
      { f.deletions, "NeogitDiffDeletions" },
    }, { file = vim.trim(f.path) })
  end, files)
end

-- Highlighting inside changed lines ----------------------------------------------------------

local function tokens(s)
  local out, i = {}, 1
  while i <= #s do
    local _, j = s:find(s:sub(i, i):match("%w") and "^%w+" or "^%W+", i)
    out[#out + 1] = { i - 1, j }
    i = j + 1
  end
  return out
end

local function join_spans(spans, s)
  local out = {}
  for _, span in ipairs(spans) do
    local last = out[#out]
    if last and span[1] - last[2] == 1 and s:sub(last[2] + 1, last[2] + 1):match("[_.]") then
      last[2] = span[2]
    else
      out[#out + 1] = span
    end
  end
  return out
end

local function word_diff(old, new)
  if old == new or old == "" or new == "" then
    return
  end
  local a, b = tokens(old), tokens(new)
  local function text(list, s)
    return table.concat(vim.tbl_map(function(t)
      return s:sub(t[1] + 1, t[2])
    end, list), "\n") .. "\n"
  end
  local changed, old_spans, new_spans = 0, {}, {}
  for _, h in ipairs(vim.text.diff(text(a, old), text(b, new), { result_type = "indices", algorithm = "histogram" })) do
    changed = changed + h[2] + h[4]
    if h[2] > 0 then
      table.insert(old_spans, { a[h[1]][1], a[h[1] + h[2] - 1][2] })
    end
    if h[4] > 0 then
      table.insert(new_spans, { b[h[3]][1], b[h[3] + h[4] - 1][2] })
    end
  end
  if changed / (#a + #b) <= 0.6 then
    return join_spans(old_spans, old), join_spans(new_spans, new)
  end
end

local function highlight_words(buf, row, hunk)
  local lines, i = hunk.lines, 1
  while i <= #lines do
    local del = i
    while vim.startswith(lines[i] or "", "-") do
      i = i + 1
    end
    local add = i
    while vim.startswith(lines[i] or "", "+") do
      i = i + 1
    end
    for j = 0, math.min(add - del, i - add) - 1 do
      local old_spans, new_spans = word_diff(lines[del + j]:sub(2), lines[add + j]:sub(2))
      for at, spans in pairs({ [del + j] = old_spans or false, [add + j] = new_spans or false }) do
        for _, s in ipairs(spans or {}) do
          api.nvim_buf_set_extmark(buf, ns, row + at, s[1] + 1, {
            end_col = s[2] + 1,
            hl_group = at < add and "NeogitDiffDeleteInline" or "NeogitDiffAddInline",
            priority = 220,
          })
        end
      end
    end
    if i == del then
      i = i + 1
    end
  end
end

-- Views --------------------------------------------------------------------------------------

--- Open a view. o: name, kind, maps {n = {}, v = {}}, render(view) → nodes, header, context
--- (highlight the hunk under the cursor), title, hints and pill (of a float), on_close, wipe on hide always.
function M.open(o)
  local buf
  for _, b in ipairs(api.nvim_list_bufs()) do
    if vim.fs.basename(api.nvim_buf_get_name(b)) == o.name and M.views[b] then
      buf = b
    end
  end
  if buf then -- one of each, like neogit
    M.views[buf]:close()
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_delete(buf, { force = true })
    end
  end
  buf = api.nvim_create_buf(false, true)
  local self = setmetatable({ buf = buf, o = o, kind = o.kind, lines = {}, folds = {} }, View)
  M.views[buf] = self
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = false
  self.win = M.window(buf, o.kind, { title = o.title or o.header, hints = o.hints, pill = o.pill and function(row)
    return o.pill(self, row)
  end })
  self.kind = vim.w[self.win].weld_neogit.kind
  if o.cwd then
    api.nvim_win_call(self.win, function()
      vim.cmd.lcd({ vim.fn.fnameescape(o.cwd), mods = { silent = true } })
    end)
  end
  api.nvim_buf_set_name(buf, o.name)
  local wo = vim.wo[self.win][0]
  local page = api.nvim_win_get_config(self.win).relative == ""
  if page then
    wo.cursorline, wo.signcolumn = true, "no"
    wo.statuscolumn = "%{%v:lua.require'weld.neogit.ui'.statuscolumn()%}"
  end
  if o.header and page then
    local text = ("   " .. o.header):gsub("%%", "%%%%")
    text = text:gsub("<%a+>", "%%#NeogitFloatHeaderHighlight#%0%%#NeogitFloatHeader#")
    wo.winbar = "%#NeogitFloatHeader#" .. text
  end
  for mode, maps in pairs(o.maps or {}) do
    for lhs, fn in pairs(maps) do
      vim.keymap.set(mode == "v" and "x" or mode, lhs, function()
        fn(self)
        if mode == "v" and api.nvim_get_mode().mode:match("^[vV\22]") then
          api.nvim_feedkeys(vim.keycode("<esc>"), "nx", false)
        end
      end, { buffer = buf, nowait = true, silent = true })
    end
  end
  vim.bo[buf].filetype = o.ft or o.name
  if o.render then
    self:render()
  end
  local group = api.nvim_create_augroup("weld_neogit_" .. buf, {})
  if o.context then
    api.nvim_create_autocmd({ "CursorMoved", "WinScrolled", "BufEnter" }, {
      group = group,
      buffer = buf,
      callback = function()
        self:highlight_context()
      end,
    })
    api.nvim_create_autocmd("WinLeave", {
      group = group,
      buffer = buf,
      callback = function()
        if api.nvim_buf_is_valid(buf) then
          api.nvim_buf_clear_namespace(buf, ns_context, 0, -1)
        end
      end,
    })
  end
  for event, fn in pairs(o.autocmds or {}) do
    api.nvim_create_autocmd(event, { group = group, buffer = buf, callback = fn })
  end
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = buf,
    once = true,
    callback = function()
      M.views[buf] = nil
      api.nvim_del_augroup_by_id(group)
      if o.on_close then
        o.on_close(self)
      end
    end,
  })
  return self
end

--- The open view of that name in this tab page, if any.
function M.find(name)
  for buf, view in pairs(M.views) do
    if view.o.name == name and view:visible() then
      return view, buf
    end
  end
end

function View:valid()
  return M.views[self.buf] == self and api.nvim_buf_is_valid(self.buf)
end

function View:visible()
  return self:valid()
    and api.nvim_win_is_valid(self.win)
    and api.nvim_win_get_buf(self.win) == self.buf
    and api.nvim_win_get_tabpage(self.win) == api.nvim_get_current_tabpage()
end

function View:focus()
  if self:valid() and api.nvim_win_is_valid(self.win) then
    api.nvim_set_current_win(self.win)
  end
end

function View:close()
  if self:valid() then
    M.close_window(self.win, self.buf)
  end
end

--- Three cells at the left of a page: the mark of a closed section, and the end of the pill on the cursor's row.
function M.statuscolumn()
  local view = M.views[api.nvim_get_current_buf()]
  local lnum = vim.v.lnum
  if not view or vim.v.virtnum ~= 0 then
    return "   "
  end
  local closed = view.folds[lnum] == "Section" and vim.fn.foldclosed(lnum) ~= -1
  local mark = closed and "%#WeldFaint#›" or "%#NeogitNormal# "
  local line = view.lines[lnum]
  if vim.v.relnum == 0 and not (line and line.line_hl) then
    return mark .. "%#WeldPanelEdge#" .. round.LEFT .. "%#NeogitCursorLine# "
  end
  return mark .. "%#NeogitNormal#  "
end

-- The other end of the pill.
local pills, pill = api.nvim_create_namespace("weld_neogit_pill"), nil
api.nvim_set_decoration_provider(pills, {
  on_win = function(_, win, buf)
    local view = M.views[buf]
    if not view or view.win ~= win or api.nvim_win_get_config(win).relative ~= "" then
      return false
    end
    -- The three cells of statuscolumn(), not `textoff`: that one is unset while folds change.
    pill = { row = api.nvim_win_get_cursor(win)[1] - 1, col = api.nvim_win_get_width(win) - 3 - 1 }
    local line = view.lines[pill.row + 1]
    return line ~= nil and not line.line_hl
  end,
  on_line = function(_, _, buf, row)
    if row == pill.row then
      api.nvim_buf_set_extmark(buf, pills, row, 0, {
        ephemeral = true, virt_text = { { round.RIGHT, "WeldPanelEdge" } }, virt_text_win_col = pill.col,
        hl_mode = "replace", priority = 300,
      })
    end
  end,
})

local function fold_keys(node, prefix, visit)
  if node.key then
    prefix = prefix .. "\0" .. node.key
    visit(prefix, node)
  end
  for _, child in ipairs(node.children or {}) do
    fold_keys(child, prefix, visit)
  end
end

--- {[key path] = folded} of what is on screen now.
function View:fold_state()
  local state = {}
  if self.root then
    fold_keys(self.root, "", function(key, node)
      state[key] = node.folded or false
    end)
  end
  return state
end

--- Draw a new tree (o.render's by default), keeping folds that still exist.
function View:render(nodes)
  nodes = nodes or self.o.render(self)
  local root = M.block(nodes)
  local state = self:fold_state()
  fold_keys(root, "", function(key, node)
    if state[key] ~= nil then
      node.folded = state[key]
    end
  end)
  self.root = root
  self:draw()
end

--- Put the current tree in the buffer.
function View:draw()
  if not self:valid() then
    return
  end
  local lines, text, marks, folds, words = {}, {}, {}, {}, {}
  self.folds = {}
  local function walk(node, parent)
    node.parent = parent
    node.first = #lines + 1
    if node.segs then
      lines[#lines + 1] = node
      local row, col, parts = #lines - 1, 0, {}
      for _, seg in ipairs(node.segs) do
        local s = (seg[1] or ""):gsub("\n", "\0")
        parts[#parts + 1] = s
        if seg[2] and s ~= "" then
          marks[#marks + 1] = { row, col, { end_col = col + #s, hl_group = seg[2] } }
        end
        col = col + #s
      end
      text[#text + 1] = table.concat(parts)
      if node.line_hl then
        marks[#marks + 1] = { row, 0, { end_row = row + 1, hl_group = node.line_hl, hl_eol = true, priority = 190 } }
      end
      if node.virt then
        marks[#marks + 1] = { row, 0, { virt_text = node.virt, virt_text_pos = "right_align", hl_mode = "combine" } }
      end
    end
    for _, child in ipairs(node.children or {}) do
      walk(child, node)
    end
    node.last = #lines
    if node.hunk then
      words[#words + 1] = node
    end
    if node.fold and node.last >= node.first then
      folds[#folds + 1] = node
      self.folds[node.first] = node.fold
    end
  end
  walk(self.root)
  self.lines = lines
  vim.bo[self.buf].modifiable, vim.bo[self.buf].readonly = true, false
  api.nvim_buf_clear_namespace(self.buf, ns, 0, -1)
  local function fill()
    api.nvim_buf_set_lines(self.buf, 0, -1, false, text)
    for _, m in ipairs(marks) do
      if m[3].end_row and m[3].end_row >= #text then
        m[3].end_row, m[3].end_col = m[1], #text[m[1] + 1]
      end
      api.nvim_buf_set_extmark(self.buf, ns, m[1], m[2], m[3])
    end
    for _, node in ipairs(words) do
      highlight_words(self.buf, node.first - 1, node.hunk)
    end
  end
  if api.nvim_win_is_valid(self.win) and api.nvim_win_get_buf(self.win) == self.buf then
    api.nvim_win_call(self.win, function()
      local cursor, top = vim.fn.line("."), vim.fn.line("w0")
      for _ = 1, vim.wo.scrolloff do
        top = top + 1
        top = math.max(top, vim.fn.foldclosedend(top))
      end
      vim.cmd("silent! normal! zE")
      fill()
      -- Inner folds come first; each new fold is closed until told otherwise.
      for _, node in ipairs(folds) do
        vim.cmd(("%d,%dfold"):format(node.first, node.last))
        if not node.folded then
          vim.cmd(("%d,%dfoldopen"):format(node.first, node.last))
        end
      end
      -- Show the start again, and scroll only as far as it takes to see where the user was.
      vim.fn.winrestview({ topline = 1, lnum = 1, col = 0, leftcol = 0 })
      if vim.fn.line("$") > vim.fn.line("w$") and vim.o.lines >= vim.fn.line("$") then
        api.nvim_win_set_cursor(0, { math.min(top, #text), 0 })
        vim.fn.line("w0")
      end
      api.nvim_win_set_cursor(0, { math.min(cursor, math.max(1, #text)), 0 })
    end)
  else
    fill()
  end
  vim.bo[self.buf].modifiable, vim.bo[self.buf].readonly = false, true
  vim.bo[self.buf].modified = false
  if self.o.pill and api.nvim_win_is_valid(self.win) then
    look.move(self.win)
  end
  if self.o.context then
    self:highlight_context()
  end
end

--- The innermost node at a line (the cursor's by default) for which test(node) holds.
function View:at(test, lnum)
  local node = self.lines[lnum or api.nvim_win_get_cursor(self.win)[1]]
  while node and not test(node) do
    node = node.parent
  end
  return node
end

--- The innermost value of a field at the cursor.
function View:get(field, lnum)
  local node = self:at(function(n)
    return n[field] ~= nil
  end, lnum)
  return node and node[field], node
end

--- First and last line of the visual selection, or the cursor line twice.
function M.range()
  local a, b = vim.fn.line("v"), vim.fn.line(".")
  if not api.nvim_get_mode().mode:match("^[vV\22]") then
    a = b
  end
  return math.min(a, b), math.max(a, b), a <= b
end

--- Distinct values of a field over the selection, top to bottom.
function View:selected(field)
  local first, last = M.range()
  local out, seen = {}, {}
  for l = first, last do
    local v = self:get(field, l)
    if v and not seen[v] then
      seen[v] = true
      out[#out + 1] = v
    end
  end
  return out
end

--- Commits in the selection, oldest first (logs list the newest first).
function View:commits()
  return vim.iter(self:selected("oid")):rev():totable()
end

local function header(view, lnum)
  return view:at(function(n)
    return n.fold == "Diff" or n.fold == "Hunk"
  end, lnum)
end

--- To the start of this file or hunk, or of the one before.
function View:previous_header()
  local line = vim.fn.line(".")
  local node = header(self, line)
  if node and node.first == line and line > 1 then
    node = header(self, line - 1)
  end
  if node then
    api.nvim_win_set_cursor(0, { node.first, 0 })
    vim.cmd("normal! zt")
  end
end

function View:next_header()
  local node = header(self)
  if node then
    local line = node.fold == "Diff" and vim.fn.line(".") or node.last
    api.nvim_win_set_cursor(0, { math.min(line + 1, vim.fn.line("$")), 0 })
    vim.cmd("normal! zt")
  end
end

function View:toggle()
  local node = self:at(function(n)
    return n.fold
  end)
  if not node then
    return
  end
  if node.on_open then
    node.on_open(node, self)
  elseif pcall(vim.cmd, "normal! za") then
    node.folded = vim.fn.foldclosed(node.first) ~= -1
  end
end

function View:highlight_context()
  if not self:visible() then
    return
  end
  api.nvim_buf_clear_namespace(self.buf, ns_context, 0, -1)
  if api.nvim_get_current_win() ~= self.win then
    return
  end
  local cursor = api.nvim_win_get_cursor(self.win)[1]
  local context = self:at(function(n)
    return n.context
  end)
  if not context then
    return
  end
  local last_line = api.nvim_buf_line_count(self.buf)
  for l = math.max(context.first, vim.fn.line("w0", self.win)), math.min(context.last, vim.fn.line("w$", self.win)) do
    local hl = (self.lines[l].line_hl or "NeogitDiffContext") .. (l == cursor and "Cursor" or "Highlight")
    api.nvim_buf_set_extmark(self.buf, ns_context, l - 1, 0, {
      end_row = l < last_line and l or l - 1,
      end_col = l == last_line and #vim.fn.getbufoneline(self.buf, l) or 0,
      hl_group = hl,
      hl_eol = true,
      priority = 200,
      strict = false,
    })
  end
end

--- Highlight the commit that the commit view shows, in every list of commits.
function M.mark_active(oid)
  for buf, view in pairs(M.views) do
    if view.o.active and api.nvim_buf_is_valid(buf) then
      api.nvim_buf_clear_namespace(buf, ns_active, 0, -1)
      for i, node in ipairs(view.lines) do
        if oid and (node.oid == oid) then
          api.nvim_buf_set_extmark(buf, ns_active, i - 1, 0, {
            end_row = i, hl_group = "NeogitActiveItem", hl_eol = true, priority = 200, strict = false,
          })
        end
      end
    end
  end
end

return M
