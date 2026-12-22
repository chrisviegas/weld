-- Derived from ts-comments.nvim (Apache-2.0, Folke Lemaitre).
-- Native gc/gcc ask `vim.filetype.get_option(ft, "commentstring")`; answer by syntax node and by line.
local M = {}

local JS = {
  "// %s", "/* %s */",
  call_expression = "// %s", jsx_attribute = "// %s", jsx_element = "{/* %s */}", jsx_fragment = "{/* %s */}",
  spread_element = "// %s", statement_block = "// %s",
}
local C_LIKE = { "// %s", "/* %s */" }
local LANG = {
  astro = "<!-- %s -->", axaml = "<!-- %s -->", bicep = "// %s", blueprint = "// %s", c = "// %s",
  c_sharp = "// %s", clojure = { ";; %s", "; %s" }, cpp = "// %s", cs_project = "<!-- %s -->", cue = "// %s",
  fsharp = "// %s", fsharp_project = "<!-- %s -->", gleam = "// %s", glimmer = "{{! %s }}", graphql = "# %s",
  handlebars = "{{! %s }}", hcl = "# %s", html = "<!-- %s -->", hyprlang = "# %s", ini = "; %s", ipynb = "# %s",
  javascript = JS, just = "# %s", php = "// %s", proto = C_LIKE, rego = "# %s", rescript = "// %s", rust = C_LIKE,
  scss = C_LIKE, sql = "-- %s", styled = "/* %s */", svelte = "<!-- %s -->",
  templ = { "// %s", component_block = "<!-- %s -->" }, terraform = "# %s", tsx = JS, twig = "{# %s #}",
  typescript = C_LIKE, vue = "<!-- %s -->", xaml = "<!-- %s -->",
}

local get_option = vim.filetype.get_option

local function from_node(spec)
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local indent = vim.api.nvim_get_current_line():match("^%s*()") - 1
  local ok, node = pcall(vim.treesitter.get_node, { ignore_injections = false, pos = { row - 1, math.max(col, indent) } })
  while ok and node do
    if spec[node:type()] then
      return spec[node:type()]
    end
    node = node:parent()
  end
end

--- Single-line markers from 'comments' when the filetype changes that option.
local function from_comments(ft)
  local value = get_option(ft, "comments")
  if value == vim.api.nvim_get_option_info2("comments", { buf = 0 }).default then
    return {}
  end
  local out = {}
  for _, part in ipairs(vim.split(value, ",")) do
    local flags, text = part:match("^(.-):(.*)$")
    if flags and not flags:match("[fsme]") then
      out[#out + 1] = text .. " %s"
    end
  end
  return out
end

--- Candidates: the first one comments, all of them uncomment.
local function resolve(ft)
  local spec = LANG[vim.treesitter.language.get_lang(ft) or ft]
  local ret, seen = {}, {}
  local function add(cs)
    for _, s in ipairs(type(cs) == "table" and cs or { cs }) do
      s = vim.trim((s:gsub("%s*%%s%s*", " %%s ")))
      if s ~= "" and not seen[s] then
        seen[s] = true
        ret[#ret + 1] = s
      end
    end
  end
  if type(spec) == "table" and not vim.islist(spec) then
    add(from_node(spec))
    add(spec)
    add(vim.tbl_values(spec))
  end
  add(spec)
  add(get_option(ft, "commentstring"))
  add(from_comments(ft))
  local first = table.remove(ret, 1)
  table.sort(ret)
  table.insert(ret, 1, first)
  return ret
end

local function commentstring(ft)
  local line, best, shortest = vim.api.nvim_get_current_line(), nil, math.huge
  for _, pattern in ipairs(resolve(ft)) do
    local left, right = pattern:match("^%s*(.-)%s*%%s%s*(.-)%s*$")
    if left then
      local before, text, after = line:match("^%s*" .. vim.pesc(left) .. "(%s*)(.-)(%s*)" .. vim.pesc(right) .. "%s*$")
      if text and #text < shortest then
        best, shortest = vim.trim(left .. before .. "%s" .. after .. right), #text
      end
      best = best or vim.trim(left .. " %s " .. right)
    end
  end
  return best
end

function M.setup()
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.filetype.get_option = function(ft, option)
    if ft == "comment" then
      ft = vim.bo.filetype
    end
    return option == "commentstring" and commentstring(ft) or get_option(ft, option)
  end
end

return M
