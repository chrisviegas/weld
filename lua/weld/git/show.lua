-- The diff pane of the git page: draws a document piece by piece, and knows what every row of it stands for.
--   doc: {id, title, title_hl, note, lines, files = {{diff, section, item}, ...}, single}
--   pane: {buf, win, map}; map[row] = {file, hunk, n (line of the hunk), line (of the file on disk)}
local M = {}

local api = vim.api
local git = require("weld.neogit.git")
local D = require("weld.picker.diff")
local H = require("weld.picker.highlight")
local look = require("weld.git.look")

local ns = api.nvim_create_namespace("weld_git_show")
local ns_bar = api.nvim_create_namespace("weld_git_show_bar")
local PIECE = 400 -- lines of a hunk drawn at once
-- shortcut: a longer diff ends there and says so; draw what is on screen only when that is not enough.
local LIMIT = 6000
local BUDGET = 8e6 -- nanoseconds a piece of work may keep the editor waiting

--- Lines added and removed.
function M.counts(diff)
  local added, removed = 0, 0
  for _, hunk in ipairs(diff.hunks) do
    for _, line in ipairs(hunk.lines) do
      local op = line:sub(1, 1)
      added, removed = added + (op == "+" and 1 or 0), removed + (op == "-" and 1 or 0)
    end
  end
  return added, removed
end

--- The three rows over the diff of a file.
local function file_title(file, note)
  local old, path = file.diff.file:match("^(.-) %-> (.*)$")
  local added, removed = M.counts(file.diff)
  local rows = D.format_block_header({ block = { file = path or file.diff.file, rename = old and { from = old, to = path } } })
  local text = ("  +%d -%d%s"):format(added, removed, note and "  " .. note or "")
  rows[2][#rows[2]] = { text, "SnacksDiffHeader" } -- in place of what colors the rest of the row, which comes after it
  H.add_eol(rows[2], "SnacksDiffHeader")
  return rows
end

--- A hunk in pieces, each with the rows it draws.
local function hunk_pieces(file, hunk)
  local info = D.parse_hunk_header(hunk.line)
  if not info then
    return
  end
  local signs = 1 + #(info.parents or {})
  local left, disk = info.left.line, info.right.line
  local block = { file = hunk.file or file.diff.file }
  for first = 1, math.max(#hunk.lines, 1), PIECE do
    local lines = vim.list_slice(hunk.lines, first, first + PIECE - 1)
    local piece = setmetatable({
      diff = vim.list_extend({ hunk.line }, lines),
      context = first == 1 and info.context or nil,
      left = { line = left, count = info.left.count },
      right = { line = disk, count = info.right.count },
    }, { __index = info })
    local drawn = D.format_hunk({ block = block, hunk = piece, opts = { hunk_header = first == 1 } })
    local shown = #lines
    while shown > 0 and lines[shown]:match("^%s*$") do
      shown = shown - 1 -- as the formatter does
    end
    local rows, above = {}, #drawn - shown
    for row = 1, above do
      rows[row] = { file = file, hunk = hunk, line = info.right.line }
    end
    for i, line in ipairs(lines) do
      local op = line:sub(1, signs)
      rows[above + i] = i <= shown and { file = file, hunk = hunk, n = first + i - 1, line = math.max(1, disk) } or nil
      if op:sub(1, 1) ~= "\\" then
        left = left + (op:find("+", 1, true) and 0 or 1)
        disk = disk + (op:find("-", 1, true) and 0 or 1)
      end
    end
    coroutine.yield(drawn, rows)
  end
end

--- Prose in lines no wider than the pane, broken between words. Only its last segment is prose: when it has
--- no color, or that of a commit's message.
--- shortcut: the lines keep this width when the pane gets another; draw again on resize if that annoys.
function M.fold(lines, width)
  local out = {}
  for _, line in ipairs(lines) do
    local hl = line[#line] and line[#line][2]
    local text = line[#line] and (not hl or hl == "NeogitCommitViewDescription") and line[#line][1]
    local taken = 0
    for i = 1, #line - 1 do
      taken = taken + api.nvim_strwidth(type(line[i][1]) == "string" and line[i][1] or "")
    end
    if type(text) ~= "string" or taken + api.nvim_strwidth(text) <= width or width - taken < 20 then
      out[#out + 1] = line
    else
      local indent = (" "):rep(taken) .. text:match("^%s*")
      local start, now, used = vim.list_slice(line, 1, #line - 1), "", taken
      for space, word in text:gmatch("(%s*)(%S+)") do
        if now ~= "" and used + api.nvim_strwidth(space .. word) > width then
          out[#out + 1] = vim.list_extend(start, { { now, hl } })
          start, now, used = {}, indent .. word, api.nvim_strwidth(indent .. word)
        else
          now, used = now .. space .. word, used + api.nvim_strwidth(space .. word)
        end
      end
      out[#out + 1] = vim.list_extend(start, { { now, hl } })
    end
  end
  return out
end

local function pieces(doc, width, open)
  if doc.lines and #doc.lines > 0 then
    coroutine.yield(M.fold(doc.lines, width), {})
  end
  if doc.message then
    local count = #doc.message
    local row = {
      { (open and "v" or ">") .. " ", "NeogitSubtleText" }, { "Message", "NeogitSectionHeader" },
      { (" (%d %s) "):format(count, count == 1 and "line" or "lines") }, { "za", "NeogitPopupActionKey" },
    }
    coroutine.yield({ {}, row }, { [2] = { message = true } })
    if open then
      coroutine.yield(M.fold(vim.list_extend({ {} }, doc.message), width), {})
    end
  end
  for _, file in ipairs(doc.files or {}) do
    local diff = file.diff
    if not doc.single then
      local title = { file = file, title = true }
      coroutine.yield(vim.list_extend({ {} }, file_title(file)), { [2] = title, [3] = title, [4] = title })
    end
    if #diff.info > 0 and not (diff.kind == "renamed" and not doc.single) then
      coroutine.yield(vim.tbl_map(function(line)
        return { { line, "NeogitSubtleText" } }
      end, diff.info), {})
    end
    for _, hunk in ipairs(diff.hunks) do
      hunk_pieces(file, hunk)
    end
  end
end

--- What makes two documents look the same.
local function signature(doc)
  local parts = { doc.id, doc.title or "", doc.note or "" }
  for _, file in ipairs(doc.files or {}) do
    parts[#parts + 1] = file.diff.file
    for _, hunk in ipairs(file.diff.hunks) do
      parts[#parts + 1] = hunk.line .. hunk.hash
    end
  end
  for _, line in ipairs(doc.lines or {}) do
    for _, seg in ipairs(line) do
      parts[#parts + 1] = type(seg[1]) == "string" and seg[1] or ""
    end
  end
  return table.concat(parts, "\n")
end

local function without_meta(line)
  return vim.tbl_filter(function(seg)
    return not seg.meta
  end, line)
end

local panes = setmetatable({}, { __mode = "v" }) -- by buffer
local marked ---@type table? the pane and hunk of the window being drawn

-- A bar at the left of the hunk the cursor is in, while the diff has the focus.
api.nvim_set_decoration_provider(ns_bar, {
  on_win = function(_, win, buf)
    local pane = panes[buf]
    if not pane or pane.win ~= win or api.nvim_get_current_win() ~= win then
      return false
    end
    local what = pane.map[api.nvim_win_get_cursor(win)[1]]
    marked = what and what.hunk and { map = pane.map, hunk = what.hunk }
    return marked ~= nil
  end,
  on_line = function(_, _, buf, row)
    local what = marked.map[row + 1]
    if what and what.hunk == marked.hunk and what.n then
      local bar = { virt_text = { { "\u{258e}", "GitSignsChange" } }, virt_text_win_col = 0, priority = 5000, ephemeral = true }
      api.nvim_buf_set_extmark(buf, ns_bar, row, 0, bar)
    end
  end,
})

--- What a document is about: a file, or a title and what it is.
local function heading(doc, width)
  if doc.single then
    return file_title(doc.files[1], doc.note)
  elseif not doc.title or doc.title == "" then
    return {}
  end
  local lines = { { { look.fit(doc.title, width), doc.title_hl or "NeogitSectionHeader" } } }
  if doc.title_hl then
    H.add_eol(lines[1], doc.title_hl)
  end
  if doc.note then
    lines[2] = { { look.fit(doc.note, width), "NeogitSubtleText" } }
  end
  return lines
end

--- Draw a document in the pane. The cursor and the scroll stay when it is the one shown before.
function M.show(pane, doc)
  local open = pane.open == doc.id
  local sign = signature(doc) .. tostring(open)
  local same = pane.doc and pane.doc.id == doc.id
  if same and pane.sign == sign then
    -- The rows stand for the patches just read.
    pane.doc = doc
    return
  end
  local win = api.nvim_win_is_valid(pane.win) and pane.win
  local seen = same and win and api.nvim_win_call(win, vim.fn.winsaveview)
  pane.doc, pane.sign, pane.map = doc, sign, {}
  panes[pane.buf] = pane
  local job, count, next_piece = {}, 0, coroutine.wrap(pieces)
  pane.job = job

  vim.bo[pane.buf].modifiable = true
  api.nvim_buf_clear_namespace(pane.buf, ns, 0, -1)
  api.nvim_buf_set_lines(pane.buf, 0, -1, false, {})
  vim.bo[pane.buf].modifiable = false

  local width = win and api.nvim_win_get_width(win) or 80
  local head = heading(doc, width)
  if #head > 0 then
    H.render(pane.buf, ns, head, { append = true })
    count = #head
  end
  local drawn = false

  local function finish(lines)
    H.render(pane.buf, ns, lines, { append = true })
    return true
  end

  local function draw(least)
    local start = vim.uv.hrtime()
    repeat
      local lines, rows = next_piece(doc, win and api.nvim_win_get_width(win) or 80, open)
      if not lines then
        local rest = {}
        if not drawn then
          rest = { {} }
          for _, line in ipairs(vim.split(doc.empty or "Nothing to show", "\n", { plain = true })) do
            rest[#rest + 1] = { { line, "NeogitSubtleText" } }
          end
        end
        return finish(rest)
      end
      if not drawn and not doc.single and #lines[1] > 0 then -- a blank row under the title
        lines = vim.list_extend({ {} }, lines)
        local moved = {}
        for row, what in pairs(rows) do
          moved[row + 1] = what
        end
        rows = moved
      end
      drawn = true
      if count > LIMIT then
        return finish({ {}, { { "There is more. The whole of it: d d", "NeogitSubtleText" } } })
      end
      H.render(pane.buf, ns, vim.tbl_map(without_meta, lines), { append = true })
      for row, what in pairs(rows) do
        pane.map[count + row] = what
      end
      count = count + #lines
    until count >= least and vim.uv.hrtime() - start > BUDGET
  end
  local function go_on()
    vim.defer_fn(function()
      if pane.job == job and api.nvim_buf_is_valid(pane.buf) and not draw(0) then
        go_on()
      end
    end, 1)
  end

  local height = win and api.nvim_win_get_height(win) or 0
  local done = draw(math.max(height, seen and seen.topline + height or 0))
  if win then
    api.nvim_win_call(win, function()
      if seen then
        vim.fn.winrestview(seen)
      else
        -- On the first change, so that staging a hunk is one key away.
        local first = 1
        for row = 1, height do
          local what = pane.map[row]
          if what and what.n and what.hunk.lines[what.n]:find("^[+-]") then
            first = row
            break
          end
        end
        vim.fn.winrestview({ lnum = first, col = 0, topline = 1, leftcol = 0 })
      end
    end)
  end
  if not done then
    go_on()
  end
end

--- Open the folded message of the commit shown, or close it.
function M.toggle(pane)
  if pane.doc and pane.doc.message then
    pane.open = pane.open ~= pane.doc.id and pane.doc.id or nil
    M.show(pane, pane.doc)
  end
end

--- The parts of a diff that rows first..last cover: {section, item[, hunk, from, to]}, as weld.git.changes wants them.
--- lines: only those rows of the hunks
function M.targets(pane, first, last, lines)
  local out, by = {}, {}
  for row = first, last do
    local what = pane.map[row]
    if what and what.title then -- the row of a file
      out[#out + 1] = { section = what.file.section, item = what.file.item }
      by[what.file] = true
    elseif what and what.hunk and not by[what.file] then
      local target = by[what.hunk]
      if not target then
        target = { section = what.file.section, item = what.file.item, hunk = what.hunk }
        by[what.hunk] = target
        out[#out + 1] = target
      end
      if what.n and lines then
        target.from, target.to = target.from or what.n, what.n
      end
    end
  end
  return out
end

--- Row of the hunk after (step 1) or before (-1) a row.
function M.hunk_row(pane, row, step)
  local count, here = api.nvim_buf_line_count(pane.buf), pane.map[row] and pane.map[row].hunk
  local function start(hunk, at)
    while pane.map[at - 1] and pane.map[at - 1].hunk == hunk do
      at = at - 1
    end
    while not pane.map[at].n and pane.map[at + 1] and pane.map[at + 1].hunk == hunk do
      at = at + 1
    end
    return at
  end
  local at = row
  repeat
    at = at + step
    local hunk = pane.map[at] and pane.map[at].hunk
    if hunk and hunk ~= here then
      return start(hunk, at)
    end
  until at < 1 or at > count
end

--- The code of rows, without line numbers and signs.
function M.code(pane, first, last)
  local out = {}
  for row = first, last do
    local what = pane.map[row]
    if what and what.n then
      out[#out + 1] = what.hunk.lines[what.n]:gsub("^[ +-]", "", 1)
    end
  end
  return out
end

--- Files as a document wants them, of a patch.
function M.files(lines)
  return vim.tbl_map(function(diff)
    return { diff = diff }
  end, git.parse_diff(lines))
end

return M
