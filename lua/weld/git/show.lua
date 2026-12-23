-- The diff pane of the git page: draws a document piece by piece, and knows what every row of it stands for.
--   doc: {id, title, dir, note, lines, files = {{diff, section, item}, ...}, single}
--   pane: {buf, win, map}; map[row] = {file, hunk, n (line of the hunk), line (of the file on disk)}
local M = {}

local api = vim.api
local git = require("weld.neogit.git")
local D = require("weld.picker.diff")
local H = require("weld.picker.highlight")

local ns = api.nvim_create_namespace("weld_git_show")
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

local function file_title(file)
  local old, path = file.diff.file:match("^(.-) %-> (.*)$")
  path = path or file.diff.file
  local icon, icon_hl = require("weld.icons").file(path)
  local added, removed = M.counts(file.diff)
  local dir = old and "← " .. old or vim.fs.dirname(path)
  return {
    { "  " }, { icon .. " ", icon_hl }, { vim.fs.basename(path), "WeldGitTitle" }, { dir ~= "." and "  " .. dir or "", "WeldFaint" },
    { ("  +%d -%d"):format(added, removed), "WeldFaint" },
  }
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

--- Prose in lines no wider than the pane, broken between words. Only its last segment, when it has no color, is prose.
--- shortcut: the lines keep this width when the pane gets another; draw again on resize if that annoys.
function M.fold(lines, width)
  local out = {}
  for _, line in ipairs(lines) do
    local text = line[#line] and not line[#line][2] and line[#line][1]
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
          out[#out + 1] = vim.list_extend(start, { { now } })
          start, now, used = {}, indent .. word, api.nvim_strwidth(indent .. word)
        else
          now, used = now .. space .. word, used + api.nvim_strwidth(space .. word)
        end
      end
      out[#out + 1] = vim.list_extend(start, { { now } })
    end
  end
  return out
end

local function pieces(doc, width)
  if doc.lines and #doc.lines > 0 then
    coroutine.yield(M.fold(doc.lines, width), {})
  end
  for _, file in ipairs(doc.files or {}) do
    local diff = file.diff
    if not doc.single then
      coroutine.yield({ {}, file_title(file) }, { [2] = { file = file, title = true } })
    end
    if #diff.info > 0 and not (diff.kind == "renamed" and not doc.single) then
      coroutine.yield(vim.tbl_map(function(line)
        return { { "  " .. line, "WeldMuted" } }
      end, diff.info), {})
    end
    for _, hunk in ipairs(diff.hunks) do
      hunk_pieces(file, hunk)
    end
  end
end

--- What makes two documents look the same.
local function signature(doc)
  local parts = { doc.id }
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

--- Draw a document in the pane. The cursor and the scroll stay when it is the one shown before.
function M.show(pane, doc)
  local sign = signature(doc)
  local same = pane.doc and pane.doc.id == doc.id
  if same and pane.sign == sign then
    -- The rows stand for the patches just read.
    pane.doc = doc
    return
  end
  local win = api.nvim_win_is_valid(pane.win) and pane.win
  local seen = same and win and api.nvim_win_call(win, vim.fn.winsaveview)
  pane.doc, pane.sign, pane.map = doc, sign, {}
  local job, count, next_piece = {}, 0, coroutine.wrap(pieces)
  pane.job = job

  vim.bo[pane.buf].modifiable = true
  api.nvim_buf_clear_namespace(pane.buf, ns, 0, -1)
  api.nvim_buf_set_lines(pane.buf, 0, -1, false, {})
  vim.bo[pane.buf].modifiable = false

  local function draw(least)
    local start = vim.uv.hrtime()
    repeat
      local lines, rows = next_piece(doc, win and api.nvim_win_get_width(win) - 2 or 80)
      if not lines then
        if count == 0 then
          local lines = { {} }
          for _, line in ipairs(vim.split(doc.empty or "Nothing to show", "\n", { plain = true })) do
            lines[#lines + 1] = { { "  " .. line, "WeldFaint" } }
          end
          H.render(pane.buf, ns, lines)
        end
        return true
      end
      if count == 0 and #lines[1] > 0 then -- some air under the title
        lines = vim.list_extend({ {} }, lines)
        local moved = {}
        for row, what in pairs(rows) do
          moved[row + 1] = what
        end
        rows = moved
      end
      if count > LIMIT then
        H.render(pane.buf, ns, { {}, { { "  There is more. The whole of it: d d", "WeldMuted" } } }, { append = true })
        return true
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
