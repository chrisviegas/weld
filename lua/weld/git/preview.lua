-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- Hunk previews: inline virtual lines and the popup shared with blame.
local M = {}

local api = vim.api
local git = require("weld.git")
local Hunks = require("weld.git.hunks")

local ns_inline = api.nvim_create_namespace("gitsigns_preview_inline")
local ns_popup = api.nvim_create_namespace("gitsigns_popup")
local inline -- {buf, win} of the inline preview

-- Captured lines are {text = string, marks = {{start_col, end_col, hl, priority}}} ------------

--- Add the colors of Vim's syntax files, for a language without a parser.
local function add_syntax(lines, source, first, ft)
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, source)
  api.nvim_buf_call(buf, function()
    vim.bo.syntax = ft
    for i, line in ipairs(lines) do
      local from, last = 0, 0
      for col = 0, #line.text do
        local id = col < #line.text and vim.fn.synIDtrans(vim.fn.synID(first + i - 1, col + 1, 1)) or 0
        if id ~= last then
          if last ~= 0 then
            table.insert(line.marks, { from, col, vim.fn.synIDattr(last, "name"), 50 })
          end
          from, last = col, id
        end
      end
    end
  end)
  api.nvim_buf_delete(buf, { force = true })
end

--- Lines first..first+count-1 of a source text with tree-sitter highlights.
function M.capture(source, first, count, ft)
  local lines = {}
  for i = 1, count do
    lines[i] = { text = source[first + i - 1] or "", marks = {} }
  end
  local lang = vim.treesitter.language.get_lang(ft or "")
  local ok, loaded = pcall(vim.treesitter.language.add, lang)
  if count == 0 or not ok or not loaded then
    if count > 0 and (ft or "") ~= "" then
      add_syntax(lines, source, first, ft)
    end
    return lines
  end
  local text = table.concat(source, "\n")
  local parser = vim.treesitter.get_string_parser(text, lang)
  parser:parse({ first - 1, first - 1 + count })
  parser:for_each_tree(function(tree, ltree)
    local query = vim.treesitter.query.get(ltree:lang(), "highlights")
    if not query then
      return
    end
    for id, node, metadata in query:iter_captures(tree:root(), text, first - 1, first - 1 + count) do
      local name = query.captures[id]
      if not vim.startswith(name, "_") and name ~= "spell" and name ~= "nospell" then
        local sr, sc, er, ec = node:range()
        for row = math.max(sr, first - 1), math.min(er, first + count - 2) do
          local line = lines[row - first + 2]
          local from, to = row == sr and sc or 0, row == er and ec or #line.text
          if to > from then
            line.marks[#line.marks + 1] = {
              from, math.min(to, #line.text), "@" .. name .. "." .. ltree:lang(),
              tonumber(metadata.priority or (metadata[id] or {}).priority) or 100,
            }
          end
        end
      end
    end
  end)
  return lines
end

--- Virtual text chunks for a captured line.
local function to_chunks(line)
  local cols = { [0] = true, [#line.text] = true }
  for _, m in ipairs(line.marks) do
    cols[m[1]], cols[m[2]] = true, true
  end
  cols = vim.tbl_keys(cols)
  table.sort(cols)
  -- Later groups win, and equal priorities keep their order.
  local marks = {}
  for i, m in ipairs(line.marks) do
    marks[i] = { m[1], m[2], m[3], m[4] + i / 1e6 }
  end
  table.sort(marks, function(a, b)
    return a[4] < b[4]
  end)
  local chunks = {}
  for i = 1, #cols - 1 do
    local groups = {}
    for _, m in ipairs(marks) do
      if m[1] <= cols[i] and m[2] > cols[i] then
        groups[#groups + 1] = m[3]
      end
    end
    chunks[#chunks + 1] = { line.text:sub(cols[i] + 1, cols[i + 1]), groups }
  end
  return chunks
end

-- Popup --------------------------------------------------------------------------------------

function M.popup_win(id)
  return vim.iter(api.nvim_list_wins()):find(function(win)
    return vim.w[win].gitsigns_preview == id
  end)
end

function M.close_popup(id)
  local win = M.popup_win(id)
  if win then
    pcall(api.nvim_win_close, win, true)
  end
end

--- Open a cursor popup of captured lines; `line_hl` colours whole lines.
function M.popup(lines, id)
  local source = api.nvim_get_current_buf()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].tabstop = vim.bo[source].tabstop
  api.nvim_buf_set_lines(buf, 0, -1, true, vim.tbl_map(function(l)
    return l.text
  end, lines))
  vim.bo[buf].modifiable = false
  for i, line in ipairs(lines) do
    if line.line_hl then
      api.nvim_buf_set_extmark(buf, ns_popup, i - 1, 0, { end_row = i, hl_group = line.line_hl, hl_eol = true, priority = 1000 })
    end
    for _, m in ipairs(line.marks or {}) do
      api.nvim_buf_set_extmark(buf, ns_popup, i - 1, m[1], { end_col = m[2], hl_group = m[3], priority = m[4] })
    end
  end
  for _, win in ipairs(api.nvim_list_wins()) do
    if vim.w[win].gitsigns_preview and vim.w[win].gitsigns_preview ~= id then
      pcall(api.nvim_win_close, win, true)
    end
  end
  local width = 0
  api.nvim_buf_call(buf, function()
    for _, l in ipairs(lines) do
      width = math.max(width, vim.fn.strdisplaywidth(l.text))
    end
  end)
  local config = { relative = "cursor", row = 0, col = 1, style = "minimal", border = "none", width = width + 1, height = #lines }
  local win = api.nvim_open_win(buf, false, config)
  vim.w[win].gitsigns_preview = id
  vim.wo[win].signcolumn = "no"
  -- Wrapped lines need more rows.
  local rows = api.nvim_win_text_height(win, {}).all
  config.height = math.max(1, math.min(rows, vim.o.lines - vim.o.cmdheight))
  api.nvim_win_set_height(win, config.height)

  local group = api.nvim_create_augroup("gitsigns_popup", {})
  local cursor = api.nvim_win_get_cursor(0)
  vim.keymap.set("n", "q", "<cmd>quit!<cr>", { silent = true, buffer = buf })
  api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = group,
    callback = function()
      -- The event also fires without a move, and moving inside the popup is fine.
      if api.nvim_get_current_win() ~= win and not vim.deep_equal(cursor, api.nvim_win_get_cursor(0)) then
        api.nvim_create_augroup("gitsigns_popup", {})
        pcall(api.nvim_win_close, win, true)
      end
    end,
  })
  api.nvim_create_autocmd("WinScrolled", {
    group = group,
    buffer = source,
    callback = function()
      if api.nvim_win_is_valid(win) and api.nvim_get_current_win() ~= win then
        api.nvim_win_set_config(win, config)
      end
    end,
  })
  api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = tostring(win),
    callback = function()
      api.nvim_create_augroup("gitsigns_popup", {})
    end,
  })
  return win, buf
end

local INLINE = { add = "GitSignsAddInline", change = "GitSignsChangeInline", delete = "GitSignsDeleteInline" }

--- Colour what changed within a line for this redraw.
function M.word_diff_line(s, ns, row)
  local hunk = s and s.hunks and Hunks.find(row + 1, s.hunks)
  local text = api.nvim_buf_get_lines(s.buf, row, row + 1, false)[1]
  if not hunk or not text or vim.fn.foldclosed(row + 1) ~= -1 then
    return
  end
  hunk.words = hunk.words or select(2, Hunks.word_diff(hunk.removed.lines, hunk.added.lines))
  for _, r in ipairs(hunk.words) do
    if r[1] == row + 2 - hunk.added.start then
      local kind = r[2]:gsub("^%l", string.upper)
      local hl, opts = "GitSigns" .. kind .. "LnInline", { ephemeral = true, priority = 1000 }
      -- Deletions are shown on the column they were at.
      local last = math.max(r[4], r[3] + 1)
      if last > #text and last == r[3] + 1 then
        opts.virt_text, opts.virt_text_pos = { { " ", hl } }, "overlay"
      else
        opts.end_col, opts.hl_group = last, hl
      end
      pcall(api.nvim_buf_set_extmark, s.buf, ns, row, r[3], opts)
    end
  end
end

--- Popup lines ("-old", "+new") of a hunk, with syntax and word diff.
--- @param old string[] text the hunk removes from
--- @param new string[] text it adds to
--- @param added_start? integer line in `new` when it is not hunk.added.start
function M.hunk_lines(hunk, old, new, ft, added_start)
  local removed = M.capture(old, hunk.removed.start, hunk.removed.count, ft)
  local added = M.capture(new, added_start or hunk.added.start, hunk.added.count, ft)
  local function texts(lines)
    return vim.tbl_map(function(l)
      return l.text
    end, lines)
  end
  local rems, adds = Hunks.word_diff(texts(removed), texts(added))
  for _, r in ipairs(rems) do
    table.insert(removed[r[1]].marks, { r[3], r[4], "GitSignsDeleteInline", 1001 })
  end
  for _, r in ipairs(adds) do
    table.insert(added[r[1]].marks, { r[3], r[4], INLINE[r[2]], 1001 })
  end
  local ret = {}
  for _, side in ipairs({
    { "-", removed, "GitSignsDeletePreview", hunk.removed.no_nl_at_eof and not hunk.added.no_nl_at_eof },
    { "+", added, "GitSignsAddPreview", hunk.added.no_nl_at_eof and not hunk.removed.no_nl_at_eof },
  }) do
    for _, line in ipairs(side[2]) do
      for _, m in ipairs(line.marks) do
        m[1], m[2] = m[1] + 1, m[2] + 1
      end
      ret[#ret + 1] = { text = side[1] .. line.text, marks = line.marks, line_hl = side[3] }
    end
    if side[4] and #side[2] > 0 then
      ret[#ret + 1] = { text = "\\ No newline at end of file", line_hl = "GitSignsNoEOLPreview" }
    end
  end
  return ret
end

--- Floating preview of the hunk under the cursor; a second call focuses it.
function M.hunk(s)
  local open = M.popup_win("hunk")
  if open then
    return api.nvim_set_current_win(open)
  end
  local ft = vim.bo[s.buf].filetype
  local hunk, index = git.unstaged_hunk(s, api.nvim_win_get_cursor(0)[1])
  local old, new, all = s.base, s.text, s.hunks
  if not hunk then
    hunk = git.staged_hunk(s, api.nvim_win_get_cursor(0)[1])
    if not hunk then
      return
    end
    old, new, all = s.base_head, s.base, s.staged
    index = select(2, Hunks.find(api.nvim_win_get_cursor(0)[1], all, api.nvim_buf_line_count(s.buf))) or 1
  end
  old = git.to_buffer(s, old, old[#old] ~= "")
  new = git.to_buffer(s, new, new[#new] ~= "")
  local lines = { { text = ("Hunk %d of %d"):format(index, #all), line_hl = "Title" } }
  M.popup(vim.list_extend(lines, M.hunk_lines(hunk, old, new, ft)), "hunk")
end

-- Inline -------------------------------------------------------------------------------------

function M.inline_open(buf)
  return inline ~= nil and inline.buf == buf and inline.win == api.nvim_get_current_win()
end

function M.clear_inline()
  if inline then
    if api.nvim_buf_is_valid(inline.buf) then
      api.nvim_buf_clear_namespace(inline.buf, ns_inline, 0, -1)
    end
    pcall(api.nvim_del_autocmd, inline.autocmd)
    inline = nil
  end
end

local function number_chunk(win, lnum, width, absolute)
  local cursor = api.nvim_win_get_cursor(win)[1]
  local relative = not absolute and vim.wo[win].relativenumber
  local current = relative and lnum == cursor
  local hl = "LineNr"
  if relative and not current then
    hl = lnum < cursor and "LineNrAbove" or "LineNrBelow"
  end
  local shown = relative and not (current and vim.wo[win].number) and math.abs(cursor - lnum) or lnum
  local fmt = (current and vim.wo[win].number and "%-" or "%") .. math.max(width - 1, 1) .. "d"
  return { fmt:format(shown) .. " ", { hl, "GitSignsVirtLnum" } }
end

--- What the columns left of the text show for `lnum`, as the prefix of a removed line.
--- `absolute` leaves out what depends on the cursor and the buffer, for lines of another text.
local function prefix_chunks(win, lnum, absolute)
  local width = vim.fn.getwininfo(win)[1].textoff
  if width == 0 then
    return {}
  end
  local fmt = vim.wo[win].statuscolumn
  if fmt ~= "" and not absolute then
    local ok, data = pcall(api.nvim_eval_statusline, fmt, {
      winid = win, use_statuscol_lnum = lnum, maxwidth = width, highlights = true,
    })
    if ok then
      local text, chunks = data.str .. (" "):rep(width - data.width), {}
      for i, hl in ipairs(data.highlights) do
        local groups = vim.list_extend(vim.list_slice(hl.groups or { hl.group }), { "GitSignsVirtLnum" })
        chunks[i] = { text:sub(hl.start + 1, data.highlights[i + 1] and data.highlights[i + 1].start or #text), groups }
      end
      return chunks
    end
  end
  local number = vim.wo[win].number or vim.wo[win].relativenumber
  local digits = #tostring(api.nvim_buf_line_count(api.nvim_win_get_buf(win)))
  local number_width = number and math.min(width, math.max(vim.wo[win].numberwidth - 1, digits) + 1) or 0
  local chunks = { { (" "):rep(width - number_width), { "Normal", "GitSignsVirtLnum" } } }
  if number_width > 0 then
    chunks[2] = number_chunk(win, lnum, number_width, absolute)
  end
  return chunks
end

--- Capture the lines a hunk removes from `old`, coloured like removed lines, with a word diff
--- against the `added` lines when given.
function M.removed_lines(hunk, old, added, ft)
  local lines = M.capture(old, hunk.removed.start, hunk.removed.count, ft)
  local texts = {}
  for i, line in ipairs(lines) do
    texts[i] = line.text
    -- Pad so that the background reaches the end of the window.
    line.text = line.text .. (" "):rep(math.max(0, 300 - #line.text))
    table.insert(line.marks, { 0, #line.text, "GitSignsDeleteVirtLn", 1000 })
  end
  local rems, adds = Hunks.word_diff(texts, added or {})
  for _, r in ipairs(rems) do
    table.insert(lines[r[1]].marks, { r[3], r[4], "GitSignsDeleteVirtLnInLine", 1001 })
  end
  return lines, adds
end

--- Virtual lines for win of what removed_lines captured.
function M.removed_virt_lines(win, hunk, lines, absolute)
  local ret = {}
  for i, line in ipairs(lines) do
    ret[i] = vim.list_extend(prefix_chunks(win, hunk.removed.start + i - 1, absolute), to_chunks(line))
  end
  return ret
end

--- Colour the added lines of a hunk; `adds` are the regions of its word diff.
function M.highlight_added(buf, ns, start, count, adds)
  for i = 0, count - 1 do
    api.nvim_buf_set_extmark(buf, ns, start - 1 + i, 0, {
      end_row = start + i, hl_group = "GitSignsAddPreview", hl_eol = true, priority = 1000, strict = false,
    })
  end
  for _, r in ipairs(adds) do
    api.nvim_buf_set_extmark(buf, ns, start - 2 + r[1], r[3], {
      end_col = r[4], hl_group = INLINE[r[2]], priority = 1001, strict = false,
    })
  end
end

--- Show the hunk under the cursor in place: added lines coloured, removed lines as virtual lines.
function M.inline(s)
  local win = api.nvim_get_current_win()
  local hunk, shift, old = git.unstaged_hunk(s, api.nvim_win_get_cursor(0)[1]), 0, s.base
  if hunk == nil then
    hunk, shift = git.staged_hunk(s, api.nvim_win_get_cursor(0)[1])
    old = s.base_head
  else
    shift = 0
  end
  if not hunk then
    return
  end
  M.clear_inline()
  api.nvim__ns_set(ns_inline, { wins = { win } })
  local start = hunk.added.start + shift
  local added = git.to_buffer(s, hunk.added.lines, hunk.added.no_nl_at_eof)
  local removed, adds = M.removed_lines(hunk, git.to_buffer(s, old, old[#old] ~= ""), added, vim.bo[s.buf].filetype)
  M.highlight_added(s.buf, ns_inline, start, hunk.added.count, adds)
  if hunk.removed.count > 0 then
    local virt_lines = M.removed_virt_lines(win, hunk, removed)
    local top = start == 0 and hunk.type == "delete"
    api.nvim_buf_set_extmark(s.buf, ns_inline, top and 0 or start - 1, -1, {
      virt_lines = virt_lines,
      virt_lines_above = hunk.type ~= "delete" or top,
      virt_lines_leftcol = true,
      virt_lines_overflow = "scroll",
    })
  end
  inline = { buf = s.buf, win = win }
  inline.autocmd = api.nvim_create_autocmd({ "CursorMoved", "InsertEnter", "BufLeave" }, {
    buffer = s.buf,
    once = true,
    desc = "Clear gitsigns inline preview",
    callback = function()
      inline = inline and vim.tbl_extend("force", inline, { autocmd = nil })
      M.clear_inline()
    end,
  })
  -- Virtual lines above the first line are out of view until scrolled to.
  if hunk.removed.count > 0 and start <= 1 then
    api.nvim_feedkeys(hunk.removed.count .. vim.keycode("<C-y>"), "nx", false)
  end
end

return M
