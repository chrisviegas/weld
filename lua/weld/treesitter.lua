local M = {}
local api, ts = vim.api, vim.treesitter

local function eligible(buf)
  local bt = vim.bo[buf].buftype
  local lines = api.nvim_buf_line_count(buf)
  return (bt == "" or bt == "help") and lines <= 10000
    and api.nvim_buf_get_offset(buf, lines) <= 1024 * 1024
end

local function language(buf)
  local ft = vim.bo[buf].filetype
  return ts.language.get_lang(ft) or ft
end

local function start(buf)
  if vim.b[buf].weld_ts_disabled == true or not eligible(buf) or language(buf) == "" then return end
  if not pcall(ts.start, buf, language(buf)) or not ts.highlighter.active[buf] then return end
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local wo = vim.wo[win][0]
    if not vim.w[win].weld_fold_init then
      wo.foldlevel = 99
      vim.w[win].weld_fold_init = true
    end
    wo.foldexpr = "v:lua.vim.treesitter.foldexpr()"
    wo.foldmethod = "expr"
  end
end

local function query(lang)
  local ok, q = pcall(ts.query.get, lang, "textobjects")
  if ok then return q end
end

-- Use absolute, zero-based byte offsets and exclusive ends throughout.
local function offset(row, col)
  return api.nvim_buf_get_offset(0, row) + col
end

local function position(byte)
  local line = vim.fn.byte2line(byte + 1)
  return { line, byte - vim.fn.line2byte(line) + 1 }
end

local function range(node)
  local sr, sc, er, ec = node:range()
  return offset(sr, sc), offset(er, ec)
end

local function argument(node, text)
  local s, e = range(node)
  local next_node, prev = node:next_sibling(), node:prev_sibling()
  if next_node and next_node:type() == "," then
    e = select(2, range(next_node))
    e = (text:find("[^ \t]", e + 1) or e + 1) - 1
  elseif prev and prev:type() == "," then
    s = range(prev)
  end
  return s, e
end

local containers = {
  block = true, statement_block = true, compound_statement = true,
  class_body = true, interface_body = true, object_type = true, field_declaration_list = true,
  table_constructor = true, array = true, object = true, declaration_list = true,
}

local function inside(node, text)
  if node:type() == "struct_type" then node = node:named_child(0) or node end
  local s, e = range(node)
  if node:type() == "table" or node:type() == "table_array_element" then
    for child in node:iter_children() do
      if child:type() == "pair" then return range(child), e end
    end
    return s, s
  elseif node:type() == "element" or node:type() == "do_group" then
    local first, last = node:child(0), node:child(node:child_count() - 1)
    if not first or not last then return s, s end
    s, e = select(2, range(first)), range(last)
  elseif containers[node:type()] and text:sub(s + 1, s + 1):match("[{[]") then
    s, e = s + 1, e - 1
  else
    return s, e
  end
  local body = text:sub(s + 1, e)
  return s + #body:match("^%s*"), e - #body:match("%s*$")
end

local fallback = {
  ["function"] = { "function_item", "function_definition", "function_declaration",
    "method_definition", "method_declaration", "method", "lambda", "closure_expression" },
  class = { "class_definition", "class_declaration", "class", "struct_item", "enum_item",
    "trait_item", "impl_item", "type_declaration", "interface_declaration" },
  block = { "if_statement", "if_expression", "for_statement", "for_expression",
    "while_statement", "while_expression", "loop_expression", "block", "compound_statement" },
  parameter = { "arguments", "argument_list", "parameters", "parameter_list", "formal_parameters" },
}

local function walk(node, kind, emit)
  if vim.tbl_contains(fallback[kind], node:type()) then
    if kind == "parameter" then
      for child in node:iter_children() do
        if child:named() then emit(child, child) end
      end
    else
      emit(node, node:field("body")[1] or node:field("consequence")[1] or node)
    end
  end
  for child in node:iter_children() do
    if child:named() then walk(child, kind, emit) end
  end
end

local function matches(kind, inner)
  local result = {}
  if not eligible(0) then return result end
  local ok, parser = pcall(ts.get_parser, 0)
  if not ok or not parser then return result end
  local tree = parser:parse()[1]
  if not tree then return result end
  local text = table.concat(api.nvim_buf_get_lines(0, 0, -1, false), "\n") .. "\n"
  local function emit(outer, body)
    if inner and not body then return end
    local node = inner and body or outer
    if not node or node:type() == "comment" then return end
    local s, e = range(node)
    if inner and kind ~= "parameter" then
      s, e = inside(node, text)
    elseif not inner and kind == "parameter" and outer == body then
      s, e = argument(node, text)
    end
    while e > s and text:sub(e, e) == "\n" do e = e - 1 end
    if s >= e then return end
    local a, b = range(outer or node)
    local last = e - 1
    while last > s and text:byte(last + 1) >= 128 and text:byte(last + 1) < 192 do
      last = last - 1
    end
    result[#result + 1] = { s = s, e = e, last = last, a = a, b = b }
  end
  local q = query(parser:lang())
  if not q then
    walk(tree:root(), kind, emit)
  else
    for _, match in q:iter_matches(tree:root(), 0, 0, -1) do
      local outer, body
      for id, nodes in pairs(match) do
        local name, side = q.captures[id]:match("^(%w+)%.(%w+)$")
        if name == kind or (kind == "block" and (name == "conditional" or name == "loop")) then
          if side == "outer" then outer = nodes[1] else body = nodes[1] end
        end
      end
      if outer or body then emit(outer or body, body) end
    end
  end
  return result
end

local function cursor()
  local p = api.nvim_win_get_cursor(0)
  return offset(p[1] - 1, p[2])
end

local function move(kind, forward, finish)
  if kind == "class" and not finish and vim.wo.diff then
    return vim.cmd("normal! " .. vim.v.count1 .. (forward and "]c" or "[c"))
  end
  local here, targets, seen = cursor(), {}, {}
  for _, r in ipairs(matches(kind, kind == "parameter")) do
    local pos = finish and r.last or r.s
    if not seen[pos] and (forward and pos > here or not forward and pos < here) then
      targets[#targets + 1], seen[pos] = pos, true
    end
  end
  table.sort(targets)
  local target = targets[forward and vim.v.count1 or #targets + 1 - vim.v.count1]
  if target then
    vim.cmd("normal! m'")
    if finish and vim.fn.mode(1) == "no" then vim.cmd("normal! v") end
    api.nvim_win_set_cursor(0, position(target))
  end
end

local function select_object(kind, inner)
  local here, candidates = cursor(), {}
  local limit = here - vim.fn.col(".") + vim.fn.col("$")
  for _, r in ipairs(matches(kind, inner)) do
    if r.b > here and r.a < limit then candidates[#candidates + 1] = r end
  end
  table.sort(candidates, function(a, b)
    local da, db = math.max(0, a.a - here), math.max(0, b.a - here)
    if da ~= db then return da < db end
    return a.b - a.a < b.b - b.a
  end)
  local r = candidates[vim.v.count1]
  if not r then return end
  local first, last = position(r.s), position(r.last)
  local linewise = kind ~= "parameter" and vim.fn.getline(first[1]):sub(1, first[2]):match("^%s*$")
    and vim.fn.getline(last[1]):sub(last[2] + r.e - r.last + 1):match("^%s*$")
  if vim.fn.mode():match("^[vV\22]") then vim.cmd("normal! \27") end
  api.nvim_win_set_cursor(0, first)
  vim.cmd(linewise and "normal! V" or "normal! v")
  if not linewise and vim.o.selection == "exclusive" then last = position(r.e) end
  api.nvim_win_set_cursor(0, last)
end

function M.setup(opts)
  local site = vim.fn.expand("~/.local/share/nvim/site")
  if vim.fn.isdirectory(site) == 1 and not vim.tbl_contains(vim.opt.rtp:get(), site) then
    vim.opt.rtp:append(site)
  end
  for ft, lang in pairs({ sh = "bash", typescriptreact = "tsx", javascriptreact = "javascript", help = "vimdoc" }) do
    local ok, loaded = pcall(ts.language.add, lang)
    if ok and loaded then ts.language.register(lang, ft) end
  end
  api.nvim_create_autocmd({ "FileType", "BufWinEnter" }, {
    group = api.nvim_create_augroup("WeldTreesitter", { clear = true }),
    callback = function(ev) start(ev.buf) end,
  })
  local map = vim.keymap.set
  map({ "n", "x" }, "<C-space>", function() pcall(ts.select, "parent", vim.v.count1) end,
    { desc = "Expand syntax selection" })
  map("x", "<BS>", function() pcall(ts.select, "child", vim.v.count1) end,
    { desc = "Shrink syntax selection" })
  for key, kind in pairs({ f = "function", c = "class", a = "parameter", o = "block" }) do
    for _, prefix in ipairs({ "i", "a" }) do
      map({ "x", "o" }, prefix .. key, function() select_object(kind, prefix == "i") end,
        { desc = (prefix == "i" and "Inside " or "Around ") .. kind })
    end
    if kind ~= "block" then
      for _, dir in ipairs({ "[", "]" }) do
        for _, suffix in ipairs({ key, key:upper() }) do
          map({ "n", "x", "o" }, dir .. suffix, function() move(kind, dir == "]", suffix ~= key) end,
            { desc = (dir == "]" and "Next " or "Previous ") .. kind .. (suffix == key and " start" or " end") })
        end
      end
    end
  end
  api.nvim_create_user_command("WeldTreesitterInfo", function()
    local lang = language(0)
    print(("ft=%s lang=%s active=%s foldmethod=%s foldexpr=%s textobjects=%s"):format(
      vim.bo.filetype, lang, ts.highlighter.active[api.nvim_get_current_buf()] ~= nil,
      vim.wo.foldmethod, vim.wo.foldexpr, query(lang) ~= nil))
  end, {})
end

return M
