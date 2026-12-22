local M = {}
local api, fn = vim.api, vim.fn

-- Positions use one-based lines and zero-based byte columns.
local function lines(first, last)
  if first <= last then return { first, 0 }, { last, 0 }, true end
end

local function buffer(inner)
  local last = api.nvim_buf_line_count(0)
  if inner then return lines(fn.nextnonblank(1), fn.prevnonblank(last)) end
  return lines(1, last)
end

local function word(inner, row, col, digits)
  local s = api.nvim_get_current_line()
  local pattern = digits and [[\d\+]] or table.concat({
    [=[[[:upper:]]\+\ze[[:upper:]][[:lower:]]]=], -- HTTP before Server
    [=[[[:upper:]]\?[[:lower:]]\+]=], [=[[[:upper:]]\+]=], [[\d\+]], [=[[[:alpha:]]]=],
  }, [[\|]])
  local start = 0
  while start < #s do
    local _, a, b = unpack(fn.matchstrpos(s, pattern, start))
    if a < 0 then return end
    if b > col then
      if not inner and not digits then
        if s:sub(b + 1, b + 1):match("[_-]") then
          b = b + 1
        elseif a > 0 and s:sub(a, a):match("[_-]") then
          a = a - 1
        end
      end
      return { row, a }, { row, b }
    end
    start = b
  end
end

local function call(inner, row, col)
  local text = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n")
  local here = api.nvim_buf_get_offset(0, row - 1) + col + 1
  local stack, quote, escape = {}
  local function pos(i)
    local line = fn.byte2line(i)
    return { line, i - fn.line2byte(line) }
  end
  for i = 1, #text do
    local ch = text:sub(i, i)
    if quote then
      if escape then escape = false
      elseif ch == "\\" then escape = true
      elseif ch == quote or ch == "\n" and quote ~= "`" then quote = nil end
    elseif ch == '"' or ch == "'" or ch == "`" then
      quote = ch
    elseif ch == "(" then
      stack[#stack + 1] = i
    elseif ch == ")" and #stack > 0 then
      local open = table.remove(stack)
      if i >= here then
        local start = open - 1
        while start > 0 and text:sub(start, start):match("[ \t]") do start = start - 1 end
        local finish = start
        while start > 0 and text:sub(start, start):match("[%w_.$:\128-\255]") do start = start - 1 end
        if finish > start and start < here then
          if inner then return pos(open + 1), pos(i) end
          return pos(start + 1), pos(i + 1)
        end
      end
    end
  end
end

local function indented(inner, row)
  local first = fn.prevnonblank(row)
  while first > 0 do
    local level = fn.indent(first)
    local body = fn.nextnonblank(first + 1)
    if body > 0 and fn.indent(body) > level then
      local last, next_line = body, fn.nextnonblank(body + 1)
      while next_line > 0 and fn.indent(next_line) > level do
        last, next_line = next_line, fn.nextnonblank(next_line + 1)
      end
      local close = fn.getline(next_line):match("^%s*([%w}]+)")
      local ending = ({ ["end"] = true, ["}"] = true, fi = true, done = true })[close] and next_line or last
      if ending >= row then
        if inner then return lines(body, last) end
        return lines(first, ending)
      end
    end
    first = fn.prevnonblank(first - 1)
  end
end

local bodies = { block = true, statement_block = true, compound_statement = true,
  do_group = true, switch_body = true, match_block = true, function_body = true }
local statements = {}
for _, kind in ipairs({
  "if_statement", "if_expression", "elseif_clause", "elif_clause", "else_clause",
  "for_statement", "for_in_statement", "for_expression", "c_style_for_statement",
  "while_statement", "while_expression", "repeat_statement", "do_statement", "loop_expression",
  "switch_statement", "expression_switch_statement", "type_switch_statement", "switch_case",
  "case_statement", "case_item", "expression_case", "match_expression", "match_statement", "match_arm",
  "try_statement", "catch_clause", "except_clause", "finally_clause",
  "function_definition", "function_declaration", "function_expression", "function_item",
  "method_definition", "method_declaration", "arrow_function", "func_literal",
}) do statements[kind] = true end

local function syntax_node(row, col)
  local ok, parser = pcall(vim.treesitter.get_parser, 0)
  local tree = ok and parser and parser:parse()[1]
  if not tree then return end
  col = math.max(col, (fn.getline(row):find("%S") or 1) - 1)
  return tree:root():named_descendant_for_range(row - 1, col, row - 1, col)
end

local function jsx(inner, row, col)
  local node = syntax_node(row, col)
  while node and node:type() ~= "jsx_element" do node = node:parent() end
  if not node then return end
  local open, close = node:field("open_tag")[1], node:field("close_tag")[1]
  if not open or not close then return end
  local sr, sc, er, ec = node:range()
  if inner then
    sr, sc = open:end_()
    er, ec = close:start()
  end
  return { sr + 1, sc }, { er + 1, ec }
end

local function block(inner, row, col)
  local node = syntax_node(row, col)
  local function statement(n)
    return statements[n:type()]
  end
  while node and not bodies[node:type()] and not statement(node) do node = node:parent() end
  if not node then return indented(inner, row) end
  local body = bodies[node:type()] and node
  if body and node:parent() and statement(node:parent()) then node = node:parent() end
  local sr, sc, er, ec = node:range()
  if inner then
    body = body or node:field("body")[1] or node:field("consequence")[1]
    if not body then
      for child in node:iter_children() do
        if bodies[child:type()] then body = child break end
      end
    end
    if not body then return lines(sr + 2, er) end
    local br, bc, lr, lc = body:range()
    local first, last = body:child(0), body:child(body:child_count() - 1)
    if first and last and (first:type() == "{" or first:type() == "do") then
      br, bc = first:end_()
      lr, lc = last:start()
      if br < lr then return lines(br + 2, lr) end
    elseif br > sr and (lr < er or lc == ec) then
      return lines(br + 1, lr + 1)
    end
    return { br + 1, bc }, { lr + 1, lc }
  end
  if fn.getline(sr + 1):sub(1, sc):match("^%s*$") and fn.getline(er + 1):sub(ec + 1):match("^%s*$") then
    return lines(sr + 1, er + 1)
  end
  return { sr + 1, sc }, { er + 1, ec }
end

local function select_object(find, inner)
  local first, last, whole = find(inner, unpack(api.nvim_win_get_cursor(0)))
  if not first or first[1] == 0 or not whole and vim.deep_equal(first, last) then return end
  if not whole and vim.o.selection ~= "exclusive" then
    if last[2] == 0 then
      last = { last[1] - 1, #fn.getline(last[1] - 1) }
    else
      local text = fn.getline(last[1]):sub(1, last[2])
      last[2] = vim.str_byteindex(text, "utf-32", vim.str_utfindex(text, "utf-32") - 1)
    end
  end
  if fn.mode():match("^[vV\22]") then vim.cmd("normal! \27") end
  vim.cmd(whole and "normal! V" or "normal! v")
  -- Moving both endpoints in Visual mode also permits a start on a newline.
  api.nvim_win_set_cursor(0, first)
  vim.cmd("normal! o")
  api.nvim_win_set_cursor(0, last)
end

function M.setup(opts)
  local objects = { o = block, e = word, g = buffer, u = call,
    d = function(inner, row, col) return word(inner, row, col, true) end }
  for _, prefix in ipairs({ "a", "i" }) do
    -- Native tags balance HTML/XML. JSX expressions may contain a literal >.
    local tag = prefix .. "t"
    local plug = "<Plug>(weld-jsx-" .. tag .. ")"
    vim.keymap.set({ "o", "x" }, plug, function() select_object(jsx, prefix == "i") end)
    vim.keymap.set({ "o", "x" }, tag, function()
      if vim.bo.filetype:find("react") or vim.bo.filetype == "javascript" then
        if jsx(false, unpack(api.nvim_win_get_cursor(0))) then return plug end
      end
      return tag
    end, { expr = true, desc = "Tag object" })
    for key, find in pairs(objects) do
      vim.keymap.set({ "o", "x" }, prefix .. key, function()
        select_object(find, prefix == "i")
      end, { desc = "Weld text object " .. prefix .. key })
    end
  end
end

return M
