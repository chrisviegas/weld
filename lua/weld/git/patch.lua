-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- :Gitsigns diff --patch: all files of a comparison below each other in one buffer, or in two.
local M = {}

local api = vim.api
local fn = vim.fn
local buffers = require("weld.git.buffers")
local compare = require("weld.git.compare")
local diffthis = require("weld.git.diffthis")
local git = require("weld.git")
local Hunks = require("weld.git.hunks")
local lineblame = require("weld.git.lineblame")
local preview = require("weld.git.preview")
local Repo = require("weld.git.repo")
local Tree = require("weld.git.tree")

local ns = api.nvim_create_namespace("gitsigns_diff_patch")
local ns_header = api.nvim_create_namespace("gitsigns_patch_header")
local ns_filler = api.nvim_create_namespace("gitsigns_patch_filler")
local ns_fold = api.nvim_create_namespace("gitsigns_patch_fold")

--- By buffer: {buf, win, side, peer, repo, rows, hunks, headers, folds, ...}. A row is a buffer line:
--- {text, file, source, lnum (in the source), hl, header, section, filler, no_nl_at_eof}.
local patch_panes = {}

--- Signs and the line number in the source of a row.
function M.statuscolumn(lnum, virtnum)
  local pane = patch_panes[api.nvim_get_current_buf()]
  local row = pane and pane.rows[lnum]
  local number = virtnum == 0 and row and row.lnum or ""
  return "%C%s%=" .. ("%" .. (vim.wo.numberwidth - 1) .. "s "):format(number)
end

local function pane_window(pane)
  local win = pane and pane.win
  if pane and win and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == pane.buf then
    return win
  end
end

--- The changes of a pane, shaped like hunks for navigation; greedy joins adjacent ones.
local function navigation_ranges(pane, target, greedy)
  local hunks = {}
  for _, range in ipairs(pane.hunks) do
    if target == "all" or (target == "staged") == (range.staged == true) then
      local last = range.start + range.count - 1
      local previous = hunks[#hunks]
      if greedy and previous and previous.vend + 1 == range.start then
        previous.vend = last
      else
        hunks[#hunks + 1] = { added = { start = range.start }, vend = last }
      end
    end
  end
  return hunks
end

--- The commit to blame; index and worktree text is blamed as an edit of HEAD instead.
local function blame_revision(source)
  local revision = source.revision
  return revision and not vim.startswith(revision, ":") and revision or nil
end

local function blame_row(repo, row)
  local source, lnum = row and row.source, row and row.lnum
  if not source or not lnum or source.filter or not vim.startswith(source.mode, "100") then
    return
  end
  local revision = blame_revision(source)
  local head = not revision and repo.head_oid or nil
  if not source.blame or source.blame_head ~= head then
    source.blame, source.blame_head = {}, head
  end
  local entries = source.blame
  if not entries[lnum] then
    local text = source.contents and table.concat(source.contents, "\n")
    entries[lnum] = require("weld.git.blame").run(repo, source.path, text, { revision = revision, lnum = lnum })[lnum]
  end
  return entries[lnum]
end

--- Bind q only while a full-file comparison window is current.
local function bind_backing_quit(shown)
  local group =
    api.nvim_create_augroup("gitsigns_patch_backing_" .. api.nvim_get_current_tabpage(), {})
  local mapped, restore
  local function enter()
    local win = api.nvim_get_current_win()
    if not restore and shown[win] == api.nvim_get_current_buf() then
      mapped = win
      restore = Tree.temporary_map("q", function()
        vim.cmd.tabclose({ mods = { hide = true } })
      end, "Close full file diff")
    end
  end

  local function leave()
    if restore then
      restore()
      mapped, restore = nil, nil
    end
  end

  api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, { group = group, callback = enter })

  api.nvim_create_autocmd({ "WinLeave", "BufLeave" }, {
    group = group,
    callback = function()
      if api.nvim_get_current_win() == mapped then
        leave()
      end
    end,
  })

  api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = vim.tbl_map(tostring, vim.tbl_keys(shown)),
    callback = function(args)
      local win = tonumber(args.match)
      if win == mapped then
        leave()
      end
      shown[win] = nil
      if not next(shown) then
        api.nvim_del_augroup_by_id(group)
      end
    end,
  })
  enter()
end

--- Follow a saved patch row through changes in the live backing buffer.
local function backing_lnum(source, buf, lnum)
  local lines = source.lines
  local live = api.nvim_buf_get_lines(buf, 0, -1, false)
  if not lines or #lines == 0 or vim.deep_equal(lines, live) then
    return lnum
  end

  local changes = vim.text.diff(
    table.concat(lines, "\n") .. "\n",
    table.concat(live, "\n") .. "\n",
    { result_type = "indices" }
  )

  local offset = 0
  for _, change in ipairs(changes) do
    local first, count, start, replacement = unpack(change)
    if count == 0 then
      if lnum <= first then
        break
      end
    elseif lnum < first then
      break
    elseif lnum < first + count then
      -- A removed line lands on the following line, subject to the buffer bounds.
      return replacement == 0 and start + 1 or start + math.min(lnum - first, replacement - 1)
    end
    offset = offset + replacement - count
  end
  return lnum + offset
end

--- Close a diff tab that failed to open and restore its source window.
local function close_failed_tab(tab, win)
  if not tab or not api.nvim_tabpage_is_valid(tab) then
    return
  end
  local restore_focus = api.nvim_get_current_tabpage() == tab
  vim.cmd.tabclose({ args = { tostring(api.nvim_tabpage_get_number(tab)) }, mods = { hide = true } })
  if restore_focus and api.nvim_win_is_valid(win) then
    api.nvim_set_current_win(win)
  end
end

--- Record the new tab before user TabNew and TabNewEntered hooks run.
local function open_diff_tab(keepalt)
  local win = api.nvim_get_current_win()
  local tabs = api.nvim_list_tabpages()
  local tab
  local record_tab = api.nvim_create_autocmd("WinNew", {
    callback = function()
      local current = api.nvim_get_current_tabpage()
      if not vim.tbl_contains(tabs, current) then
        tab = current
        return true
      end
    end,
  })
  local ok, err = pcall(vim.cmd.tabnew, { mods = { keepalt = keepalt } })
  if not tab then
    api.nvim_del_autocmd(record_tab)
  end
  if not ok then
    close_failed_tab(tab, win)
    error(err, 0)
  end
  return tab or api.nvim_get_current_tabpage()
end

--- Populate the new tab with the two sides of a native diff.
local function show_backing_diff(row, file, old, new, gutter)
  local mods = { keepalt = true }
  local right = api.nvim_get_current_win()
  vim.bo.bufhidden = "wipe"
  vim.cmd.buffer({ args = { tostring(new) }, mods = mods })
  vim.cmd.diffsplit({
    api.nvim_buf_get_name(old),
    magic = { file = false, bar = false },
    mods = { vertical = true, split = "aboveleft", keepalt = true },
  })
  local left = api.nvim_get_current_win()
  api.nvim_set_current_win(right)
  vim.cmd.diffupdate({ mods = mods })

  for _, win in ipairs({ left, right }) do
    for name, value in pairs(gutter) do
      api.nvim_set_option_value(name, value, { win = win, scope = "local" })
    end
    -- Start with the whole file visible. Native fold commands can close its context.
    vim.wo[win].foldlevel = 99
  end

  local on_old = row.source == file.old
    or (
      not row.source and (file.new.kind == "missing" or (file.new.lines and #file.new.lines == 0))
    )
  local win = on_old and left or right
  local source = on_old and file.old or file.new
  local buf = on_old and old or new
  local lnum = backing_lnum(source, buf, row.lnum or source.first_change or 1)
  api.nvim_set_current_win(win)
  local count = api.nvim_buf_line_count(buf)
  api.nvim_win_set_cursor(win, { math.max(1, math.min(lnum, count)), 0 })
  vim.cmd.normal({ "zz", bang = true })
  bind_backing_quit({ [left] = old, [right] = new })
end

local function retain_backing_buffer(repo, source, retained)
  local ref = buffers.open(repo, source, true)
  if ref then
    retained[#retained + 1] = ref
    return ref.buf
  end
end

--- Editable index buffers can reload through BufReadCmd when opened.
local function backing_buffer_available(buf)
  return api.nvim_buf_is_loaded(buf)
    or (api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == "acwrite")
end

local function open_backing_diff(repo, row, gutter)
  local file = row.file
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  local lnum = api.nvim_win_get_cursor(win)[1]
  local retained = {}
  local tab

  repo:ref()
  local ok, err = pcall(function()
    local old = retain_backing_buffer(repo, file.old, retained)
    local new = old and retain_backing_buffer(repo, file.new, retained)
    if
      old
      and new
      and backing_buffer_available(old)
      and backing_buffer_available(new)
      and api.nvim_get_current_win() == win
      and api.nvim_get_current_buf() == buf
      and api.nvim_win_get_cursor(win)[1] == lnum
    then
      tab = open_diff_tab(true)
      show_backing_diff(row, file, old, new, gutter)
    end
  end)
  repo:unref()
  for _, ref in ipairs(retained) do
    ref:release()
  end
  if not ok then
    close_failed_tab(tab, win)
    error(err, 0)
  end
end

local function append_shared_row(rows, old_rows, row)
  rows[#rows + 1] = row
  if old_rows then
    old_rows[#old_rows + 1] = row
  end
end

local function append_source_rows(rows, file, capture, first, count, height, hl)
  local source = capture.source
  for i = 0, (height or count) - 1 do
    local lnum = first + i
    local text = i < count and capture.lines[lnum]
    if text then
      rows[#rows + 1] = { text = text, source = source, lnum = lnum, file = file, hl = hl }
      capture.projected[lnum] = #rows
    elseif height then
      rows[#rows + 1] = { text = "", file = file, filler = true, hl = "DiffDelete" }
    end
  end
end

local function add_rows(rows, section, projected_hunks, old_rows)
  local file = section.file
  if file.section_label then
    -- The section banner must stay outside the file fold.
    append_shared_row(rows, old_rows, { text = "", section = file.section_label })
  end
  local header = #rows + 1
  local folds = {}
  local content = section.content
  if not content then
    append_shared_row(rows, old_rows, {
      text = file.error or "Binary files differ",
      file = file,
      hl = file.error and "DiagnosticError" or "Comment",
    })
    return header, folds
  end

  -- In split view each block has the same height in both panes. In unified
  -- view the removed lines precede the replacements in the same buffer.
  local old_line, new_line = 1, 1
  local function add_block(old_count, new_count, changed)
    local old_hl = changed and "DiffDelete" or nil
    local new_hl = changed and (old_count == 0 and "DiffAdd" or "DiffChange") or nil
    if old_rows then
      local height = math.max(old_count, new_count)
      append_source_rows(old_rows, file, content.old, old_line, old_count, height, old_hl)
      append_source_rows(rows, file, content.new, new_line, new_count, height, new_hl)
    else
      if changed then
        append_source_rows(rows, file, content.old, old_line, old_count, nil, old_hl)
      end
      append_source_rows(rows, file, content.new, new_line, new_count, nil, new_hl)
    end
    old_line, new_line = old_line + old_count, new_line + new_count
  end

  --- Append the context before the next hunk, or the remaining lines at EOF.
  --- Start at old_line and new_line and advance both to their exclusive bounds.
  --- In split view, 'iblank' can leave blank-line edits inside a context block.
  --- Diff the block again to place filler at those edits and keep matching lines
  --- aligned. The ignored edits remain part of the context.
  local function add_context(old_end, new_end)
    local opts = content.alignment_opts
    if opts and old_line < old_end and new_line < new_end then
      local old_start, new_start = old_line, new_line
      local before = table.concat(content.old.comparison, "\n", old_start, old_end - 1) .. "\n"
      local after = table.concat(content.new.comparison, "\n", new_start, new_end - 1) .. "\n"
      if before ~= after then
        for _, range in ipairs(vim.text.diff(before, after, opts)) do
          local rstart, rcount, astart, acount = unpack(range)
          -- An empty range starts after the reported line.
          local old_blank = old_start + rstart - (rcount == 0 and 0 or 1)
          local new_blank = new_start + astart - (acount == 0 and 0 or 1)
          add_block(old_blank - old_line, new_blank - new_line)
          add_block(rcount, acount)
        end
      end
    end
    add_block(old_end - old_line, new_end - new_line)
  end

  local context = (tonumber(vim.o.diffopt:match("context:(%d+)")) or 6)
  -- Keep the first content row outside context folds so it can toggle the file fold.
  local fold_start = header + 1
  for _, hunk in ipairs(content.hunks) do
    local added, removed = hunk.added, hunk.removed
    local old_start = removed.start + (removed.count == 0 and 1 or 0)
    local new_start = added.start + (added.count == 0 and 1 or 0)
    add_context(old_start, new_start)
    local first = #rows + 1
    if fold_start + 1 < first - context then
      folds[#folds + 1] = { fold_start, first - context - 1 }
    end
    add_block(removed.count, added.count, true)
    if removed.no_nl_at_eof then
      local old = old_rows or rows
      local lnum = content.old.projected[removed.start + removed.count - 1]
      local row = old[lnum]
      row.no_nl_at_eof = true
    end
    if added.no_nl_at_eof then
      local lnum = content.new.projected[added.start + added.count - 1]
      local row = rows[lnum]
      row.no_nl_at_eof = true
    end
    fold_start = #rows + context + 1
    -- The changed rows include both sides in a unified patch, or alignment in a split.
    projected_hunks[#projected_hunks + 1] =
      { start = first, count = #rows - first + 1, staged = file.staged }
  end
  add_context(#content.old.lines + 1, #content.new.lines + 1)
  if fold_start < #rows then
    folds[#folds + 1] = { fold_start, #rows }
  end
  if #rows < header then
    -- An empty file still needs a row to anchor its header and file fold.
    append_shared_row(rows, old_rows, { text = "", file = file })
  end
  return header, folds
end

local function project_inline(buf, capture, start, regions)
  for _, region in ipairs(regions) do
    local line, _, first, last = unpack(region)
    local row = capture.projected[start + line - 1]
    if row and last > first then
      api.nvim_buf_set_extmark(buf, ns, row - 1, first, { end_col = last, hl_group = "DiffText", priority = 200 })
    end
  end
end

local function project_syntax(buf, capture)
  for lnum, line in ipairs(capture.syntax) do
    local row = capture.projected[lnum]
    for _, m in ipairs(row and line.marks or {}) do
      api.nvim_buf_set_extmark(buf, ns, row - 1, m[1], { end_col = m[2], hl_group = m[3], priority = m[4] })
    end
  end
end

--- Signs are where the buffer of the file has them; deletions are on the first removed line.
local function project_signs(buf, old_buf, section, staged)
  local hunks, placed = section.hunks, {}
  for i, hunk in ipairs(hunks) do
    for _, sign in ipairs(Hunks.calc_signs(hunks[i - 1], hunk, hunks[i + 1], 1, math.huge)) do
      local target, row = buf, section.new.projected[sign.lnum]
      if not row then
        target, row = old_buf, section.old.projected[hunk.removed.start]
      end
      local key = row and target .. ":" .. row
      if key and not placed[key] then
        placed[key] = true
        git.place_sign(target, staged, sign.type, row)
      end
    end
  end
end

--- Highlight the rows of a section. Without a split both panes are the same.
local function decorate(old_pane, new_pane, section, staged)
  local old, new = old_pane.buf, new_pane.buf
  if not api.nvim_buf_is_valid(old) or not api.nvim_buf_is_valid(new) then
    return
  end
  project_syntax(old, section.old)
  project_syntax(new, section.new)
  for _, hunk in ipairs(section.hunks) do
    local removed, added = hunk.removed, hunk.added
    -- Of the displayed text, which lacks the BOM and CRs that the hunks have.
    local rems, adds = Hunks.word_diff(
      vim.list_slice(section.old.lines, removed.start, removed.start + removed.count - 1),
      vim.list_slice(section.new.lines, added.start, added.start + added.count - 1)
    )
    project_inline(old, section.old, removed.start, rems)
    project_inline(new, section.new, added.start, adds)
  end
  project_signs(new, old, section, staged)
end

local function section_topfill(lnum)
  -- The first banner uses the winbar as its top padding.
  return lnum == 1 and 1 or 2
end

local function file_topfill(lnum)
  -- The first file uses the winbar for its top separator.
  return lnum == 1 and 2 or 3
end

--- Find the first header at or after lnum in the ordered list.
local function header_index(headers, lnum)
  local low, high = 1, #headers + 1
  while low < high do
    local mid = math.floor((low + high) / 2)
    if headers[mid] < lnum then
      low = mid + 1
    else
      high = mid
    end
  end
  return low
end

local function set_header_lines(buf, lnum, row)
  local blank = { { "", "Normal" } }
  local lines
  if row.section then
    -- The real anchor provides the bottom padding of the section banner.
    lines = { { { row.section.title, row.section.line_hl or "Title" } } }
    if section_topfill(lnum) > 1 then
      table.insert(lines, 1, blank)
    end
  else
    lines = { { { row.file.title, "Title" } }, blank }
    if file_topfill(lnum) > 2 then
      table.insert(lines, 1, blank)
    end
  end
  api.nvim_buf_set_extmark(buf, ns_header, lnum - 1, 0, {
    virt_lines = lines,
    virt_lines_above = true,
  })
end

local function headings_in_window(pane, win)
  local info = fn.getwininfo(win)[1]
  local width = info.width - 1 -- Leave the native fold marker visible.
  if width < 1 then
    return
  end
  local pos = api.nvim_win_get_position(win)
  local bottom = pos[1] + info.height
  local indent = math.max(0, info.textoff - 2)
  local view = fn.winsaveview()
  local headings = {}
  local top = pane.rows[view.topline]
  if
    top
    and top.file
    and (not top.header or (view.topfill < 2 and fn.foldclosed(view.topline) == -1))
  then
    headings[0] = { label = top.file, row = pos[1], width = width, indent = indent }
  end

  -- Leave the winbar clear when it already holds the sticky title.
  local first_separator_row = pos[1] + (headings[0] and 1 or 0)

  local function screen_row(lnum)
    local height = api.nvim_win_text_height(win, {
      start_row = (view.topline - 1),
      start_vcol = view.skipcol,
      end_row = lnum - 1,
      end_vcol = 0,
    }).all
    return pos[1] + 1 + view.topfill + height
  end

  local headers = pane.headers
  for i = header_index(headers, view.topline), #headers do
    local lnum = headers[i]
    -- The section banner can appear before its anchor and the first file.
    if lnum > info.botline + 2 then
      break
    end
    local file = pane.rows[lnum].file
    local fold = fn.foldclosed(lnum)
    local folded = fold == lnum
    if fold == -1 or folded then
      local row = screen_row(lnum) - (folded and 0 or 2)
      if row > pos[1] and row <= bottom then
        headings[lnum] = {
          label = file,
          row = row,
          width = width,
          above = not folded and row > first_separator_row,
          below = not folded and row < bottom,
          indent = indent,
        }
      end
    end
    local anchor = lnum - 1
    if file.section_label and anchor >= view.topline and fn.foldclosed(anchor) == -1 then
      local section_row = screen_row(anchor) - 1
      if section_row >= pos[1] and section_row <= bottom then
        headings[-lnum] = {
          label = file.section_label,
          row = section_row,
          width = width,
          above = section_row > pos[1],
          below = section_row < bottom,
        }
      end
    end
  end
  return { col = pos[2], width = info.width, headings = headings }
end

local function visible_headings(pane)
  local win = pane_window(pane)
  if win then
    return api.nvim_win_call(win, function()
      return headings_in_window(pane, win)
    end)
  end
end

local function highlight_heading(buf, row, label, indent)
  api.nvim_buf_set_extmark(buf, ns_header, row, 0, {
    end_col = indent + (label.status_col or #label.title),
    hl_group = label.line_hl or "Title",
    line_hl_group = label.line_hl,
    virt_text = #label.stats > 0 and label.stats or nil,
    virt_text_pos = "right_align",
    hl_mode = label.line_hl and "combine" or nil,
  })
  if label.status_col then
    api.nvim_buf_set_extmark(buf, ns_header, row, indent + label.status_col, {
      end_col = indent + #label.title,
      hl_group = "Comment",
    })
  end
end

local function render_heading(buf, heading)
  local label = heading.label
  local indent = heading.indent or 0

  if indent > 0 then
    local text_width = fn.strdisplaywidth(label.title)
    for _, chunk in ipairs(label.stats) do
      text_width = text_width + fn.strdisplaywidth(chunk[1])
    end
    indent = math.min(indent, math.max(0, heading.width - text_width))
  end

  local separator = ""
  if (heading.above or heading.below) and not label.line_hl then
    separator = string.rep("─", heading.width)
  end

  local lines = {}
  if heading.above then
    lines[1] = separator
  end

  local title_row = #lines
  lines[title_row + 1] = string.rep(" ", indent) .. label.title
  if heading.below then
    lines[#lines + 1] = separator
  end

  vim.bo[buf].modifiable = true
  api.nvim_buf_clear_namespace(buf, ns_header, 0, -1)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  for row = 0, #lines - 1 do
    if row ~= title_row then
      api.nvim_buf_set_extmark(buf, ns_header, row, 0, {
        end_col = #separator,
        hl_group = label.line_hl or "WinSeparator",
        line_hl_group = label.line_hl,
      })
    end
  end
  highlight_heading(buf, title_row, label, indent)
  vim.bo[buf].modifiable = false
end

local function heading_config(col, heading, opts)
  local above = heading.above and 1 or 0
  local height = (1 + above + (heading.below and 1 or 0))

  opts = opts or {}
  opts.relative = "editor"
  opts.row = heading.row - above
  opts.col = col + 1
  opts.width = heading.width
  opts.height = height
  return opts
end

local function show_heading(float, col, heading)
  if float and api.nvim_win_is_valid(float.win) then
    local previous = float.heading
    local layout_changed = previous.width ~= heading.width
      or previous.above ~= heading.above
      or previous.below ~= heading.below

    if layout_changed or previous.row ~= heading.row or float.col ~= col then
      api.nvim_win_set_config(float.win, heading_config(col, heading))
    end

    -- File and section labels are immutable once added to the view.
    if layout_changed or previous.label ~= heading.label or previous.indent ~= heading.indent then
      render_heading(api.nvim_win_get_buf(float.win), heading)
    end

    float.col = col
    float.heading = heading
    return float
  end

  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"

  local win = api.nvim_open_win(
    buf,
    false,
    heading_config(col, heading, {
      style = "minimal",
      border = "none",
      focusable = false,
      mouse = false,
      noautocmd = true,
      zindex = 20,
    })
  )

  vim.wo[win].wrap = false
  vim.wo[win].winblend = 0
  vim.wo[win].winhighlight = "NormalFloat:Normal"
  render_heading(buf, heading)
  return { win = win, col = col, heading = heading }
end

local function update_headings(pane, view)
  local windows = pane.header_windows
  for lnum, float in pairs(windows) do
    if not view or not view.headings[lnum] then
      if api.nvim_win_is_valid(float.win) then
        api.nvim_win_close(float.win, true)
      end
      windows[lnum] = nil
    end
  end
  if view then
    for lnum, heading in pairs(view.headings) do
      windows[lnum] = show_heading(windows[lnum], view.col, heading)
    end
  end
end

local function refresh_headings(pane)
  local peer = pane.peer
  local right = visible_headings(pane)
  local left = peer and visible_headings(peer)
  if left and right and left.col + left.width + 1 == right.col then
    for lnum, heading in pairs(left.headings) do
      local match = right.headings[lnum]
      if
        match
        and heading.label == match.label
        and heading.row == match.row
        and heading.above == match.above
        and heading.below == match.below
      then
        heading.width = heading.width + 1 + right.width
        right.headings[lnum] = nil
      end
    end
  end
  if peer then
    update_headings(peer, left)
  end
  update_headings(pane, right)
end

--- Align the visible rows without changing focus or the peer's horizontal scroll.
local function align_view(from, to)
  local src = api.nvim_win_call(from, fn.winsaveview)
  api.nvim_win_call(to, function()
    local view = fn.winsaveview()
    if view.topline == src.topline and view.topfill == src.topfill then
      return
    end
    view.topline, view.topfill = src.topline, src.topfill
    if view.lnum ~= src.lnum then
      view.lnum, view.col, view.coladd = src.lnum, 0, 0
    end
    fn.winrestview(view)
  end)
end

api.nvim_create_autocmd("WinScrolled", {
  callback = function()
    local current = api.nvim_get_current_win()
    -- Several windows can scroll or resize in one event.
    for id, change in pairs(vim.v.event) do
      local win = tonumber(id)
      if win and (change.topline ~= 0 or change.topfill ~= 0) and api.nvim_win_is_valid(win) then
        local pane = patch_panes[api.nvim_win_get_buf(win)]
        local peer = pane_window(pane and pane.peer)
        if peer and pane.win == win then
          local peer_change = vim.v.event[tostring(peer)]
          local follow_peer = current == peer or (current ~= win and pane.side == "old")
          if
            peer_change
            and (peer_change.topline ~= 0 or peer_change.topfill ~= 0)
            and follow_peer
          then
            align_view(peer, win)
          else
            align_view(win, peer)
          end
          return
        end
      end
    end
  end,
})

local function read_fold_states(folds)
  local closed = {}
  for _, range in ipairs(folds) do
    local first = range[1]
    local fold = fn.foldclosed(first)
    if fold < 0 or fold == first then
      closed[first] = fold == first
    end
  end
  return closed
end

local function restore_fold_states(folds, closed)
  for _, range in ipairs(folds) do
    local first = range[1]
    local want = closed[first]
    if want ~= nil and want ~= (fn.foldclosed(first) == first) then
      if want then
        vim.cmd.foldclose({ range = { first } })
      else
        vim.cmd.foldopen({ range = { first } })
      end
    end
  end
end

--- Mirror the visible fold states, including folds changed by native motions.
local function sync_folds(pane)
  local win = pane_window(pane)
  local peer = pane.peer
  local other = pane_window(peer)
  if not win or not peer or not other then
    return
  end

  local enabled, level = vim.wo[win].foldenable, vim.wo[win].foldlevel
  local closed = enabled
      and api.nvim_win_call(win, function()
        return read_fold_states(pane.folds)
      end)
    or {}

  if
    vim.deep_equal(closed, pane.closed)
    and enabled == vim.wo[other].foldenable
    and level == vim.wo[other].foldlevel
  then
    return
  end
  pane.closed = closed

  api.nvim_win_call(other, function()
    local view = fn.winsaveview()
    if vim.wo.foldlevel ~= level then
      vim.wo.foldlevel = level
    end
    if vim.wo.foldenable ~= enabled then
      vim.wo.foldenable = enabled
    end
    restore_fold_states(pane.folds, closed)
    fn.winrestview(view)
  end)
  peer.closed = closed
  align_view(win, other)
end

local function refresh_after_redraw(owner, win)
  owner.redraw_pending = nil
  if
    not api.nvim_win_is_valid(win)
    or api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage()
  then
    return
  end
  local active = patch_panes[api.nvim_get_current_buf()]
  if active and (active == owner or active == owner.peer) then
    sync_folds(active)
  end
  refresh_headings(owner)
end

-- Refresh after redraw so folds, scroll and resize use the current viewport.
api.nvim_set_decoration_provider(ns_fold, {
  on_win = function(_, win, buf)
    local pane = patch_panes[buf]
    if not pane or win ~= pane.win then
      return false
    end
    local char = vim.wo[win].fillchars:match("diff:(.*)") or "-"
    pane.filler_text = fn.strcharpart(char, 0, 1):rep(api.nvim_win_get_width(win))
    local owner = pane.side == "old" and pane.peer or pane
    if not owner.redraw_pending then
      owner.redraw_pending = true
      vim.schedule(function()
        refresh_after_redraw(owner, win)
      end)
    end
    return true
  end,

  on_line = function(_, _, buf, line)
    local pane = patch_panes[buf]
    local row = pane.rows[line + 1]
    if row and row.filler then
      api.nvim_buf_set_extmark(buf, ns_filler, line, 0, {
        virt_text = { { pane.filler_text, "DiffDelete" } },
        virt_text_win_col = 0,
        ephemeral = true,
      })
    end
  end,
})

--- Put a file header and its section banner at the top of the current pane.
local function show_file_header(pane, lnum)
  local row = pane.rows[lnum]
  local file = row.file
  local folded = fn.foldclosed(lnum) == lnum
  local topline = file.section_label and lnum - 1 or lnum
  local topfill = file.section_label and section_topfill(topline)
    or (folded and 0 or file_topfill(lnum))
  fn.winrestview({ lnum = lnum, col = 0, topline = topline, topfill = topfill })
end

--- Align both patch panes at a file or hunk, without entering either window.
local function reveal_row(pane, win, lnum, foldopen, top)
  local function reveal(target)
    api.nvim_win_call(target, function()
      if foldopen then
        vim.cmd.normal({ "zv", bang = true })
      end
      if top then
        show_file_header(pane, lnum)
      end
    end)
  end

  reveal(win)
  local peer = pane.peer
  local other = pane_window(peer)
  if peer and other and win == pane.win then
    if not top then
      api.nvim_win_set_cursor(other, { lnum, 0 })
    end
    reveal(other)
    align_view(win, other)
  end
end

local function configure_pane_window(pane, digits)
  vim.wo.foldmethod = "manual"
  vim.wo.foldenable = true
  vim.wo.foldtext = ""
  vim.wo.foldminlines = 0
  vim.wo.foldcolumn = "1"

  -- Show source line numbers beside the sign column.
  vim.wo.signcolumn = "yes"
  vim.wo.number = false
  vim.wo.relativenumber = false
  vim.wo.numberwidth = digits + 1
  vim.wo.statuscolumn =
    [[%{%v:lua.require'weld.git.patch'.statuscolumn(v:lnum, v:virtnum)%}]]

  -- Reserve a row for the sticky float above the buffer text.
  vim.wo.winbar = " "
  vim.opt_local.winhighlight:append({ WinBar = "Normal", WinBarNC = "Normal" })

  local first = pane.headers[1]
  if first then
    show_file_header(pane, first)
  else
    api.nvim_win_set_cursor(pane.win, { 1, 0 })
  end
end

local function jump_file_header(pane, step)
  local current = api.nvim_get_current_win()
  local lnum = api.nvim_win_get_cursor(current)[1]
  local headers = pane.headers
  local first = step > 0 and header_index(headers, lnum + 1) or header_index(headers, lnum) - 1
  local offset = step * (vim.v.count1 - 1)
  local index = math.max(1, math.min(#headers, first + offset))
  local target = headers[index]
  if target and (target - lnum) * step > 0 then
    reveal_row(pane, current, target, false, true)
  end
end

local function backing_diff_row(pane, lnum)
  local row = pane.rows[lnum]
  if row and row.header and fn.foldclosed(lnum) == lnum then
    -- Open a closed file at its first change.
    return { text = "", file = row.file }
  elseif pane.peer and row and row.filler then
    return pane.peer.rows[lnum]
  end
  return row
end

local function setup_pane(pane, win, digits, gutter)
  local buf = pane.buf
  pane.win = win

  api.nvim_win_call(win, function()
    configure_pane_window(pane, digits)
  end)

  local function nmap(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, desc = desc })
  end

  nmap("]f", function()
    jump_file_header(pane, 1)
  end, "Next file header")

  nmap("[f", function()
    jump_file_header(pane, -1)
  end, "Previous file header")

  nmap("]c", function()
    git.nav_hunk("next")
  end, "Next patch hunk")

  nmap("[c", function()
    git.nav_hunk("prev")
  end, "Previous patch hunk")

  local opening

  nmap("<CR>", function()
    if opening then
      return
    end
    local row = backing_diff_row(pane, api.nvim_win_get_cursor(0)[1])
    if row and row.file and not row.file.error then
      opening = true
      Repo.async(function()
        local ok, err = pcall(open_backing_diff, pane.repo, row, gutter)
        opening = false
        if not ok then
          error(err, 0)
        end
      end)
    end
  end, "Open full file diff")

  nmap("g?", function()
    Tree.show_help(buf, "Patch buffer")
  end, "Show available keys")

  nmap("q", "<cmd>tabclose<CR>", "Close review")

  if pane.peer then
    -- Wrapped lines and independent folds would shift the aligned rows.
    vim.wo[win].wrap = false
    vim.wo[win].scrollbind = false
    vim.wo[win].cursorbind = true
  end

  api.nvim_create_autocmd("WinLeave", {
    buffer = buf,
    callback = function()
      if api.nvim_get_current_win() == win then
        sync_folds(pane)
      end
    end,
  })
end

--- Append just the new rows so existing marks, folds and buffer positions survive.
local function append_rows(pane, first)
  local buf = pane.buf
  local lines = {}
  for i = first, #pane.rows do
    lines[#lines + 1] = pane.rows[i].text
  end
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, first - 1, first == 1 and -1 or first - 1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false

  local max_lnum = 0
  for i = first, #pane.rows do
    local row = pane.rows[i]
    max_lnum = math.max(max_lnum, row.lnum or 0)
    if row.header or row.section then
      set_header_lines(buf, i, row)
    end
    if row.hl then
      api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { line_hl_group = row.hl })
    end
    local peer_row = pane.peer and pane.peer.rows[i]
    if row.no_nl_at_eof or (peer_row and peer_row.no_nl_at_eof) then
      -- Pad the opposite pane so the note preserves split alignment.
      local note = row.no_nl_at_eof and "\\ No newline at end of file" or ""
      api.nvim_buf_set_extmark(buf, ns, i - 1, 0, {
        virt_lines = { { { note, "GitSignsNoEOLPreview" } } },
      })
    end
  end
  return max_lnum
end

local function append_folds(win, folds, digits, file_fold)
  local width = vim.wo[win].numberwidth
  if not file_fold and #folds == 0 and width >= digits + 1 then
    return
  end

  api.nvim_win_call(win, function()
    local view = fn.winsaveview()
    if width < digits + 1 then
      vim.wo.numberwidth = digits + 1
    end
    if file_fold then
      -- Open the outer fold before creating the closed context folds inside it.
      vim.cmd.fold({ range = file_fold })
      vim.cmd.foldopen({ range = { file_fold[1] } })
    end
    for _, range in ipairs(folds) do
      vim.cmd.fold({ range = range })
    end
    fn.winrestview(view)
  end)
end

local PatchView = {}
PatchView.__index = PatchView

function PatchView:visit(key, keep_focus)
  local target = self.panes[1]
  local win = pane_window(target)
  if not win then
    target = self.panes[2]
    win = pane_window(target)
  end
  if not target or not win then
    return
  end

  local sidebar = self.sidebar
  local header = self.file_headers[key]
  if not header then
    -- The file list is ready before the contents of every section are available.
    self.pending_visit =
      { key = key, keep_focus = keep_focus, lnum = api.nvim_win_get_cursor(sidebar.win)[1] }
    return
  end

  self.pending_visit = nil
  reveal_row(target, win, header, false, true)
  sidebar:mark_key(key)
  if not keep_focus then
    api.nvim_set_current_win(win)
  end
end

function PatchView:visit_pending()
  local request = self.pending_visit
  if not request or not self.file_headers[request.key] then
    return
  end

  self.pending_visit = nil
  local sidebar = self.sidebar
  if
    sidebar
    and api.nvim_get_current_win() == sidebar.win
    and api.nvim_win_get_cursor(sidebar.win)[1] == request.lnum
  then
    self:visit(request.key, request.keep_focus)
  end
end

function PatchView:mark_current(pane)
  local sidebar = self.sidebar
  if sidebar and api.nvim_get_current_win() == pane.win then
    local row = pane.rows[api.nvim_win_get_cursor(0)[1]]
    if row and row.file then
      sidebar:mark_key(row.file.key)
    end
  end
end

local function release_pane(pane)
  local buf = pane.buf
  patch_panes[buf] = nil
  lineblame.sources[buf], git.nav_sources[buf] = nil, nil
  pane.repo:unref()
  vim.schedule(function()
    update_headings(pane)
    local peer = pane_window(pane.peer)
    if peer then
      api.nvim__redraw({ win = peer, valid = false, flush = true })
    end
  end)
end

local function skip_section_anchor(pane, previous_lnum)
  local lnum = api.nvim_win_get_cursor(0)[1]
  local row = pane.rows[lnum]
  if row and row.section then
    local down = lnum == 1 or lnum >= previous_lnum
    local at_top = fn.line("w0") == lnum
    vim.cmd.normal({ down and "j" or "k", bang = true })
    if down and at_top then
      -- Keep the banner in view after a jump to its anchor, such as gg.
      fn.winrestview({ topline = lnum, topfill = section_topfill(lnum) })
    end
  end
  return api.nvim_win_get_cursor(0)[1]
end

function PatchView:make_pane(side)
  local repo = self.repo
  local buf = api.nvim_create_buf(false, true)

  local pane = {
    buf = buf,
    side = side,
    repo = repo:ref(),
    rows = {},
    hunks = self.hunks,
    headers = self.headers,
    filler_text = "",
    header_windows = {},
    folds = self.folds,
  }

  self.panes[#self.panes + 1] = pane
  patch_panes[buf] = pane

  git.nav_sources[buf] = {
    ranges = function(target, greedy)
      return navigation_ranges(pane, target, greedy)
    end,
    reveal = function(lnum, foldopen)
      reveal_row(pane, api.nvim_get_current_win(), lnum, foldopen)
    end,
  }
  lineblame.sources[buf] = {
    repo = repo,
    read = function(lnum)
      return blame_row(repo, pane.rows[lnum])
    end,
  }

  vim.bo[buf].bufhidden = "wipe"

  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      release_pane(pane)
    end,
  })

  local previous_lnum = 1

  api.nvim_create_autocmd({ "CursorMoved", "BufEnter", "WinEnter" }, {
    buffer = buf,
    callback = function()
      if api.nvim_get_current_win() == pane.win then
        previous_lnum = skip_section_anchor(pane, previous_lnum)
        self:mark_current(pane)
      end
    end,
  })

  local name = side and ("Patch (" .. side .. ")") or "Patch"
  api.nvim_buf_set_name(buf, ("gitsigns-patch://%s//%d/%s"):format(repo.gitdir, buf, name))
  vim.bo[buf].modifiable = false
  return pane
end

function PatchView:display(digits, comparison)
  local pane = self.panes[1]
  for _, target in ipairs(self.panes) do
    vim.bo[target.buf].filetype = "gitsigns-patch"
  end

  local gutter = {
    number = vim.wo.number,
    relativenumber = vim.wo.relativenumber,
    numberwidth = vim.wo.numberwidth,
    signcolumn = vim.wo.signcolumn,
    statuscolumn = vim.wo.statuscolumn,
    foldcolumn = vim.wo.foldcolumn,
    conceallevel = vim.wo.conceallevel,
    concealcursor = vim.wo.concealcursor,
  }

  self.tab = open_diff_tab()
  vim.bo.bufhidden = "wipe"
  api.nvim_win_set_buf(0, pane.buf)
  local win = api.nvim_get_current_win()
  self.sidebar = Tree.open({
    name = ("gitsigns-diff://%s//%d"):format(self.repo.gitdir, api.nvim_get_current_tabpage()),
    revision = self.revision,
    sections = comparison.sections,
    commit = comparison.commit,
    changes = true,
    open_desc = "Jump to file or toggle directory fold",
    on_select = function(node, keep_focus)
      if node and not node.directory then
        self:visit(node.key, keep_focus)
      end
    end,
  })

  api.nvim_set_current_win(win)

  local old_pane = pane.peer
  if old_pane then
    local old_win = api.nvim_open_win(old_pane.buf, false, {
      split = "left",
      win = win,
    })
    setup_pane(old_pane, old_win, digits, gutter)
  end
  setup_pane(pane, win, digits, gutter)
end

--- Respect a focus change before opening. Once open, the review can load in the background.
function PatchView:is_active()
  if #self.panes == 0 then
    return api.nvim_get_current_win() == self.source_win
      and api.nvim_get_current_buf() == self.source_buf
  end
  for _, pane in ipairs(self.panes) do
    if pane_window(pane) then
      return true
    end
  end
  return false
end

function PatchView:capture_source(source)
  local text, filter = buffers.read(self.repo, source)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local ref = buffers.hold(buf, true, false)

  local ok, capture = pcall(function()
    local lines, comparison = {}, {}
    if #text > 1 or (text[1] and text[1] ~= "") then
      diffthis.populate(buf, text)
      lines = api.nvim_buf_get_lines(buf, 0, -1, false)
      comparison = git.file_lines(buf)
      if source.kind == "worktree" and not filter and vim.startswith(source.mode, "100") then
        comparison = git.normalize_crlf(comparison, git.encoding(buf), self.repo:index_info(source.path).crlf)
      end
    end

    buffers.set_filetype(buf, source.path)
    vim.bo[buf].modified = false

    return {
      syntax = preview.capture(lines, 1, #lines, vim.bo[buf].filetype),
      source = vim.tbl_extend("force", source, {
        lines = lines,
        filter = filter,
        contents = not blame_revision(source) and vim.startswith(source.mode, "100") and text
          or nil,
      }),
      lines = lines,
      projected = {},
      comparison = comparison,
    }
  end)

  ref:release()

  if not ok then
    error(capture, 0)
  end

  return capture
end

local function header_stats(added, removed, binary, padding_hl)
  local stats = Tree.diffstat(added, removed, binary)
  if #stats > 0 then
    local hl = padding_hl or "Normal"
    table.insert(stats, 1, { "  ", hl })
    stats[#stats + 1] = { " ", hl }
  end
  return stats
end

local function section_label(kind, entries)
  local added, removed, binary = 0, 0, false
  for _, entry in ipairs(entries) do
    added = added + (entry.added or 0)
    removed = removed + (entry.removed or 0)
    binary = binary or entry.added == nil
  end
  return {
    title = kind == "staged" and "  Staged changes" or "  Unstaged changes",
    stats = header_stats(added, removed, binary, "StatusLine"),
    line_hl = "StatusLine",
  }
end

function PatchView:capture_file(file)
  local before = self:capture_source(file.old)
  if self:is_active() then
    return before, self:capture_source(file.new)
  end
end

function PatchView:read_file(group, entry)
  local header =
    fn.strtrans(entry.oldpath and (entry.oldpath .. " → " .. entry.path) or entry.path)
  local staged = group.kind == "staged"
  local suffix = staged and "  ·  Staged" or ""
  if
    entry.before.kind ~= "missing"
    and entry.after.kind ~= "missing"
    and entry.before.mode ~= entry.after.mode
  then
    suffix = suffix .. ("  ·  mode %s → %s"):format(entry.before.mode, entry.after.mode)
  end
  local file = {
    key = Tree.key(entry.path, group.kind),
    title = "  " .. header .. suffix,
    status_col = suffix ~= "" and (#header + 2) or nil,
    stats = header_stats(entry.added, entry.removed),
    old = entry.before,
    new = entry.after,
    staged = staged,
  }
  if entry.added == nil then
    return { file = file }
  end

  local ok, old, new = pcall(self.capture_file, self, file)
  if not self:is_active() then
    return
  elseif not ok then
    file.error = "Could not load patch: " .. fn.strtrans(tostring(old))
    return { file = file }
  end

  local alignment_opts
  local opts = Hunks.diff_opts()
  if self.split and opts.ignore_blank_lines then
    alignment_opts = opts
    alignment_opts.ignore_blank_lines = nil
  end
  local hunks = git.run_diff(old.comparison, new.comparison)
  local first = hunks[1]
  if first then
    old.source.first_change = first.removed.start
    new.source.first_change = first.added.start
  end
  file.old, file.new = old.source, new.source
  return {
    file = file,
    content = { old = old, new = new, hunks = hunks, alignment_opts = alignment_opts },
  }
end

function PatchView:show(section, comparison)
  local pane = self.panes[1]
  if not pane then
    pane = self:make_pane(self.split and "new" or nil)
    if self.split then
      local old_pane = self:make_pane("old")
      pane.peer, old_pane.peer = old_pane, pane
    end
  end
  local old_pane = pane.peer

  local first = #pane.rows + 1
  local file_fold
  local folds = {}

  if section then
    local header, context_folds =
      add_rows(pane.rows, section, self.hunks, old_pane and old_pane.rows)
    folds = context_folds
    for _, target in ipairs(self.panes) do
      local row = target.rows[header]
      row.header = true
    end
    file_fold = { header, #pane.rows }
    self.folds[#self.folds + 1] = file_fold
    self.headers[#self.headers + 1] = header
    vim.list_extend(self.folds, folds)
    self.file_headers[section.file.key] = header
  else
    for _, target in ipairs(self.panes) do
      target.rows[1] = { text = "No changes" }
    end
  end

  for _, target in ipairs(self.panes) do
    if api.nvim_buf_is_valid(target.buf) then
      self.max_lnum = math.max(self.max_lnum, append_rows(target, first))
    end
  end

  if section and section.content then
    decorate(old_pane or pane, pane, section.content, section.file.staged)
  end

  local digits = #tostring(self.max_lnum)
  if not pane.win then
    self:display(digits, comparison)
  end

  for _, target in ipairs(self.panes) do
    local win = pane_window(target)
    if win then
      append_folds(win, folds, digits, file_fold)
      self:mark_current(target)
    end
  end

  self:visit_pending()
end

function PatchView:load(paths, cwd, show_commit)
  local comparison = compare.read(self.repo, self.revision, paths, cwd, show_commit)
  for _, group in ipairs(comparison.sections) do
    for i, entry in ipairs(group.entries) do
      if not self:is_active() then
        return
      end
      local section = self:read_file(group, entry)
      if not section or not self:is_active() then
        return
      end

      if i == 1 and group.kind then
        section.file.section_label = section_label(group.kind, group.entries)
      end
      self:show(section, comparison)
    end
  end

  if #self.panes == 0 and self:is_active() then
    self:show(nil, comparison)
  end
end

function PatchView:discard()
  close_failed_tab(self.tab, self.source_win)
  local sidebar = self.sidebar
  if sidebar and api.nvim_buf_is_valid(sidebar.buf) then
    api.nvim_buf_delete(sidebar.buf, { force = true })
  end
  for _, pane in ipairs(self.panes) do
    if api.nvim_buf_is_valid(pane.buf) then
      api.nvim_buf_delete(pane.buf, { force = true })
    end
  end
end

function M.open(repo, revision, paths, cwd, show_commit, source_win, source_buf, split)
  local view = setmetatable({
    repo = repo,
    source_win = source_win,
    source_buf = source_buf,
    split = split,
    revision = revision,
    panes = {},
    hunks = {},
    folds = {},
    headers = {},
    file_headers = {},
    max_lnum = 0,
  }, PatchView)

  local ok, err = pcall(view.load, view, paths, cwd, show_commit)
  if not ok then
    view:discard()
    error(err, 0)
  end
end

return M
