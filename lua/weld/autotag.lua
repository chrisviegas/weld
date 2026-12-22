-- Derived from nvim-ts-autotag (MIT, windwp), with its default options: close on `>`, rename on InsertLeave.
local M = {}
local api, ts = vim.api, vim.treesitter

local VOID = {
  "area", "base", "br", "col", "command", "embed", "hr", "img", "slot", "input", "keygen", "link", "meta",
  "param", "source", "track", "wbr", "menuitem",
}

-- open/open_name, shut/shut_name: node types of a complete tag. bad/bad_name: the closing tag to rename.
local HTML = {
  open = { "start_tag", "STag" }, open_name = { "tag_name", "Name" },
  shut = { "end_tag", "ETag" }, shut_name = { "tag_name", "Name" },
  bad = { "erroneous_end_tag" }, bad_name = { "erroneous_end_tag_name" },
  element = { "element" }, skip = { "quoted_attribute_value", "end_tag" },
}
local JSX = {
  open = { "jsx_opening_element", "start_tag" },
  open_name = { "identifier", "nested_identifier", "tag_name", "member_expression", "jsx_identifier" },
  shut = { "jsx_closing_element", "end_tag" }, shut_name = { "identifier", "tag_name" },
  bad = { "jsx_closing_element", "nested_identifier" },
  bad_name = { "member_expression", "nested_identifier", "jsx_identifier", "identifier", ">" },
  element = { "jsx_element", "element" },
  skip = { "jsx_closing_element", "jsx_expression", "string", "jsx_attribute", "end_tag", "string_fragment" },
}
local HEEX = {
  open = { "start_tag", "STag", "start_component" }, open_name = { "tag_name", "Name", "component_name" },
  shut = { "end_tag", "ETag", "end_component" }, shut_name = { "tag_name", "Name", "component_name" },
  bad = HTML.bad, bad_name = HTML.bad_name,
  element = HTML.element, skip = { "quoted_attribute_value", "end_tag", "end_component" },
}
local GLIMMER = {
  open = { "element_node_start" }, open_name = { "tag_name" },
  shut = { "element_node_end" }, shut_name = { "tag_name" },
  bad = { "element_node_end" }, bad_name = { "tag_name" },
  element = { "element_node" }, skip = { "element_node_end", "attribute_node", "concat_statement" },
}
local TS_GLIMMER = {
  open = { "element_node_start", "glimmer_opening_tag" }, open_name = { "tag_name", "glimmer_template_tag_name" },
  shut = { "element_node_end", "glimmer_closing_tag" }, shut_name = { "tag_name", "glimmer_template_tag_name" },
  bad = GLIMMER.bad, bad_name = GLIMMER.bad_name, element = GLIMMER.element, skip = GLIMMER.skip,
}

local CONFIG = {
  html = HTML, heex = HEEX, elixir = HEEX, typescriptreact = JSX, glimmer = GLIMMER,
  xml = {
    open = { "STag" }, open_name = HTML.open_name, shut = { "ETag" }, shut_name = HTML.shut_name,
    bad = HTML.bad, bad_name = HTML.bad_name, element = HTML.element, skip = HTML.skip,
  },
  ["ocaml.mlx"] = {
    open = { "start_tag", "STag", "jsx_element_opening" },
    open_name = { "tag_name", "Name", "jsx_tag", "value_name" },
    shut = { "end_tag", "ETag", "jsx_tag", "value_name" }, shut_name = { "tag_name", "Name", "component_name" },
    bad = { "erroneous_end_tag", "jsx_element_closing" },
    bad_name = { "erroneous_end_tag_name", "jsx_tag", "value_name" },
    element = { "element", "jsx_expression" }, skip = HTML.skip,
  },
  svelte = {
    open = { "start_tag" }, open_name = { "tag_name" }, shut = { "end_tag" }, shut_name = { "tag_name" },
    bad = HTML.bad, bad_name = HTML.bad_name, element = HTML.element, skip = HTML.skip,
  },
  templ = {
    open = { "tag_start" }, open_name = { "element_identifier", "name" },
    shut = { "tag_end" }, shut_name = { "element_identifier", "name" },
    bad = { "tag_end" }, bad_name = { "element_identifier", "name" },
    element = { "element" }, skip = { "quoted_attribute_value", "tag_end", "attribute", "value" },
  },
  rust = {
    open = { "open_tag" }, open_name = { "node_identifier" },
    shut = { "close_tag" }, shut_name = { "node_identifier" },
    bad = { "close_tag" }, bad_name = { "close_tag", "node_identifier" },
    element = { "element_node" }, skip = { "close_tag", "node_attribute", "block" },
  },
}
for _, ft in ipairs({
  "astro", "dot", "eruby", "liquid", "vue", "vento", "htmlangular", "htmldjango", "markdown", "php", "twig", "blade",
}) do
  CONFIG[ft] = HTML
end
for _, ft in ipairs({
  "javascriptreact", "javascript.jsx", "typescript.tsx", "javascript", "typescript", "rescript",
}) do
  CONFIG[ft] = JSX
end
CONFIG.handlebars, CONFIG.hbs = GLIMMER, GLIMMER
CONFIG["typescript.glimmer"], CONFIG["javascript.glimmer"] = TS_GLIMMER, TS_GLIMMER

local has = vim.list_contains

local function parse()
  local ok, parser = pcall(ts.get_parser, 0, nil, { error = false })
  if ok and parser then
    parser:parse(true)
    return parser
  end
end

local function node_at_cursor()
  local ok, parser = pcall(ts.get_parser, 0, nil, { error = false })
  if not ok or not parser then
    return
  end
  local row, col = unpack(api.nvim_win_get_cursor(0))
  row = row - 1
  for _, tree in pairs(parser:language_for_range({ row, col, row, col }):trees()) do
    local root = tree:root()
    if ts.is_in_node_range(root, row, col) then
      return root:named_descendant_for_range(row, col, row, col)
    end
  end
end

--- Node types to look for; HTML inside a template string of any language uses the HTML ones.
local function config()
  local node, element, template = node_at_cursor(), false, false
  while node do
    element = element or node:type() == "element"
    template = template or node:type() == "template_string"
    node = node:parent()
  end
  return element and template and HTML or CONFIG[vim.bo.filetype]
end

local function child(node, types)
  for _, kind in ipairs(node and types or {}) do
    for c in node:iter_children() do
      if c:type() == kind then
        return c
      end
    end
  end
end

local function ancestor(node, types, depth, skip)
  for _, kind in ipairs(types) do
    local cur, left = node, depth or 10
    while cur do
      if skip and (has(skip, cur:type()) or has(VOID, cur:type())) then
        return
      elseif cur:type() == kind then
        return cur
      end
      cur, left = left > 0 and cur:parent() or nil, left - 1
    end
  end
end

--- Name node of a tag node, or the node itself when it is a name.
local function name_of(tag, names)
  if tag then
    return child(tag, names) or (has(names, tag:type()) and tag or nil)
  end
end

local function lines_of(node)
  local out = {}
  for _, line in ipairs(vim.split(ts.get_node_text(node, 0), "\n")) do
    line = vim.trim(line)
    if line ~= "" then
      out[#out + 1] = line
    end
  end
  return out
end

local function tag_text(node)
  local name = node and lines_of(node)[1]
  if name and #name > 3 then
    name = name:gsub("</", ""):gsub("[<>]", "")
  end
  return name
end

--- Name for the closing tag still missing for the tag that ends at the cursor.
local function missing_close()
  local cfg = config()
  local open = name_of(ancestor(node_at_cursor(), cfg.open, 10, cfg.skip), cfg.open_name)
  local name = tag_text(open)
  if not name or has(VOID, name) or has(cfg.skip, name) then
    return
  end
  local shut = name_of(child(ancestor(open, cfg.element, 2), cfg.shut), cfg.shut_name)
  if shut and open:start() == shut:start() and name == tag_text(shut) then
    return
  end
  return name
end

local function contains(node, kinds)
  if has(kinds, node:type()) then
    return true
  end
  for c in node:iter_children() do
    if contains(c, kinds) then
      return true
    end
  end
  return false
end

--- `<>` typed in a React buffer.
local function is_fragment(parser)
  local ft = vim.bo.filetype
  if ft == "javascript" then
    if not contains(parser:trees()[1]:root(), { "jsx_element", "jsx_self_closing_element" }) then
      return false
    end
  elseif ft ~= "javascriptreact" and ft ~= "typescriptreact" then
    return false
  end
  local node, col = ts.get_node(), api.nvim_win_get_cursor(0)[2]
  return node and node:type() == "jsx_opening_element" and api.nvim_get_current_line():sub(col, col) == "<"
end

local function close_tag()
  local row, col = unpack(api.nvim_win_get_cursor(0))
  api.nvim_buf_set_text(0, row - 1, col, row - 1, col, { ">" })
  local parser = parse()
  if parser then
    local name = missing_close() or (is_fragment(parser) and "")
    if name then
      api.nvim_buf_set_text(0, row - 1, col + 1, row - 1, col + 1, { "</" .. name .. ">" })
    end
  end
  api.nvim_win_set_cursor(0, { row, col + 1 })
end

local function matches(node, first, last)
  local lines = node and lines_of(node) or {}
  return #lines > 0 and lines[1]:match(first) ~= nil and lines[#lines]:match(last) ~= nil
end

local function replace(node, name)
  local srow, scol, erow, ecol = node:range()
  if srow == erow then
    api.nvim_buf_set_text(0, srow, scol, erow, ecol, { name })
  end
end

local function rename_close(cfg)
  local open = name_of(ancestor(node_at_cursor(), cfg.open, 10, cfg.skip), cfg.open_name)
  if not open or not matches(open:parent(), "^<%w", ">$") then
    return
  end
  local name, element = tag_text(open), ancestor(open, cfg.element, 2)
  if not element then
    return
  end
  local shut = name_of(child(element, cfg.bad), cfg.bad_name)
    or name_of(child(element:parent(), cfg.bad), cfg.bad_name)
  local old = tag_text(shut)
  if not old or name == old then
    return
  end
  -- The closing tag belongs to the parent when the parent is itself unbalanced.
  local parent = element:parent()
  if parent and tag_text(parent) == old then
    local text = ts.get_node_text(parent, 0)
    if not (text:match("^<" .. old .. ">") and text:match("</" .. old .. ">$")) then
      return
    end
  end
  replace(shut, old == ">" and name .. ">" or name)
end

local function rename_open(cfg)
  local shut = name_of(ancestor(node_at_cursor(), cfg.bad), cfg.bad_name)
  if not shut or not (matches(shut:parent(), "^</%w", ">$") or matches(shut, "^</%w", ">$")) then
    return
  end
  local open = name_of(child(ancestor(shut, cfg.element, 2), cfg.open), cfg.open_name)
  if open and matches(open:parent(), "^<%w", ">$") and tag_text(open) ~= tag_text(shut) then
    replace(open, tag_text(shut))
  end
end

local function rename()
  local col = api.nvim_win_get_cursor(0)[2]
  if CONFIG[vim.bo.filetype] and api.nvim_get_current_line():sub(col + 1, col + 1):match("%w") and parse() then
    rename_close(config())
    rename_open(config())
  end
end

function M.setup()
  local group = api.nvim_create_augroup("weld_autotag", { clear = true })
  api.nvim_create_autocmd("FileType", {
    group = group,
    callback = function(ev)
      api.nvim_clear_autocmds({ group = group, event = "InsertLeave", buffer = ev.buf })
      if CONFIG[ev.match] then
        vim.keymap.set("i", ">", close_tag, { buffer = ev.buf, silent = true, desc = "Close tag" })
        api.nvim_create_autocmd("InsertLeave", { group = group, buffer = ev.buf, callback = rename })
      else
        pcall(vim.keymap.del, "i", ">", { buffer = ev.buf })
      end
    end,
  })
end

return M
