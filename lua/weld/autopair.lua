-- Derived from ultimate-autopair.nvim v0.6 (MIT, altermo), with its default configuration built in.
local M = {}
local api, fn = vim.api, vim.fn

local function keycode(s)
  return api.nvim_replace_termcodes(s, true, true, true)
end
local K = {
  bs = keycode("<BS>"), del = keycode("<Del>"), left = keycode("<Left>"), right = keycode("<Right>"),
  home = keycode("<Home>"), ["end"] = keycode("<End>"), up = keycode("<Up>"), down = keycode("<Down>"),
  noundo = keycode("<C-g>U"),
}
local MAX_LINES = 500

local function not_lisp(f)
  return not f.in_lisp() or f.in_string()
end

local PAIRS = {
  { "[", "]", fly = true, dosuround = true, newline = true, space = true, multiline = true },
  { "(", ")", fly = true, dosuround = true, newline = true, space = true, multiline = true },
  { "{", "}", fly = true, dosuround = true, newline = true, space = true, multiline = true },
  {
    '"', '"', suround = true,
    cond = function(f, o)
      return f.ft() ~= "vim" or (not o.line:sub(1, o.col - 1):match("^%s*$") and o.line:sub(o.col - 1, o.col - 1) ~= "@")
    end,
  },
  { "'", "'", suround = true, cond = not_lisp, alpha = true, nft = { "tex", "rust" } },
  { "`", "`", cond = not_lisp, nft = { "tex" } },
  { "``", "''", ft = { "tex" }, multiline = true },
  { "```", "```", newline = true, ft = { "markdown" }, multiline = true },
  { "<!--", "-->", ft = { "markdown", "html" }, space = true, multiline = true },
  { '"""', '"""', newline = true, ft = { "python" }, multiline = true },
  { "'''", "'''", newline = true, ft = { "python" }, multiline = true },
}

local SEPARATE = {}
for _, node in ipairs({
  "comment", "string", "char", "character", "raw_string", "char_literal", "string_literal", "string_value",
  "str_lit", "char_lit", "interpreted_string_literal", "raw_string_literal", "rune_literal",
  "quoted_attribute_value", "template_string", "LINESTRING", "STRINGLITERALSINGLE", "CHAR_LITERAL",
  "string_literals", "character_literal", "line_comment", "block_comment", "nesting_block_comment",
  "multiline_comment", "line_string_literal", "multi_line_string_literal",
}) do
  SEPARATE[node] = true
end
local STRING = { string = true, raw_string = true }
local WARP_SKIP = { string = true, raw_string = true, string_literals = true, character_literal = true }

local LANG_FT = {
  markdown_inline = "markdown", bash = "sh", latex = "tex", glimmer = "handlebars", tsx = "typescriptreact",
}

-- Actions -------------------------------------------------------------------

local incmd = false

local function act(actions)
  local out = {}
  for _, a in ipairs(actions) do
    if type(a) == "string" then
      out[#out + 1] = a
    else
      local op, x, y = a[1], a[2], a[3]
      if op == "move" then
        op, x = x < 0 and "h" or "l", math.abs(x)
      end
      if op == "newline" then
        out[#out + 1] = "\n"
      elseif op == "home" or op == "end" then
        out[#out + 1] = K[op]
      elseif op == "j" or op == "k" then
        out[#out + 1] = (op == "j" and K.down or K.up):rep(x or 1)
      elseif op == "h" or op == "l" then
        out[#out + 1] = ((incmd and "" or K.noundo) .. (op == "h" and K.left or K.right)):rep(x or 1)
      elseif op == "delete" then
        out[#out + 1] = K.bs:rep(x or 1) .. K.del:rep(y or 0)
      elseif op == "sub" then
        out[#out + 1] = act(x)
      end
    end
  end
  return table.concat(out)
end

-- Editor state --------------------------------------------------------------

local function get_state(key)
  local line, lines, row, col, lnum
  if incmd then
    line, row, col, lnum = fn.getcmdline(), 1, fn.getcmdpos(), 1
    lines = { line }
  else
    lnum, col = fn.line("."), fn.col(".")
    local first = math.max(1, lnum - MAX_LINES)
    lines = api.nvim_buf_get_lines(0, first - 1, lnum + MAX_LINES, false)
    row = lnum - first + 1
    line = lines[row]
  end
  return { key = key, line = line, lines = lines, row = row, col = col, offset = lnum - row, incmd = incmd }
end

-- Every multibyte character becomes one byte, so columns count characters while matching.
local BASE = {}
local function utf8_char(char)
  if not BASE[char] then
    BASE[char] = "\1"
    for c in ("abcdefghijklmnopqrstuvwxyz"):gmatch(".") do
      if fn.match(char, "\\v^[[=" .. c .. "=]]") == 0 then
        BASE[char] = c
        break
      end
    end
  end
  return BASE[char]
end

local function flatten_utf8(o)
  local to_byte, col = {}, o.col
  for row, line in ipairs(o.lines) do
    if line:find("[\128-\255]") then
      local pos = vim.str_utf_pos(line)
      local out = {}
      for i, start in ipairs(pos) do
        local char = line:sub(start, (pos[i + 1] or #line + 1) - 1)
        out[i] = #char == 1 and char or utf8_char(char)
        if row == o.row and start <= o.col then
          col = i
        end
      end
      if row == o.row and o.col == #line + 1 then
        col = #pos + 1
      end
      pos[#pos + 1] = #line + 1
      to_byte[row] = pos
      o.lines[row] = table.concat(out)
    end
  end
  o.line, o.col, o.to_byte = o.lines[o.row], col, to_byte
end

local function byte_col(o, row, col)
  local map = o.to_byte[row]
  return map and map[col] or col
end

local function char_col(o, row, byte)
  local map = o.to_byte[row]
  if not map then
    return byte
  end
  for i = #map, 1, -1 do
    if map[i] <= byte then
      return i
    end
  end
  return 0
end

-- Tree-sitter ---------------------------------------------------------------

local function get_parser(o)
  if o.parser == nil then
    o.parser = false
    if not o.incmd then
      local ok, parser = pcall(vim.treesitter.get_parser, 0, nil, { error = false })
      if ok and parser then
        parser:parse({ o.offset, o.offset + #o.lines })
        o.parser = parser
      end
    end
  end
  return o.parser or nil
end

local function smart_ft(o, row, col)
  if o.incmd then
    return "vim"
  end
  local parser = get_parser(o)
  if not parser then
    return vim.bo.filetype
  end
  local key = row * 0x100000 + col
  o.fts = o.fts or {}
  if not o.fts[key] then
    local l, c = row + o.offset - 1, byte_col(o, row, col) - 1
    local lang = parser:language_for_range({ l, c, l, c }):lang()
    o.fts[key] = LANG_FT[lang] or vim.treesitter.language.get_filetypes(lang)[1] or vim.bo.filetype
  end
  return o.fts[key]
end

local function ts_node(o, row, col, extend, extend_pre)
  local parser = get_parser(o)
  if not parser then
    return
  end
  local key = row * 0x100000 + col
  o.nodes = o.nodes or {}
  if o.nodes[key] == nil then
    local l, c = row + o.offset - 1, byte_col(o, row, col) - 1
    local function get(at)
      return parser:named_node_for_range(
        { l, math.max(0, at - (extend_pre or 0)), l, at + (extend or 0) },
        { ignore_injections = false }
      )
    end
    local node = get(c)
    if node and c ~= 0 and col == #o.lines[row] + 1 then
      local before = get(c - 1)
      if before and select(2, before:end_()) == c then
        node = before
      end
    end
    o.nodes[key] = node or false
  end
  return o.nodes[key] or nil
end

--- Closest ancestor whose type is in `types`, else the root of its tree.
local function in_node(o, row, col, types, m, incheck)
  local node
  if m and m.pair then
    if incheck and m.start then
      node = ts_node(o, row, col, 0, #m.pair - 1)
    else
      node = ts_node(o, row, col, #m.pair)
    end
  else
    node = ts_node(o, row, col)
  end
  while node do
    local parent = node:parent()
    if not parent then
      return node
    end
    if types[node:type()] and not (o.skip and o.skip[node:type()]) then
      local srow, scol = node:start()
      -- A node that begins at the cursor does not contain what is about to be typed.
      if not (incheck and srow == row + o.offset - 1 and scol == byte_col(o, row, col) - 1) then
        return node
      end
    end
    node = parent
  end
end

local function node_range(o, node)
  local srow, scol, erow, ecol = node:range()
  srow, erow = srow + 1 - o.offset, erow + 1 - o.offset
  return srow, char_col(o, srow, scol + 1), erow, char_col(o, erow, ecol)
end

-- Filters: decide whether the pair text at a position counts as a pair ------

local function escaped(line, col)
  local n = 0
  while col - n >= 1 and line:byte(col - n) == 92 do
    n = n + 1
  end
  return n % 2 == 1
end

local function check_cond(m, o, row, col, incheck)
  if not m.cond then
    return true
  end
  local view = { line = o.lines[row], col = col }
  return m.cond({
    ft = function()
      return smart_ft(o, row, col)
    end,
    in_lisp = function()
      local ok, lisp = pcall(vim.filetype.get_option, smart_ft(o, row, col), "lisp")
      return ok and lisp
    end,
    in_string = function()
      local node = in_node(o, row, col, STRING, m, incheck)
      return node and node:parent()
    end,
  }, view)
end

local function check_ft(m, o, row, col)
  if m.ft and not vim.list_contains(m.ft, smart_ft(o, row, col)) then
    return false
  end
  return not (m.nft and vim.list_contains(m.nft, smart_ft(o, row, col)))
end

local function filter(m, o, col, row)
  row = row or o.row
  local line = o.lines[row]
  if escaped(line, col - 1) or not check_ft(m, o, row, col) then
    return false
  end
  local at = o.at
  if at then
    if row < at[1] or row > at[3] or (row == at[1] and col < at[2]) or (row == at[3] and col > at[4]) then
      return false
    end
  end
  local node = in_node(o, row, col, SEPARATE, m)
  if node and node ~= (o.at_node or node:tree():root()) then
    local srow, scol, erow, ecol = node_range(o, node)
    if not (STRING[node:type()] and ((erow == row and ecol == col) or (srow == row and scol == col))) then
      return false
    end
  end
  return check_cond(m, o, row, col)
end

-- Counting open pairs -------------------------------------------------------

--- Scan backwards from (`to_start`) or up to the cursor counting unmatched start pairs.
local function count_start(m, o, col, to_start, count, ret_pos)
  count = count or 0
  local spair, epair = m.start_m.pair, m.end_m.pair
  local first = to_start and (m.multiline and 1 or o.row) or o.row
  local last = to_start and o.row or (m.multiline and #o.lines or o.row)
  local rs, re = spair:reverse(), epair:reverse()
  for row = last, first, -1 do
    local full = o.lines[row]
    local line, len = full, #full
    if row == o.row then
      if to_start then
        line = line:sub(1, col)
        len = #line
      else
        line = line:sub(col)
      end
    end
    local rline = line:reverse()
    local s, e = rline:find(rs, 1, true), rline:find(re, 1, true)
    while s or e do
      local k
      if s and (not e or s < e) then
        k = len - s + 1
        if filter(m.start_m, o, k - #spair + 1, row) then
          count = count - 1
        end
        s = rline:find(rs, s + #rs, true)
      else
        k = len - e + 1
        if filter(m.end_m, o, k - #epair + 1, row) then
          count = count + 1
        end
        e = rline:find(re, e + #re, true)
      end
      if ret_pos and count <= 0 then
        return k, row
      end
      count = math.max(count, 0)
    end
  end
  return not ret_pos and count
end

--- Scan forwards from (`to_end`) or up to the cursor counting unmatched end pairs.
local function count_end(m, o, col, to_end, count, ret_pos)
  count = count or 0
  local spair, epair = m.start_m.pair, m.end_m.pair
  local first = to_end and o.row or (m.multiline and 1 or o.row)
  local last = to_end and (m.multiline and #o.lines or o.row) or o.row
  for row = first, last do
    local line, shift = o.lines[row], 0
    if row == o.row then
      if to_end then
        line, shift = line:sub(col), col - 1
      else
        line = line:sub(1, col)
      end
    end
    local s, e = line:find(spair, 1, true), line:find(epair, 1, true)
    while s or e do
      local k
      if s and (not e or s < e) then
        k = s + shift
        if filter(m.start_m, o, k, row) then
          count = count + 1
        end
        s = line:find(spair, s + #spair, true)
      else
        k = e + shift
        if filter(m.end_m, o, k, row) then
          count = count - 1
        end
        e = line:find(epair, e + #epair, true)
      end
      if ret_pos and count == 0 then
        return k, row
      end
      count = math.max(count, 0)
    end
  end
  return not ret_pos and count
end

--- Same for pairs whose start and end are equal. `where` is nil (before), true (after) or "both".
local function count_same(m, o, col, where, count, ret_pos)
  count = count or 0
  local pair, index, index_row = m.pair, nil, nil
  local first = (where == true or not m.multiline) and o.row or 1
  local last = (not where or not m.multiline) and o.row or #o.lines
  for row = first, last do
    local line, shift = o.lines[row], 0
    if row == o.row then
      if where == true then
        line, shift = line:sub(col), col - 1
      elseif not where then
        line = line:sub(1, col)
      end
    end
    local pos = line:find(pair, 1, true)
    while pos do
      local k = pos + shift
      if (k >= o.col or k <= o.col - #pair or row ~= o.row)
        and filter(count % 2 == 1 and m.end_m or m.start_m, o, k, row)
      then
        count = count + 1
        if not where or not index then
          index, index_row = k, row
        end
      end
      pos = line:find(pair, pos + #pair, true)
    end
  end
  if not ret_pos and count % 2 == 0 then
    return
  end
  return index, index_row
end

local function open_end_after(m, o, col)
  return count_end(m, o, col, true, count_end(m, o, col - 1) + 1, true)
end
local function open_start_before(m, o, col)
  return count_start(m, o, col - 1, true, count_start(m, o, col) + 1, true)
end
local function same_before_and_after(m, o, col)
  local count = count_same(m, o, col - 1) and 1 or 0
  local after = count_same(m, o, col, true, count)
  return count == 1 and not after, count ~= 1 and not after
end
local function same_before_nor_after(m, o, col)
  return select(2, same_before_and_after(m, o, col))
end

local function corresponding(m, o, col)
  if m.start and m.same then
    col = col + #m.pair
    if not count_same(m, o, col - 1) then
      return
    end
    local pos, row = count_same(m, o, col, true, 1, true)
    if not pos then
      return false
    end
    return pos, row
  elseif m.start then
    return count_end(m, o, col + #m.pair, true, 1, true)
  elseif m.same then
    if count_same(m, o, col + #m.pair, true) then
      return
    end
    local pos, row = count_same(m, o, col - 1, false, 1, true)
    if not pos then
      return false
    end
    return pos, row
  end
  return count_start(m, o, col - 1, true, 1, true)
end

-- Pair modules --------------------------------------------------------------

local modules = {}
for _, def in ipairs(PAIRS) do
  local same = def[1] == def[2]
  local s = setmetatable({ pair = def[1], key = def[1]:sub(-1), start = true, same = same }, { __index = def })
  local e = setmetatable({ pair = def[2], key = def[2]:sub(1, 1), same = same }, { __index = def })
  s.start_m, s.end_m, e.start_m, e.end_m = s, e, s, e
  modules[#modules + 1] = e
  modules[#modules + 1] = s
end
do
  local order = {}
  for i, m in ipairs(modules) do
    order[m] = i
  end
  table.sort(modules, function(a, b)
    if #a.pair ~= #b.pair then
      return #a.pair > #b.pair
    elseif not a.start ~= not b.start then
      return not a.start
    end
    return order[a] < order[b]
  end)
end

local function pairs_at(o, col, start, next_, pred)
  local ret = {}
  for _, m in ipairs(modules) do
    local at = next_ and col or col - #m.pair
    if not m.start == not start and at >= 1 and o.line:sub(at, at + #m.pair - 1) == m.pair
      and (not pred or pred(m)) and filter(m, o, at)
    then
      ret[#ret + 1] = m
    end
  end
  return ret
end

local function pair_and_end(o, col, prev, pred)
  for _, m in ipairs(pairs_at(o, col, true, not prev, pred)) do
    local pos, row = corresponding(m, o, col - (prev and #m.pair or 0))
    if pos then
      return m, pos, row
    end
  end
end

local function view(o, col, row)
  return setmetatable({ col = col, row = row, line = o.lines[row] }, { __index = o })
end

local ALPHA = "\\v[[=a=][=b=][=c=][=d=][=e=][=f=][=g=][=h=][=i=][=j=][=k=][=l=][=m=][=n=][=o=][=p=][=q=][=r=]"
  .. "[=s=][=t=][=u=][=v=][=w=][=x=][=y=][=z=][:keyword:]]$"

--- A quote right after a letter is an apostrophe, except after a Python string prefix.
local function after_letter(o)
  local ft, before = smart_ft(o, o.row, o.col), o.line:sub(1, o.col - 1)
  if not o.incmd and ft == "python" and fn.match(before, [[\v\c<((r[fb])|([fb]r)|[frub])$]]) >= 0 then
    return false
  end
  local keyword = vim.bo.iskeyword
  local ok, value = pcall(vim.filetype.get_option, ft, "iskeyword")
  if ok and value ~= keyword then
    vim.bo.iskeyword = value
  end
  local hit = vim.regex(ALPHA):match_str(before) ~= nil
  if vim.bo.iskeyword ~= keyword then
    vim.bo.iskeyword = keyword
  end
  return hit
end

local function surround(m, o)
  if not m.dosuround then
    return
  end
  local pair, index, row = pair_and_end(o, o.col, nil, function(p)
    return p.suround
  end)
  if not pair or (not pair.multiline and row ~= o.row) or open_end_after(m, o, o.col - #m.pair + 1) then
    return
  end
  return act({
    { "j", row - o.row }, { "home" }, { "l", index + #pair.end_m.pair - 1 }, m.end_m.pair,
    { "k", row - o.row }, { "home" }, { "l", o.col - 1 }, m.pair:sub(-1),
  })
end

--- Jump over a chain of closing pairs and spaces to the closing pair that was typed.
local function fly(m, o)
  if not m.fly or o.line:sub(o.col, o.col + #m.pair - 1) == m.pair then
    return
  end
  local function can_fly(p)
    return p.fly
  end
  local i = o.col
  while i <= #o.line do
    local pair = pairs_at(o, i, false, true, can_fly)[1]
    if pair and pair.pair == m.pair and corresponding(pair, o, i) then
      return act({ { "l", i - o.col + #m.pair } })
    elseif not pair and o.line:sub(i, i) ~= " " and #pairs_at(o, i, true, true, can_fly) == 0 then
      return
    end
    i = i + (pair and #pair.pair or 1)
  end
end

local function insert_pair(m, o)
  if m.start then
    if m.alpha and after_letter(o) then
      return
    end
    local keys = surround(m, o)
    if keys then
      return keys
    end
    if o.line:sub(o.col - #m.pair + 1, o.col - 1) ~= m.pair:sub(1, -2) then
      return
    end
    if m.same then
      if count_same(m, o, nil, "both") then
        return
      end
    elseif open_end_after(m, o, o.col) then
      return
    end
    local close = m.end_m.pair
    if o.line:sub(o.col, o.col + #close - 2) == close:sub(-1) then
      close = close:sub(1, -2)
    end
    return act({ m.pair:sub(-1), close, { "h", #close } })
  end
  local keys = fly(m, o)
  if keys then
    return keys
  end
  if o.line:sub(o.col, o.col - 1 + #m.pair) ~= m.pair then
    return
  end
  if m.same then
    if not same_before_and_after(m, o, o.col) then
      return
    end
  else
    local after, before = count_start(m, o, o.col), count_end(m, o, o.col - 1)
    if before == 0 or before > after then
      return
    end
  end
  return act({ { "l", #m.pair } })
end

-- Backspace -----------------------------------------------------------------

--- `(⏎|⏎)` joins back into `(|)`.
local function backspace_lines(m, o)
  if m.newline == false or o.incmd or not m.multiline or o.col ~= 1 then
    return
  end
  local above, below = o.lines[o.row - 1], o.lines[o.row + 1]
  if not above or not below or above:sub(-#m.pair) ~= m.pair then
    return
  end
  local close, start = m.end_m.pair, below:find("[^%s]")
  if not start or (m.same and same_before_nor_after(m, o, o.col)) then
    return
  end
  if below:sub(start, start + #close - 1) == close
    and filter(m, o, #above - #m.pair + 1, o.row - 1) and filter(m, o, 1, o.row + 1)
  then
    return act({ { "end" }, { "delete", 0, start }, { "k", 1 }, { "end" }, { "delete", 0, o.col } })
  end
end

local function backspace_pair(m, o)
  local open, close = m.start_m.pair, m.end_m.pair
  local col, line = o.col, o.line
  if not m.start then
    if line:sub(math.max(1, col - #open - #close), col - 1) == open .. close
      and (m.same and same_before_nor_after(m, o, col) or not m.same and not open_end_after(m, o, col))
      and filter(m, o, col - #close) and filter(m, o, col - #close - #open)
    then
      return act({ { "delete", #open + #close } })
    end
    return
  end
  if col > #open and line:sub(col - #open, col - 1) == open and filter(m, o, col - #open) then
    if line:sub(col, col + #close - 1) == close and filter(m, o, col)
      and not (m.same and count_same(m, o, col, "both") or not m.same and open_start_before(m, o, col))
    then
      return act({ { "delete", #open, #close } })
    end
    if not m.same and not open_start_before(m, o, col) then
      local pos, row = corresponding(m, o, col - #open)
      if pos then
        return act({
          { "j", row - o.row }, { "home" }, { "move", pos - 1 }, { "delete", 0, #close },
          { "k", row - o.row }, { "home" }, { "move", col - 1 }, { "delete", #open },
        })
      end
    end
  end
  return backspace_lines(m, o)
end

--- Position and balance of the spaces that pad the pair around the cursor.
local function space_pair(o)
  local from = o.line:sub(1, o.col - 1):match("^.*[^ ]()")
  if not from then
    return
  end
  local m = pairs_at(o, from, true, false, function(p)
    return p.space
  end)[1]
  return from, m
end

local function backspace_space(o)
  if o.line:sub(o.col - 1, o.col - 1) ~= " " then
    return
  end
  local from, m = space_pair(o)
  if not m then
    return
  end
  local index, row = corresponding(m, o, from - #m.pair)
  if not index or row ~= o.row then
    return
  end
  local inner = o.line:sub(from, index - 1)
  if inner:find("[^ ]") then
    if #inner:match("^ *") > #inner:match(" *$") then
      return
    end
    return act({
      { "h" }, { "delete", 0, 1 }, { "l", index - o.col - 1 }, { "delete", 0, 1 }, { "h", index - o.col - 1 },
    })
  end
  if o.col - from > index - o.col then
    return
  end
  return act({ { "h" }, { "delete", 0, 2 } })
end

local function backspace(o)
  for _, m in ipairs(modules) do
    local keys = backspace_pair(m, o)
    if keys then
      return keys
    end
  end
  return backspace_space(o)
end

-- Newline and space ---------------------------------------------------------

local function newline_pair(m, o)
  if not m.newline then
    return
  end
  local col, line = o.col, o.line
  if m.start then
    if col <= #m.pair or line:sub(col - #m.pair, col - 1) ~= m.pair then
      return
    end
    if m.same then
      if line:sub(col, col + #m.pair - 1) == m.pair and filter(m, o, col - #m.pair) and filter(m, o, col) then
        return act({ { "newline" }, { "k" }, { "end" }, { "newline" } })
      end
      return
    end
    local pos, row = corresponding(m, o, col - #m.pair)
    if not pos or row ~= o.row or not filter(m, o, col - #m.pair) then
      return
    end
    return act({ { "l", pos - col }, { "newline" }, { "k" }, { "home" }, { "l", col - 1 }, { "newline" } })
  end
  if line:sub(col, col + #m.pair - 1) == m.pair and filter(m, o, col) then
    local pos, row = corresponding(m, o, col)
    if not pos or row ~= o.row then
      return
    end
    local leader = vim.o.formatoptions:find("r")
        and vim.o.comments:match("s%w*:" .. vim.pesc(m.start_m.pair) .. ",m%w*:(.-,)e%w*:" .. vim.pesc(m.pair))
      or ""
    return act({
      { "newline" }, { "delete", #leader }, { "k" }, { "home" }, { "l", col - 1 }, { "newline" },
    })
  end
end

local function newline(o)
  local ok, lisp = pcall(vim.filetype.get_option, smart_ft(o, o.row, o.col), "lisp")
  if ok and lisp then
    return
  end
  for _, m in ipairs(modules) do
    local keys = newline_pair(m, o)
    if keys then
      return keys
    end
  end
  if require("weld.web").between_tags(o.line:sub(1, o.col - 1), o.line:sub(o.col)) then
    return act({ { "newline" }, { "k" }, { "end" }, { "newline" } })
  end
end

local CHECKBOX = [=[\v^\s*([+*-]|(\d+\.))\s\[\]$]=]
local CHECKBOX_FT = { markdown = true, vimwiki = true, org = true }

local function space(o)
  local from, m = space_pair(o)
  if not m then
    return
  end
  if fn.match(o.line:sub(1, o.col), CHECKBOX) >= 0 and CHECKBOX_FT[smart_ft(o, o.row, o.col)] then
    return
  end
  local index, row = corresponding(m, o, from - #m.pair)
  if not index or row ~= o.row then
    return
  end
  local missing = (o.col - from) - #o.line:sub(o.col, index - 1):match(" *$")
  if missing < 0 then
    return
  end
  return act({ " ", { "l", index - o.col }, (" "):rep(missing + 1), { "h", index - o.col + missing + 1 } })
end

-- Fast warp -----------------------------------------------------------------

local LITERAL = "\22" -- <C-v>: a bracket typed at the start of a line must not reindent it

local function move_pair(before, p, after)
  local ret = { { "delete", 0, #p } }
  vim.list_extend(ret, before)
  vim.list_extend(ret, { p, { "h", #p } })
  return ret, after
end

local function is_word(line, col)
  return vim.regex("^\\k"):match_str(line:sub(col)) ~= nil
end

local function warp_forward(o, m)
  local p, line = m.pair, o.line
  for i = o.col + #p, #line do
    if o.col + #p == i then
      local pair, pos, row = pair_and_end(o, i)
      if pair then
        return move_pair({
          { "j", row - o.row }, { "home" }, { "l", pos - #p + #pair.end_m.pair - (o.row == row and 1 or 0) },
        }, p, row - o.row)
      end
    elseif pairs_at(o, i, true, true)[1] then
      return move_pair({ { "l", i - o.col - #p } }, p)
    end
    local close = pairs_at(o, i, false, true)[1]
    if close and not (close.same and same_before_nor_after(close, o, i)) then
      return move_pair({ { "l", i - o.col - #p } }, p)
    end
    if is_word(line, i) then
      while is_word(line, i) do
        i = i + 1
      end
      return move_pair({ { "l", i - o.col - #p } }, p)
    end
  end
  if o.col ~= #line + 1 - #p then
    return move_pair({ { "end" } }, p)
  elseif m.multiline and o.row < #o.lines then
    return move_pair({ { "j", 1 }, { "home" }, LITERAL }, p, 1)
  end
end

local function warp_backward(o, m)
  local p, line = m.pair, o.line
  for i = o.col - 1, 1, -1 do
    if o.col - 1 == i then
      for _, close in ipairs(pairs_at(o, i, false, true)) do
        local pos, row = corresponding(close, o, i)
        if pos then
          return move_pair(
            { { "k", o.row - row }, { "home" }, { "l", pos - #close.start_m.pair } },
            p, o.row - row
          )
        end
      end
    elseif pairs_at(o, i, false, true)[1] then
      return move_pair({ { "h", o.col - i - 1 } }, p)
    end
    local open = pairs_at(o, i, true, true)[1]
    if open and not (open.same and not same_before_nor_after(open, o, i)) then
      return move_pair({ { "h", o.col - i - #p } }, p)
    end
    if i ~= o.col - 1 and is_word(line, i) and not is_word(line, i + 1) then
      return move_pair({ { "h", o.col - i - 1 } }, p)
    end
  end
  if o.col ~= 1 then
    return move_pair({ { "home" }, LITERAL }, p)
  elseif m.multiline and o.row > 1 then
    return move_pair({ { "k", 1 }, { "end" } }, p, -1)
  end
end

local function warp(o, step, reverse)
  local target, _, col, row = o, pair_and_end(o, o.col, true)
  if col then
    target = view(o, col, row)
  end
  local m = pairs_at(target, target.col, false, true)[1]
  if not m then
    return
  end
  local ret, down = step(target, m)
  if not ret or not col then
    return ret and act(ret)
  end
  down = (down or 0)
  if reverse and target.col ~= 1 then
    down = -down
  end
  return act({
    { "j", row - o.row }, { "home" }, { "l", col - 1 }, { "sub", ret },
    { "k", row - o.row + down }, { "home" }, { "l", o.col - 1 },
  })
end

-- Close every open pair before the cursor -----------------------------------

local function close(o)
  local open, i = {}, 1
  while i < o.col do
    local m = pairs_at(o, i, true, true)[1]
    if m then
      local pos = corresponding(m, o, i)
      if pos == false then
        table.insert(open, 1, m.end_m.pair)
      elseif pos and pos >= o.col then
        open = {}
      end
      i = i + #m.pair
    else
      i = i + 1
    end
  end
  local text = table.concat(open)
  return act({ text, { "h", #text } })
end

-- Dispatch ------------------------------------------------------------------

local SKIP_CMDTYPE = { ["/"] = true, ["?"] = true, ["@"] = true, ["-"] = true }
local MAPS = {
  { "<BS>", backspace, desc = "autopairs backspace key map" },
  { "<CR>", newline, desc = "autopairs newline key map", insert_only = true },
  { " ", space, desc = "autopairs space key map" },
  { "<A-e>", function(o) return warp(o, warp_forward) end, desc = "autopairs fastwarp key map", quiet = true,
    skip = WARP_SKIP },
  { "<A-E>", function(o) return warp(o, warp_backward, true) end, desc = "autopairs reverse fastwarp key map",
    quiet = true },
  { "<A-)>", close, desc = "autopairs close key map", quiet = true },
}

--- Keep insert-mode abbreviations working: `<C-]>` first when the key would have triggered one.
local function with_abbrev(keys)
  local first = keys:sub(1, 1)
  if first == "\r" or vim.regex("[^[:keyword:][:cntrl:]\128]"):match_str(first) then
    return "\29" .. keys
  end
  return keys
end

--- Prepare the state for one module: remember the string/comment around the cursor.
local function run_module(m, o, run)
  local col = m.start and o.col - #m.pair or o.col - 1
  if escaped(o.line, col) or not check_ft(m, o, o.row, o.col) then
    return
  end
  o.skip, o.at, o.at_node, o.nodes = m.skip, nil, nil, nil
  local node = in_node(o, o.row, o.col, SEPARATE, m, true)
  if node then
    o.at_node, o.at = node, { node_range(o, node) }
  end
  if not check_cond(m, o, o.row, o.col, true) then
    return
  end
  return run(o)
end

local redraw_saved
local function without_flicker()
  if vim.go.lazyredraw or redraw_saved then
    return
  end
  redraw_saved, vim.go.lazyredraw = true, true
  vim.schedule(function()
    redraw_saved, vim.go.lazyredraw = nil, false
  end)
end

--- Keys to feed for `key` in the current insert or command-line state.
function M.keys(key, map)
  local mode = fn.mode()
  incmd = mode == "c"
  if mode ~= "i" and mode ~= "c" then
    return key
  end
  if mode == "i" and require("weld.web").swallows(key) then
    return ""
  end
  local o = get_state(key)
  if not (incmd and SKIP_CMDTYPE[fn.getcmdtype()]) and vim.bo.filetype ~= "TelescopePrompt" then
    flatten_utf8(o)
    if map then
      local keys = run_module(map, o, map[2])
      if keys then
        return with_abbrev(keys)
      end
    else
      for _, m in ipairs(modules) do
        if m.key == key then
          local keys = run_module(m, o, function()
            return insert_pair(m, o)
          end)
          if keys then
            return with_abbrev(keys)
          end
        end
      end
    end
  end
  return map and map.quiet and "" or with_abbrev(key)
end

function M.setup()
  local function map(modes, lhs, desc, spec)
    local raw = keycode(lhs)
    vim.keymap.set(modes, lhs, function()
      without_flicker()
      return M.keys(raw, spec)
    end, { expr = true, replace_keycodes = false, desc = desc })
  end
  local seen = {}
  for _, m in ipairs(modules) do
    if not seen[m.key] then
      seen[m.key] = true
      map({ "i", "c" }, m.key, ("autopairs pair: %s,%s"):format(m[1], m[2]))
    end
  end
  for _, spec in ipairs(MAPS) do
    map(spec.insert_only and "i" or { "i", "c" }, spec[1], spec.desc, spec)
  end
end

return M
