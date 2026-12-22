-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- Pure hunk arithmetic: diffing, sign placement, partial hunks and patches. No buffer or git access.
--
-- Texts are lists of lines split on "\n": a trailing "" entry stands for the final newline.
local M = {}

local min, max = math.min, math.max

--- vim.text.diff options from 'diffopt'.
function M.diff_opts()
  local opts = { result_type = "indices", algorithm = "myers" }
  local flags = {
    ["indent-heuristic"] = "indent_heuristic",
    iwhite = "ignore_whitespace_change",
    iblank = "ignore_blank_lines",
    iwhiteeol = "ignore_whitespace_change_at_eol",
    iwhiteall = "ignore_whitespace",
  }
  for _, o in ipairs(vim.split(vim.o.diffopt, ",", { plain = true })) do
    if flags[o] then
      opts[flags[o]] = true
    elseif vim.startswith(o, "algorithm:") then
      opts.algorithm = o:sub(11)
    elseif vim.startswith(o, "linematch:") then
      opts.linematch = tonumber(o:sub(11))
    end
  end
  return opts
end

function M.create(old_start, old_count, new_start, new_count)
  return {
    removed = { start = old_start, count = old_count, lines = {} },
    added = { start = new_start, count = new_count, lines = {} },
    head = ("@@ -%d%s +%d%s @@"):format(
      old_start,
      old_count > 0 and "," .. old_count or "",
      new_start,
      new_count > 0 and "," .. new_count or ""
    ),
    vend = new_start + max(new_count - 1, 0),
    type = new_count == 0 and "delete" or old_count == 0 and "add" or "change",
  }
end

local function set_lines(node, text)
  node.lines = vim.list_slice(text, node.start, node.start + node.count - 1)
  if node.count > 0 and node.start + node.count > #text and text[#text] ~= "" then
    node.no_nl_at_eof = true
  end
end

--- Build hunks from vim.text.diff indices.
function M.from_indices(old, new, indices)
  return vim.tbl_map(function(i)
    local hunk = M.create(i[1], i[2], i[3], i[4])
    set_lines(hunk.removed, old)
    set_lines(hunk.added, new)
    return hunk
  end, indices)
end

--- The hunk that covers only the new lines top..bot, or nil when nothing changed there.
--- `added_top` is where those lines are in `new` when that is not the buffer itself.
function M.create_partial(hunks, top, bot, old, new, added_top, added_bot)
  local pretop, precount, unused = top, bot - top + 1, 0
  for _, h in ipairs(hunks) do
    local grown = h.added.count - h.removed.count
    local in_range = 0
    -- A topdelete hunk starts at line 0 but its sign is on line 1
    if max(h.added.start, 1) >= top and h.vend <= bot then
      in_range = grown
    else
      local above_bot = max(0, bot + 1 - (h.added.start + h.removed.count))
      local above_top = max(0, top - (h.added.start + h.removed.count))
      if h.added.start >= top and h.added.start <= bot then
        in_range = above_bot
      elseif h.vend >= top and h.vend <= bot then
        in_range = grown - above_top
        pretop = pretop - above_top
      elseif h.added.start <= top and h.vend >= bot then
        in_range = above_bot - above_top
        pretop = pretop - above_top
      else
        unused = unused + 1
      end
      if top > h.vend then
        pretop = pretop - grown
      end
    end
    precount = precount - in_range
  end
  if unused == #hunks then
    return
  end
  if precount == 0 then
    pretop = pretop - 1
  end
  local hunk = M.create(pretop, precount, top, bot - top + 1)
  set_lines(hunk.removed, old)
  added_top, added_bot = added_top or top, added_bot or bot
  hunk.added.lines = vim.list_slice(new, added_top, added_bot)
  if added_bot >= #new and new[#new] ~= "" then
    hunk.added.no_nl_at_eof = true
  end
  return hunk
end

--- Apply hunks to the old text.
function M.apply_to_text(text, hunks)
  local text_eol = text[#text] == ""
  local last_line = text_eol and #text - 1 or #text
  local result, result_eol, next_line = {}, false, 1
  for _, hunk in ipairs(hunks) do
    local removed, added = hunk.removed, hunk.added
    local start = removed.count == 0 and removed.start + 1 or removed.start
    local copy_end = min(start - 1, last_line)
    if next_line <= copy_end then
      vim.list_extend(result, text, next_line, copy_end)
      result_eol = copy_end < last_line or text_eol
    end
    if added.count > 0 then
      vim.list_extend(result, added.lines)
      result_eol = not added.no_nl_at_eof
    end
    next_line = start + removed.count
  end
  if next_line <= last_line then
    vim.list_extend(result, text, next_line, last_line)
    result_eol = text_eol
  end
  if result_eol or #result == 0 then
    result[#result + 1] = ""
  end
  return result
end

local function change_end(hunk)
  if hunk.added.count == 0 then
    return hunk.added.start
  elseif hunk.removed.count == 0 then
    return hunk.added.start + hunk.added.count - 1
  end
  return hunk.added.start + min(hunk.added.count, hunk.removed.count) - 1
end

--- Signs {type, lnum} for the part of a hunk between min_lnum and max_lnum.
function M.calc_signs(prev_hunk, hunk, next_hunk, min_lnum, max_lnum, untracked)
  min_lnum = max(1, min_lnum)
  local start, added, removed = hunk.added.start, hunk.added.count, hunk.removed.count
  local cend = change_end(hunk)
  local topdelete = hunk.type == "delete"
    and (start == 0 or prev_hunk and change_end(prev_hunk) == start)
    and (not next_hunk or next_hunk.added.start ~= start + 1)
  if topdelete and min_lnum == 1 then
    min_lnum = 0
  end
  local signs = {}
  for lnum = max(start, min_lnum), min(cend, max_lnum) do
    local changedelete = hunk.type == "change"
      and (removed > added and lnum == cend or prev_hunk and prev_hunk.added.start == 0)
    signs[#signs + 1] = {
      type = topdelete and "topdelete"
        or changedelete and "changedelete"
        or untracked and hunk.type == "add" and "untracked"
        or hunk.type,
      lnum = lnum + (topdelete and 1 or 0),
    }
  end
  if hunk.type == "change" and added > removed then
    for lnum = max(cend + 1, min_lnum), min(hunk.vend, max_lnum) do
      signs[#signs + 1] = { type = "add", lnum = lnum }
    end
  end
  return signs
end

--- A zero-context patch; `invert` undoes the hunks.
function M.create_patch(relpath, hunks, mode_bits, invert)
  local results = {
    ("diff --git a/%s b/%s"):format(relpath, relpath),
    "index 000000..000000 " .. mode_bits,
    "--- a/" .. relpath,
    "+++ b/" .. relpath,
  }
  local offset = 0
  for _, hunk in ipairs(hunks) do
    local start = hunk.removed.start + (hunk.type == "add" and 1 or 0)
    local before = invert and hunk.added or hunk.removed
    local after = invert and hunk.removed or hunk.added
    results[#results + 1] = ("@@ -%s,%s +%s,%s @@"):format(start, before.count, start + offset, after.count)
    for _, side in ipairs({ { "-", before }, { "+", after } }) do
      for _, l in ipairs(side[2].lines) do
        results[#results + 1] = side[1] .. l
      end
      if side[2].no_nl_at_eof then
        results[#results + 1] = "\\ No newline at end of file"
      end
    end
    offset = offset + after.count - before.count
  end
  return results
end

function M.summary(hunks)
  local s = { added = 0, changed = 0, removed = 0 }
  for _, hunk in ipairs(hunks) do
    local delta = min(hunk.added.count, hunk.removed.count)
    s.changed = s.changed + delta
    s.added = s.added + hunk.added.count - delta
    s.removed = s.removed + hunk.removed.count - delta
  end
  return s
end

function M.find(lnum, hunks, line_count)
  for i, hunk in ipairs(hunks) do
    if
      (lnum == 1 and hunk.added.start == 0 and hunk.vend == 0)
      -- A trailing delete lives one line past EOF, where the cursor cannot go.
      or (lnum == line_count and hunk.added.start == line_count + 1)
      or (hunk.added.start <= lnum and hunk.vend >= lnum)
    then
      return hunk, i
    end
  end
end

--- Index of the hunk `direction` ("next"|"prev"|"first"|"last") of lnum.
function M.find_nearest(lnum, hunks, direction, wrap, line_count)
  if #hunks == 0 then
    return
  elseif direction == "first" then
    return 1
  elseif direction == "last" then
    return #hunks
  elseif direction == "next" then
    if lnum == line_count and hunks[#hunks].added.start == line_count + 1 then
      lnum = lnum + 1
    end
    for i, hunk in ipairs(hunks) do
      if hunk.added.start > lnum then
        return i
      end
    end
    return wrap and 1 or nil
  end
  if hunks[#hunks].vend < lnum then
    return #hunks
  end
  for i, hunk in ipairs(hunks) do
    if lnum <= max(hunk.vend, 1) then
      if i > 1 and max(hunks[i - 1].vend, 1) < lnum then
        return i - 1
      end
      return wrap and #hunks or nil
    end
  end
end

--- Hunks of `a` that are not also in `b`.
function M.filter_common(a, b)
  local by_range = {}
  for _, hunk in ipairs(b) do
    by_range[hunk.added.start .. ":" .. hunk.added.count] = hunk
  end
  return vim.tbl_filter(function(hunk)
    local other = by_range[hunk.added.start .. ":" .. hunk.added.count]
    return not (other and vim.deep_equal(hunk.added.lines, other.added.lines))
  end, a)
end

local function word_hunks(removed, added, opts)
  local function chars(line)
    -- The trailing separator anchors edits after the final character.
    return line == "" and "" or table.concat(vim.split(line, ""), "\n") .. "\n"
  end
  local ret = {}
  for _, r in ipairs(vim.text.diff(chars(removed), chars(added), opts)) do
    local rs, rc, as, ac = unpack(r)
    local h = { type = ac == 0 and "delete" or rc == 0 and "add" or "change" }
    h.rs, h.rc, h.as, h.ac = rs + (rc == 0 and 1 or 0), rc, as + (ac == 0 and 1 or 0), ac
    local prev = ret[#ret]
    if prev and h.as - prev.as - prev.ac < 5 then
      prev.ac = h.as + h.ac - prev.as
      prev.rc = h.rs + h.rc - prev.rs
      prev.type = "change"
    else
      ret[#ret + 1] = h
    end
  end
  return ret
end

--- Changed regions {line, type, start_col, end_col} (columns 0-based, end exclusive) of both sides.
function M.word_diff(removed, added)
  local rems, adds = {}, {}
  if #removed == 0 or #added == 0 then
    return rems, adds
  end
  local opts = M.diff_opts()
  local limit = opts.linematch or 40
  opts.linematch = nil
  local blocks = { { 1, #removed, 1, #added } }
  if #removed ~= #added then
    if #removed + #added > limit then
      return rems, adds
    end
    blocks = vim.text.diff(
      table.concat(removed, "\n") .. "\n",
      table.concat(added, "\n") .. "\n",
      vim.tbl_extend("force", opts, { linematch = limit })
    )
  end
  for _, block in ipairs(blocks) do
    if block[2] == block[4] then
      for i = 0, block[4] - 1 do
        local old, new = block[1] + i, block[3] + i
        for _, h in ipairs(word_hunks(removed[old], added[new], opts)) do
          rems[#rems + 1] = { old, h.type, h.rs - 1, h.rs - 1 + h.rc }
          adds[#adds + 1] = { new, h.type, h.as - 1, h.as - 1 + h.ac }
        end
      end
    end
  end
  return rems, adds
end

return M
