-- Derived from render-markdown.nvim (MIT, Vlad), reduced to the options LazyVim's markdown extra sets:
-- block-width code with no signs, headings with no icons, checkboxes off.
-- LaTeX is not rendered: the original needs utftex or latex2text.
local M = {}

local api, fn, ts = vim.api, vim.fn, vim.treesitter
local NS = api.nvim_create_namespace("weld_markdown")
local GROUP = api.nvim_create_augroup("WeldMarkdown", { clear = true })
local HL = "RenderMarkdown"
local PAD = HL .. "Padding"
local round = require("weld.round")
local DEBOUNCE_MS = 100
local MAX_BYTES = 10 * 1024 * 1024

local LINKS = {
  Code = "WeldPanelFill", CodeInfo = "WeldMuted", CodeInline = HL .. "Code",
  Quote = "@markup.quote",
  InlineHighlight = HL .. "CodeInline", Bullet = "Normal", Dash = "WeldFaint", HtmlComment = "@comment",
  Link = "@markup.link.label.markdown_inline", LinkTitle = "@markup.link.markdown_inline", WikiLink = HL .. "Link",
  TableHead = "WeldFaint", TableRow = "WeldFaint",
  Success = "DiagnosticOk", Info = "DiagnosticInfo", Hint = "DiagnosticHint", Warn = "DiagnosticWarn", Error = "DiagnosticError",
}

local CALLOUTS = {}
for highlight, names in pairs({
  Info = { note = "󰋽", abstract = "󰨸", summary = "󰨸", tldr = "󰨸", info = "󰋽", todo = "󰗡" },
  Success = { tip = "󰌶", hint = "󰌶", success = "󰄬", check = "󰄬", done = "󰄬" },
  Hint = { important = "󰅾", example = "󰉹" },
  Warn = { warning = "󰀪", question = "󰘥", help = "󰘥", faq = "󰘥", attention = "󰀪" },
  Error = {
    caution = "󰳦", failure = "󰅖", fail = "󰅖", missing = "󰅖", danger = "󱐌", error = "󱐌", bug = "󰨰",
  },
  Quote = { quote = "󱆨", cite = "󱆨" },
}) do
  for name, icon in pairs(names) do
    CALLOUTS["[!" .. name .. "]"] = { icon = icon, name = name:sub(1, 1):upper() .. name:sub(2), hl = HL .. highlight }
  end
end

-- Domain -> icon; when several match, the longest pattern wins.
local LINK_ICONS = {
  ["apple%.com"] = " ",
  ["discord%.com"] = "󰙯 ",
  ["github%.com"] = "󰊤 ",
  ["gitlab%.com"] = "󰮠 ",
  ["google%.com"] = "󰊭 ",
  ["linkedin%.com"] = "󰌻 ",
  ["microsoft%.com"] = " ",
  ["neovim%.io"] = " ",
  ["reddit%.com"] = "󰑍 ",
  ["slack%.com"] = "󰒱 ",
  ["stackoverflow%.com"] = "󰓌 ",
  ["steampowered%.com"] = " ",
  ["twitter%.com"] = " ",
  ["wikipedia%.org"] = "󰖬 ",
  ["x%.com"] = " ",
  ["ycombinator%.com"] = " ",
  ["youtu%.be"] = "󰗃 ",
  ["youtube[^.]*%.com"] = "󰗃 ",
}

local SUPERSCRIPT = {
  [" "] = " ", ["("] = "⁽", [")"] = "⁾", ["+"] = "⁺", ["-"] = "⁻", ["0"] = "⁰", ["1"] = "¹", ["2"] = "²", ["3"] = "³",
  ["4"] = "⁴", ["5"] = "⁵", ["6"] = "⁶", ["7"] = "⁷", ["8"] = "⁸", ["9"] = "⁹", ["="] = "⁼", ["A"] = "ᴬ", ["B"] = "ᴮ",
  ["D"] = "ᴰ", ["E"] = "ᴱ", ["G"] = "ᴳ", ["H"] = "ᴴ", ["I"] = "ᴵ", ["J"] = "ᴶ", ["K"] = "ᴷ", ["L"] = "ᴸ", ["M"] = "ᴹ",
  ["N"] = "ᴺ", ["O"] = "ᴼ", ["P"] = "ᴾ", ["R"] = "ᴿ", ["T"] = "ᵀ", ["U"] = "ᵁ", ["V"] = "ⱽ", ["W"] = "ᵂ", ["a"] = "ᵃ",
  ["b"] = "ᵇ", ["c"] = "ᶜ", ["d"] = "ᵈ", ["e"] = "ᵉ", ["f"] = "ᶠ", ["g"] = "ᵍ", ["h"] = "ʰ", ["i"] = "ⁱ", ["j"] = "ʲ",
  ["k"] = "ᵏ", ["l"] = "ˡ", ["m"] = "ᵐ", ["n"] = "ⁿ", ["o"] = "ᵒ", ["p"] = "ᵖ", ["r"] = "ʳ", ["s"] = "ˢ", ["t"] = "ᵗ",
  ["u"] = "ᵘ", ["v"] = "ᵛ", ["w"] = "ʷ", ["x"] = "ˣ", ["y"] = "ʸ", ["z"] = "ᶻ",
}

local BULLETS = { "●", "○", "◆", "◇" }

-- Highlights ---------------------------------------------------------------------------------------------------------

local function set_highlights()
  for i = 1, 6 do
    api.nvim_set_hl(0, HL .. "Quote" .. i, { link = HL .. "Quote", default = true })
  end
  local tones = round.colors()
  for i, tone in ipairs({ "accent", "text", "text", "muted", "muted", "muted" }) do
    api.nvim_set_hl(0, ("@markup.heading.%d.markdown"):format(i), { fg = tones[tone], bold = true })
  end
  require("weld.panel") -- its groups
  for name, link in pairs(LINKS) do
    -- The tones are weld's; the rest may come from the colorscheme.
    api.nvim_set_hl(0, HL .. name, { link = link, default = not vim.startswith(link, "Weld") })
  end
  api.nvim_set_hl(0, PAD, { default = true })
end

-- Text helpers -------------------------------------------------------------------------------------------------------

local width = fn.strdisplaywidth

local function leading(s)
  return #s:match("^%s*")
end

local function trailing(s)
  return #s:match("%s*$")
end

---Virtual text chunks; neighbours with the same highlight are joined.
local function push(line, text, hl)
  hl = hl or PAD
  if text == "" then
    return line
  end
  local last = line[#line]
  if last and last[2] == hl then
    last[1] = last[1] .. text
  else
    line[#line + 1] = { text, hl }
  end
  return line
end

local function extend(line, other)
  for _, chunk in ipairs(other) do
    push(line, chunk[1], chunk[2])
  end
  return line
end

local function line_width(line)
  local total = 0
  for _, chunk in ipairs(line) do
    total = total + width(chunk[1])
  end
  return total
end

local function pad(n)
  return (" "):rep(math.max(n, 0))
end

-- Nodes --------------------------------------------------------------------------------------------------------------

local function wrap(buf, node)
  local start_row, start_col, end_row, end_col = node:range()
  return {
    buf = buf,
    ts = node,
    type = node:type(),
    text = ts.get_node_text(node, buf),
    start_row = start_row,
    start_col = start_col,
    end_row = end_row,
    end_col = end_col,
  }
end

local function child(node, kind, row)
  for c in node.ts:iter_children() do
    if c:type() == kind and (not row or c:range() == row) then
      return wrap(node.buf, c)
    end
  end
end

local function children(node)
  local list = {}
  for c in node.ts:iter_children() do
    list[#list + 1] = wrap(node.buf, c)
  end
  return list
end

local function has_descendant(tsnode, kind)
  for c in tsnode:iter_children() do
    if c:type() == kind or has_descendant(c, kind) then
      return true
    end
  end
  return false
end

local function depth(node, kind)
  local level, n = 0, node.ts
  while n do
    level = level + (n:type() == kind and 1 or 0)
    n = n:parent()
  end
  return level
end

---Position of `node` in its run of `kind` siblings.
local function position(node, kind)
  local count, n = 0, node.ts
  while n and n:type() == kind do
    count, n = count + 1, n:prev_sibling()
  end
  return count
end

local function buf_line(buf, row)
  return row >= 0 and api.nvim_buf_get_lines(buf, row, row + 1, false)[1] or nil
end

---Buffer ranges { row, col, end_row, end_col } of every match of `pattern` in the node.
local function find(node, pattern)
  local result, index = {}, 1
  local function at(i, offset)
    local lines = vim.split(node.text:sub(1, i), "\n", { plain = true })
    return node.start_row + #lines - 1, #lines[#lines] + offset + (#lines == 1 and node.start_col or 0)
  end
  while true do
    local first, last = node.text:find(pattern, index)
    if not first then
      return result
    end
    index = last + 1
    local row, col = at(first, -1)
    local end_row, end_col = at(last, 0)
    result[#result + 1] = { row, col, end_row, end_col }
  end
end

-- Render context -----------------------------------------------------------------------------------------------------

local function overlaps(ctx, node)
  local start_row, _, end_row = node:range()
  for _, range in ipairs(ctx.ranges) do
    if start_row <= range[2] and end_row >= range[1] then
      return true
    end
  end
  return false
end

local queries = {}

local function each_node(ctx, root, lang, source, callback)
  queries[source] = queries[source] or ts.query.parse(lang, source)
  local query, seen = queries[source], {}
  for _, range in ipairs(ctx.ranges) do
    for id, node in query:iter_captures(root, ctx.buf, range[1], range[2]) do
      if not seen[node:id()] and not node:has_error() then
        seen[node:id()] = true
        callback(query.captures[id], wrap(ctx.buf, node))
      end
    end
  end
end

local function raw_line(ctx, row)
  ctx.lines[row] = ctx.lines[row] or { hidden = false, conceals = {}, groups = {}, inline = {} }
  return ctx.lines[row]
end

local function add_conceal(line, first, last)
  if first >= last then
    return
  end
  local merged = {}
  line.conceals[#line.conceals + 1] = { first, last }
  table.sort(line.conceals, function(a, b)
    return a[1] < b[1]
  end)
  for _, range in ipairs(line.conceals) do
    local last_range = merged[#merged]
    if last_range and range[1] <= last_range[2] then
      last_range[2] = math.max(last_range[2], range[2])
    else
      merged[#merged + 1] = range
    end
  end
  line.conceals = merged
end

---What is concealed, highlighted and inserted on `row`, by the treesitter queries and by our own marks.
local function line_info(ctx, row)
  if not ctx.computed then
    ctx.computed = true
    local parser = ts.highlighter.active[ctx.buf] and ctx.parser
    if parser then
      parser:for_each_tree(function(tree, ltree)
        local lang = ltree:lang()
        local query = (lang == "markdown" or lang == "markdown_inline") and ts.query.get(lang, "highlights")
        if not query or not overlaps(ctx, tree:root()) then
          return
        end
        for _, range in ipairs(ctx.ranges) do
          for id, node, data in query:iter_captures(tree:root(), ctx.buf, range[1], range[2]) do
            local own = data[id] or {}
            local r = own.range or data.range or { node:range() }
            local o = own.offset or data.offset or { 0, 0, 0, 0 }
            local line, first, last = raw_line(ctx, r[1] + o[1]), r[2] + o[2], r[4] + o[4]
            line.hidden = line.hidden or data.conceal_lines ~= nil
            if data.conceal then
              add_conceal(line, first, last)
            end
            if first < last then
              line.groups[#line.groups + 1] = {
                first,
                last,
                priority = tonumber(own.priority or data.priority) or 100,
                hl = "@" .. query.captures[id] .. "." .. lang,
              }
            end
          end
        end
      end)
    end
  end
  return raw_line(ctx, row)
end

---`element` is what the mark draws, or `true` when it only hides source text. Marks are taken away on the cursor
---line so the source can be read, except for the elements in KEEP.
local KEEP = { code_background = true, virtual_lines = true, [false] = true }

local function add(ctx, element, row, col, opts, replace)
  opts.strict = false
  ctx.marks[#ctx.marks + 1] = {
    element = element,
    keep = KEEP[element],
    row = row,
    col = col,
    opts = opts,
    replace = replace,
    -- a mark with hl_eol ends at the start of the line after the last one it covers
    last = (opts.end_row or row) - (opts.hl_eol and 1 or 0),
  }
  if not ctx.track then
    return
  end
  local line = raw_line(ctx, row)
  if opts.conceal then
    add_conceal(line, col, opts.end_col)
  end
  if opts.hl_group and opts.end_col and col < opts.end_col then
    line.groups[#line.groups + 1] = { col, opts.end_col, priority = opts.priority or 4096, hl = opts.hl_group }
  end
  if opts.virt_text_pos == "inline" then
    line.inline[#line.inline + 1] = { col = col, line = opts.virt_text }
  end
end

local function over(ctx, element, node, opts)
  opts.end_row, opts.end_col = node.end_row, node.end_col
  add(ctx, element, node.start_row, node.start_col, opts)
end

local function hide(ctx, row, col, end_col)
  add(ctx, true, row, col, { end_col = end_col, conceal = "" })
end

local function inline_width(ctx, node)
  local total = 0
  for _, value in ipairs(raw_line(ctx, node.start_row).inline) do
    if value.col >= node.start_col and value.col < node.end_col then
      total = total + line_width(value.line)
    end
  end
  return total
end

---Cells `node` takes on screen once everything is rendered.
local function rendered_width(ctx, node)
  local total = width(node.text) + inline_width(ctx, node)
  for _, range in ipairs(line_info(ctx, node.start_row).conceals) do
    local first, last = math.max(range[1], node.start_col), math.min(range[2], node.end_col)
    if first < last then
      total = total - width(node.text:sub(first - node.start_col + 1, last - node.start_col))
    end
  end
  return total
end

local function text_width(win)
  return api.nvim_win_get_width(win) - fn.getwininfo(win)[1].textoff
end

-- Inline elements ----------------------------------------------------------------------------------------------------

local function link_icon(destination, icon)
  local best = destination:find("^http") and "http" or ""
  icon = best ~= "" and "󰖟 " or icon
  for pattern, custom in pairs(LINK_ICONS) do
    local prefix = #pattern > #best and destination:match("^(.*)" .. pattern)
    if prefix then
      prefix = prefix:gsub("^https?://", "", 1):gsub("^www%.", "", 1)
      if prefix == "" or prefix:sub(-1) == "." then
        best, icon = pattern, custom
      end
    end
  end
  return icon
end

local function code_span(ctx, node)
  over(ctx, "code_background", node, { priority = 140, hl_group = HL .. "CodeInline" })
  local delimiters = vim.tbl_filter(function(c)
    return c.type == "code_span_delimiter"
  end, children(node))
  if #delimiters ~= 2 or #delimiters[1].text ~= #delimiters[2].text then
    return
  end
  local open, close = delimiters[1], delimiters[2]
  local body = node.text:sub(#open.text + 1, -(#close.text + 1))
  -- "`` a ``" shows as "a"
  if body:find("%S") and body:find("^%s") and body:find("%s$") then
    hide(ctx, open.end_row, open.end_col, open.end_col + 1)
    hide(ctx, close.start_row, close.start_col - 1, close.start_col)
  end
end

local function inline_highlight(ctx, node)
  local function top_level(row, col)
    local at = ts.get_node({ bufnr = ctx.buf, pos = { row, col }, ignore_injections = false })
    return at and at:type() == "inline"
  end
  for _, r in ipairs(find(node, "==[^=]+==")) do
    if top_level(r[1], r[2]) and top_level(r[3], r[4]) then
      hide(ctx, r[1], r[2], r[2] + 2)
      hide(ctx, r[3], r[4] - 2, r[4])
      add(ctx, false, r[1], r[2], { end_row = r[3], end_col = r[4], hl_group = HL .. "InlineHighlight" })
    end
  end
end

local function link(ctx, node)
  if has_descendant(node.ts, "shortcut_link") then
    return
  end
  local autolink = node.type:find("_autolink$") ~= nil
  local icon = node.type == "email_autolink" and "󰀓 " or node.type == "image" and "󰥶 " or "󰌹 "
  if node.type == "uri_autolink" then
    icon = link_icon(node.text:sub(2, -2), icon)
  elseif node.type == "image" or node.type == "inline_link" then
    local destination = child(node, "link_destination")
    icon = destination and link_icon(destination.text, icon) or icon
  end
  add(ctx, "link", node.start_row, node.start_col, {
    priority = 9000,
    hl_mode = "combine",
    virt_text = { { icon, HL .. "Link" } },
    virt_text_pos = "inline",
  })
  local title = not autolink and child(node, "link_title")
  if title then
    over(ctx, "link", title, { priority = 1000, hl_group = HL .. "LinkTitle" })
  end
  if autolink then
    hide(ctx, node.start_row, node.start_col, node.start_col + 1)
    over(ctx, "link", node, { priority = 1000, hl_group = HL .. "Link" })
    hide(ctx, node.start_row, node.end_col - 1, node.end_col)
  end
end

local function footnote(ctx, node)
  local text = node.text:match("^%[%^(.+)%]$")
  if not text then
    return
  end
  local body = "󰯔 "
  for _, char in ipairs(fn.split(text, "\\zs")) do
    if not SUPERSCRIPT[char] then
      return
    end
    body = body .. SUPERSCRIPT[char]
  end
  over(ctx, "link", node, { virt_text = { { body, HL .. "Link" } }, virt_text_pos = "inline", conceal = "" })
end

local function wiki_link(ctx, node)
  local pre, text, post = node.text:match("^(.-%[+)(.-)(%]+.-)$")
  if not pre or #pre ~= #post then
    return
  end
  local row, first, last = node.start_row, node.start_col + #pre, node.end_col - #pre
  local destination, alias = unpack(vim.split(text, "|", { plain = true }))
  hide(ctx, row, first - 2, first)
  hide(ctx, row, last, last + 2)
  add(ctx, "link", row, first, {
    priority = 9000,
    hl_mode = "combine",
    virt_text = { { link_icon(destination, "󱗖 "), HL .. "WikiLink" } },
    virt_text_pos = "inline",
  })
  if alias then
    hide(ctx, row, first, first + #destination + 1)
  end
end

local function shortcut(ctx, node)
  local callout = CALLOUTS[node.text:lower()]
  if callout then
    ctx.callouts[node.start_row] = { node = node, config = callout }
  elseif node.text ~= "[-]" then
    if buf_line(ctx.buf, node.start_row):find("[" .. node.text .. "]", 1, true) then
      wiki_link(ctx, node)
    else
      footnote(ctx, node)
    end
  end
end

-- Block elements -----------------------------------------------------------------------------------------------------

local function code_block(ctx, node)
  if node.end_row - node.start_row < 2 then
    return
  end
  local first, last = node.start_row, node.end_row - 1
  local info = child(node, "info_string")
  -- the code in a hover or signature speaks for itself
  local language = info and not vim.w[ctx.win].lsp_floating_bufnr and child(info, "language")
  local widths = vim.tbl_map(width, api.nvim_buf_get_lines(ctx.buf, first, node.end_row, false))
  -- one column to the right, or a whole tab when the block has tabs
  local body = fn.max(widths) + (node.text:find("\t") and vim.bo[ctx.buf].tabstop or 1)
  local above = child(node, "fenced_code_block_delimiter", first)
  local below = child(node, "fenced_code_block_delimiter", last)

  for _, part in pairs({ info or false, above or false, below or false }) do
    if part then
      over(ctx, true, part, { conceal = "" })
    end
  end
  -- The fences turn into the first and the last row of a rounded panel, the language in the first one.
  local label = language and vim.trim(info.text) or ""
  body = math.max(body, node.start_col + width(label) + 8)
  local frame = round.frame(body - node.start_col)
  if above then
    local line = frame.top
    if #line > 1 and label ~= "" then
      local ft = vim.filetype.match({ filename = "a." .. language.text }) or language.text
      local icon, icon_hl = require("weld.icons").file("", ft)
      local text = {
        { icon and icon .. " " or "", { HL .. "Code", icon_hl or HL .. "CodeInfo" } },
        { label, { HL .. "Code", HL .. "CodeInfo" } },
      }
      local rest = { pad(body - node.start_col - 4 - line_width(text)), HL .. "Code" }
      line = { line[1], line[2], text[1], text[2], rest, line[4], line[5] }
    elseif label ~= "" then
      local rest = ("─"):rep(body - node.start_col - 5 - width(label))
      line = { { "╭─ ", "WeldOutline" }, { label, HL .. "CodeInfo" }, { " " .. rest .. "╮", "WeldOutline" } }
    end
    add(ctx, "code_language", above.start_row, above.start_col, { virt_text = line, virt_text_pos = "overlay" })
  end
  if below then
    add(ctx, "code_language", below.start_row, below.start_col, { virt_text = frame.bottom, virt_text_pos = "overlay" })
  end

  if not language or language.text ~= "diff" then
    for row = first + 1, last - 1 do
      add(ctx, "code_background", row, node.start_col, {
        end_row = row + 1,
        priority = 140,
        hl_group = HL .. "Code",
        hl_eol = true,
      })
      -- cover the background past the block
      add(ctx, "code_background", row, node.start_col, {
        priority = 0,
        virt_text = { { pad(vim.o.columns * 2), PAD } },
        virt_text_win_col = body,
      })
    end
  end
  -- blank lines of an indented block have no text to hold the indent
  for i, w in ipairs(node.start_col > 0 and widths or {}) do
    if w == 0 then
      add(ctx, false, first + i - 1, node.start_col, {
        priority = 100,
        virt_text = { { pad(node.start_col), PAD } },
        virt_text_pos = "inline",
      })
    end
  end
end

local function heading(ctx, node)
  if line_info(ctx, node.start_row).hidden then
    return
  end
  local marker = wrap(ctx.buf, node.ts:named_child(node.type == "atx_heading" and 0 or 1))
  if node.type == "setext_heading" then
    over(ctx, true, marker, { conceal = "" })
    over(ctx, true, marker, { conceal_lines = "" })
  end
end

local function dash(ctx, node)
  local rows = { node.start_row, node.end_row - 1 }
  for i = 1, rows[2] > rows[1] and 2 or 1 do
    add(ctx, "dash", rows[i], 0, {
      virt_text = { { ("─"):rep(vim.o.columns), HL .. "Dash" } },
      virt_text_pos = "overlay",
    })
  end
end

local function bullet(ctx, node)
  local marker = node.ts:named_child(0)
  if not marker then
    return
  end
  marker = wrap(ctx.buf, marker)
  local icon = BULLETS[(depth(node, "list") - 1) % #BULLETS + 1]
  if marker.type == "list_marker_dot" or marker.type == "list_marker_parenthesis" then
    local number = tonumber(vim.trim(marker.text):sub(1, -2)) or 0
    icon = ("%d."):format(number > 1 and number or position(node, "list_item"))
  end
  local text = pad(leading(marker.text)) .. icon
  local overflow = width(text) > width(marker.text)
  over(ctx, "bullet", marker, {
    virt_text = { { text, HL .. "Bullet" } },
    virt_text_pos = overflow and "inline" or "overlay",
    conceal = overflow and "" or nil,
  })
end

local function quote(ctx, node)
  local level = depth(node, "block_quote")
  local callout = ctx.callouts[node.start_row]
  local highlight = HL .. "Quote" .. (level - 1) % 6 + 1
  if callout then
    local config, text = callout.config, callout.node.text
    highlight = config.hl
    local inline = callout.node.ts:parent()
    while inline and inline:type() ~= "inline" do
      inline = inline:parent()
    end
    -- text after the marker replaces the callout's own name
    local line = inline and vim.split(vim.trim(ts.get_node_text(inline, ctx.buf)), "\n", { plain = true })[1] or ""
    local title = #line > #text and vim.startswith(line:lower(), text:lower()) and vim.trim(line:sub(#text + 1))
    over(ctx, "callout", callout.node, {
      virt_text = { { config.icon .. " " .. (title or config.name), highlight } },
      virt_text_pos = "overlay",
      conceal = title and "" or nil,
    })
  end
  each_node(ctx, node.ts, "markdown", "[(block_quote_marker) (block_continuation)] @marker", function(_, marker)
    local index = level
    if marker.type == "block_quote_marker" then
      if depth(marker, "block_quote") ~= level then
        return
      end
      index = 1
    end
    local range = find(marker, ">")[index]
    if range then
      add(ctx, "quote", range[1], range[2], {
        end_row = range[3],
        end_col = range[4],
        virt_text = { { "▋", highlight } },
        virt_text_pos = "overlay",
      })
    end
  end)
end

-- Tables -------------------------------------------------------------------------------------------------------------

local CELL_PAD = 1

---The pipes and cells of a table row, or nil when they do not pair up.
local function row_parts(node, kind)
  local pipes, cells = {}, {}
  for _, c in ipairs(children(node)) do
    if c.type == "|" then
      pipes[#pipes + 1] = c
    elseif c.type == kind then
      cells[#cells + 1] = c
    end
  end
  if #cells > 0 and #pipes == #cells + 1 then
    return pipes, cells
  end
end

---`node`'s text as the chunks it is rendered to, so a cell can be moved to virtual lines.
local function rendered_chunks(ctx, node)
  local first = node.start_col + leading(node.text)
  local last = math.max(first, node.end_col - trailing(node.text))
  local info = line_info(ctx, node.start_row)
  local text = buf_line(ctx.buf, node.start_row)
  local cuts = { [first] = true, [last] = true }
  local function cut(col)
    if col > first and col < last then
      cuts[col] = true
    end
  end
  for _, value in ipairs(info.inline) do
    cut(value.col)
  end
  for _, ranges in ipairs({ info.groups, info.conceals }) do
    for _, range in ipairs(ranges) do
      cut(range[1])
      cut(range[2])
    end
  end
  table.sort(info.groups, function(a, b)
    if a.priority ~= b.priority then
      return a.priority < b.priority
    end
    return a.hl < b.hl
  end)
  local columns = vim.tbl_keys(cuts)
  table.sort(columns)

  local line = {}
  local function inserted(col)
    for _, value in ipairs(info.inline) do
      if value.col == col then
        extend(line, value.line)
      end
    end
  end
  for i = 1, #columns - 1 do
    local col = columns[i]
    inserted(col)
    local hidden = vim.iter(info.conceals):any(function(range)
      return col >= range[1] and col < range[2]
    end)
    if not hidden then
      local groups = { PAD }
      for _, range in ipairs(info.groups) do
        if col >= range[1] and col < range[2] then
          groups[#groups + 1] = range.hl
        end
      end
      line[#line + 1] = { text:sub(col + 1, columns[i + 1]), groups }
    end
  end
  inserted(last)
  return line
end

---What is on screen before `node` on its line: quote bars and indent.
local function line_prefix(ctx, node)
  local source = buf_line(ctx.buf, node.start_row):sub(1, node.start_col)
  local overlays = {}
  for _, mark in ipairs(ctx.marks) do
    local o = mark.opts
    if mark.row == node.start_row and mark.col < #source and o.end_col and o.end_col <= #source
      and o.virt_text and o.virt_text_pos == "overlay"
    then
      overlays[#overlays + 1] = mark
    end
  end
  table.sort(overlays, function(a, b)
    return a.col < b.col
  end)
  local line, col = {}, 0
  for _, mark in ipairs(overlays) do
    if mark.col >= col then
      extend(push(line, source:sub(col + 1, mark.col)), mark.opts.virt_text)
      col = mark.opts.end_col
    end
  end
  return push(line, source:sub(col + 1))
end

local function table_units(line)
  local units = {}
  for _, chunk in ipairs(line) do
    for _, char in ipairs(fn.split(chunk[1], "\\zs")) do
      units[#units + 1] = { text = char, hl = chunk[2], width = width(char) }
    end
  end
  return units
end

---Column widths that fit in `budget`: narrow columns keep their width, the rest share what is left.
---@return integer[]? nil when even the narrowest columns do not fit
function M.allocate(desired, minimum, budget)
  local natural, floor = 0, 0
  for i, w in ipairs(desired) do
    natural, floor = natural + w, floor + minimum[i]
  end
  if natural <= budget then
    return desired
  elseif budget < floor then
    return nil
  end
  local locked, free = {}, #desired
  local share = math.floor(budget / free)
  local changed = true
  while changed do
    changed = false
    for i, w in ipairs(desired) do
      if not locked[i] and w <= share then
        locked[i], changed = true, true
        budget, free = budget - w, free - 1
      end
    end
    share = math.floor(budget / free)
  end
  local widths = {}
  for i, w in ipairs(desired) do
    widths[i] = locked[i] and w or share
  end
  for i = 1, budget - free * share do
    widths[i] = widths[i] + 1
  end
  return widths
end

---Break a cell into lines at most `limit` cells wide, at spaces when there are any.
function M.wrap(units, limit)
  local result, first = {}, 1
  local function blank(i)
    return units[i].text:match("^%s+$") ~= nil
  end
  while first <= #units do
    local last, used, space = first - 1, 0, nil
    while last < #units and used + units[last + 1].width <= limit do
      last = last + 1
      used = used + units[last].width
      space = blank(last) and last or space
    end
    -- a wide character in a one-cell column would never fit
    last = math.max(last, first)
    local next_unit = last + 1
    if last < #units and not blank(last + 1) and space and space > first then
      last, next_unit = space - 1, space + 1
    end
    local line = {}
    for i = first, last do
      local previous = line[#line]
      if previous and vim.deep_equal(previous[2], units[i].hl) then
        previous[1] = previous[1] .. units[i].text
      else
        line[#line + 1] = { units[i].text, units[i].hl }
      end
    end
    result[#result + 1] = line
    first = next_unit
    while first <= #units and blank(first) do
      first = first + 1
    end
  end
  return #result > 0 and result or { {} }
end

local function pipe_table(ctx, node)
  local delim, row_nodes = nil, {}
  for _, c in ipairs(children(node)) do
    if c.type == "pipe_table_delimiter_row" then
      delim = c
    elseif (c.type == "pipe_table_header" or c.type == "pipe_table_row") and overlaps(ctx, c.ts) then
      row_nodes[#row_nodes + 1] = c
    end
  end
  local delim_pipes, delim_cells
  if delim then
    delim_pipes, delim_cells = row_parts(delim, "pipe_table_delimiter_cell")
  end
  if not delim_pipes then
    return
  end

  local cols = {}
  for i, cell in ipairs(delim_cells) do
    local left, right = child(cell, "pipe_table_align_left"), child(cell, "pipe_table_align_right")
    cols[i] = {
      width = delim_pipes[i + 1].start_col - delim_pipes[i].end_col,
      align = left and right and "center" or left and "left" or right and "right" or "default",
    }
  end

  local rows, valid = {}, true
  local layout_col = delim.start_col + leading(delim.text)
  for _, row_node in ipairs(row_nodes) do
    local pipes, cells = row_parts(row_node, "pipe_table_cell")
    if pipes and #cells == #cols then
      local row = { node = row_node, pipes = pipes, cells = {} }
      valid = valid and row_node.start_col + leading(row_node.text) == layout_col
      for i, cell in ipairs(cells) do
        local first, last = pipes[i].end_col, pipes[i + 1].start_col
        local left, right = math.max(cell.start_col - first, 0), trailing(cell.text)
        local w = last - first - (cell.end_col - cell.start_col) + rendered_width(ctx, cell)
        row.cells[i] = { node = cell, width = w, left = left, right = right }
        -- widen when there is no room for the padding
        cols[i].width = math.max(cols[i].width, w - math.min(left + right - 2 * CELL_PAD, 0))
      end
      rows[#rows + 1] = row
    end
  end
  if #rows == 0 then
    return
  end

  local win_width = text_width(ctx.win)
  local soft_wrap = vim.wo[ctx.win].wrap
  local wrap_cells, prefixes = valid, {}
  if wrap_cells then
    local prefix_width = 0
    for _, n in ipairs({ delim, unpack(vim.tbl_map(function(row)
      return row.node
    end, rows)) }) do
      prefixes[n.start_row] = line_prefix(ctx, n)
      prefix_width = math.max(prefix_width, line_width(prefixes[n.start_row]))
    end
    local desired, minimum = {}, {}
    for i, col in ipairs(cols) do
      desired[i], minimum[i] = col.width, 2 * CELL_PAD + 1
    end
    for _, row in ipairs(rows) do
      for i, cell in ipairs(row.cells) do
        cell.units, cell.text_width = table_units(rendered_chunks(ctx, cell.node)), 0
        local widest = 1
        for _, unit in ipairs(cell.units) do
          cell.text_width, widest = cell.text_width + unit.width, math.max(widest, unit.width)
        end
        desired[i] = math.max(desired[i], 2 * CELL_PAD + cell.text_width)
        minimum[i] = math.max(minimum[i], 2 * CELL_PAD + widest)
      end
    end
    local widths = M.allocate(desired, minimum, win_width - prefix_width - #cols - 1)
    wrap_cells = widths ~= nil
    for i, w in ipairs(widths or {}) do
      cols[i].width = w
    end
  end

  local function border(left, middle, right, hl, indicators)
    local parts = {}
    for i, col in ipairs(cols) do
      local a = indicators and col.width >= 3 and col.align or "default"
      local l, r = (a == "left" or a == "center") and "━" or "", (a == "right" or a == "center") and "━" or ""
      parts[i] = l .. ("─"):rep(col.width - (l ~= "" and 1 or 0) - (r ~= "" and 1 or 0)) .. r
    end
    return { left .. table.concat(parts, middle) .. right, hl }
  end

  local function replace(n, lines)
    add(ctx, true, n.start_row, n.start_col, { end_row = n.end_row, end_col = n.end_col, conceal_lines = "" }, lines)
  end

  -- cells added before and after a cell's text to fill its column
  local function shifts(col, cell)
    local fill = col.width - cell.width
    if col.align == "center" then
      local shift = math.floor((fill + cell.right - cell.left) / 2)
      return shift, fill - shift
    elseif col.align == "right" then
      local shift = cell.right - CELL_PAD
      return fill + shift, -shift
    end
    local shift = cell.left - CELL_PAD
    return -shift, fill + shift
  end

  local function fits(row)
    local added = inline_width(ctx, row.node)
    for i, cell in ipairs(row.cells) do
      if
        cell.text_width + 2 * CELL_PAD > cols[i].width
        or cell.text_width ~= cell.width - cell.left - cell.right
      then
        return false
      end
      local left, right = shifts(cols[i], cell)
      added = added + math.max(left, 0) + math.max(right, 0)
    end
    return not soft_wrap or width(buf_line(ctx.buf, row.node.start_row)) + added <= win_width
  end

  -- narrow screens would break the long source lines, so the row is redrawn as virtual lines
  local function wrapped(row, hl)
    local cells, height = {}, 1
    for i, cell in ipairs(row.cells) do
      cells[i] = M.wrap(cell.units, cols[i].width - 2 * CELL_PAD)
      height = math.max(height, #cells[i])
    end
    local lines = {}
    for n = 1, height do
      local line = push(extend({}, prefixes[row.node.start_row]), "│", hl)
      for i, col in ipairs(cols) do
        local content = cells[i][n] or {}
        local extra = col.width - 2 * CELL_PAD - line_width(content)
        local left = col.align == "right" and extra or col.align == "center" and math.floor(extra / 2) or 0
        push(line, pad(CELL_PAD + left), hl)
        extend(line, content)
        push(line, pad(CELL_PAD + extra - left), hl)
        push(line, "│", hl)
      end
      lines[n] = line
    end
    return lines
  end

  local head, body = HL .. "TableHead", HL .. "TableRow"
  local middle = border("├", "┼", "┤", head, true)
  if wrap_cells and soft_wrap and width(buf_line(ctx.buf, delim.start_row)) > win_width then
    replace(delim, { extend(extend({}, prefixes[delim.start_row]), { middle }) })
  else
    local line = extend(push({}, pad(leading(delim.text))), { middle })
    push(line, pad(width(delim.text) - line_width(line)))
    over(ctx, "table_border", delim, { virt_text = line, virt_text_pos = "overlay" })
  end

  for i, row in ipairs(rows) do
    local hl = row.node.type == "pipe_table_header" and head or body
    local lines = wrap_cells and not fits(row) and wrapped(row, hl) or nil
    if not lines then
      for _, pipe in ipairs(row.pipes) do
        over(ctx, "table_border", pipe, { virt_text = { { "│", hl } }, virt_text_pos = "overlay" })
      end
      for c, cell in ipairs(row.cells) do
        local r = cell.node.start_row
        local function shift(col, amount)
          if amount > 0 then
            add(ctx, true, r, col, { priority = 0, virt_text = { { pad(amount), PAD } }, virt_text_pos = "inline" })
          elseif amount < 0 then
            add(ctx, true, r, col + amount, { priority = 0, end_col = col, conceal = "" })
          end
        end
        local left, right = shifts(cols[c], cell)
        shift(cell.node.start_col, left)
        shift(cell.node.end_col, right)
      end
    end

    -- a table of one row has no bottom border, as in the original
    local edge = valid and (i == 1 and "above" or i == #rows and "below")
    if edge then
      local chunk = edge == "above" and border("┌", "┬", "┐", head) or border("└", "┴", "┘", body)
      local line = extend(push({}, pad(layout_col)), { chunk })
      local n = row.node
      local target = edge == "above" and n.start_row - 1 or n.end_row + (n.end_row == n.start_row and 1 or 0)
      if buf_line(ctx.buf, target) == "" and not ctx.used[target] then
        ctx.used[target] = true
        add(ctx, "table_border", target, 0, { virt_text = line, virt_text_pos = "overlay" })
      elseif lines then
        table.insert(lines, edge == "above" and 1 or #lines + 1, line)
      else
        add(ctx, "virtual_lines", n.start_row, 0, { virt_lines = { line }, virt_lines_above = edge == "above" })
      end
    end
    if lines then
      replace(row.node, lines)
    end
  end
end

-- Handlers -----------------------------------------------------------------------------------------------------------

-- Inline elements run first: the width of a table cell depends on them.
local HANDLERS = {
  {
    lang = "markdown_inline",
    query = [[
      (code_span) @code
      ((inline) @highlight (#lua-match? @highlight "==[^=]+=="))
      [(email_autolink) (full_reference_link) (image) (inline_link) (uri_autolink)] @link
      (shortcut_link) @shortcut
    ]],
    code = code_span,
    highlight = inline_highlight,
    link = link,
    shortcut = shortcut,
  },
  {
    lang = "html",
    query = "(comment) @comment",
    comment = function(ctx, node)
      over(ctx, true, node, { conceal = "" })
    end,
  },
  {
    lang = "yaml",
    query = [[
      (block_sequence_item) @bullet
      ((double_quote_scalar) @wiki (#lua-match? @wiki "^\"%[%[.+%]%]\"$"))
    ]],
    bullet = function(ctx, node)
      local icon = BULLETS[(depth(node, "block_sequence") - 1) % #BULLETS + 1]
      add(ctx, "bullet", node.start_row, node.start_col, {
        virt_text = { { icon, HL .. "Bullet" } },
        virt_text_pos = "overlay",
      })
    end,
    wiki = wiki_link,
  },
  {
    lang = "markdown",
    query = [[
      (fenced_code_block) @code
      [(thematic_break) (minus_metadata) (plus_metadata)] @dash
      (link_reference_definition (link_label) @footnote)
      [(atx_heading) (setext_heading)] @heading
      (list_item) @list
      (block_quote) @quote
      (pipe_table) @table
    ]],
    code = code_block,
    dash = dash,
    footnote = footnote,
    heading = heading,
    list = bullet,
    quote = quote,
    table = pipe_table,
  },
}

local log = {}

local function flush_log()
  fn.writefile(log, fn.stdpath("state") .. "/render-markdown.log", "a")
  log = {}
end

local function build_marks(buf, win, ranges)
  local ok, parser = pcall(ts.get_parser, buf)
  if not ok or not parser then
    log[#log + 1] = ("%s ERROR [Fail] - %d | %s | no treesitter parser found"):format(
      fn.strftime("%Y-%m-%d %H:%M:%S"),
      buf,
      vim.fs.basename(api.nvim_buf_get_name(buf))
    )
    return {}
  end
  for _, range in ipairs(ranges) do
    parser:parse(range)
  end
  local ctx = {
    buf = buf, win = win, ranges = ranges, parser = parser,
    lines = {}, marks = {}, callouts = {}, used = {},
  }
  local roots = {}
  parser:for_each_tree(function(tree, ltree)
    if overlaps(ctx, tree:root()) then
      local lang = ltree:lang()
      roots[lang] = roots[lang] or {}
      table.insert(roots[lang], tree:root())
    end
  end)
  for _, handler in ipairs(HANDLERS) do
    ctx.track = handler.lang ~= "markdown"
    for _, root in ipairs(roots[handler.lang] or {}) do
      each_node(ctx, root, handler.lang, handler.query, function(capture, node)
        handler[capture](ctx, node)
      end)
    end
  end
  return ctx.marks
end

-- Display ------------------------------------------------------------------------------------------------------------

---@type table<integer, table> state of every attached buffer
local bufs = {}
local enabled = true
-- extra lines around the cursor shown as source (:RenderMarkdown expand / contract)
local reveal = 0

local function buf_win(buf)
  local wins = fn.win_findbuf(buf)
  local current = api.nvim_get_current_win()
  return vim.tbl_contains(wins, current) and current or wins[1]
end

---Rows on screen in `win`, `offset` more on each side; folded rows take no room.
local function visible(buf, win, offset)
  return api.nvim_win_call(win, function()
    -- Not `line("w0")`: that scrolls a window whose size just changed before its marks are rebuilt.
    local top = math.max(fn.winsaveview().topline - 1 - offset, 0)
    local bottom, count = top, api.nvim_buf_line_count(buf)
    local size = api.nvim_win_get_height(win) + 2 * offset
    while bottom < count and size > 0 do
      bottom = bottom + 1
      if fn.foldclosed(bottom) == -1 then
        size = size - 1
      end
    end
    return { top, bottom }
  end)
end

local function covered(state, win)
  local range = visible(state.buf, win, 0)
  return vim.iter(state.ranges or {}):any(function(r)
    return r[1] <= range[1] and r[2] >= range[2]
  end)
end

local function set_wo(win, name, value)
  if vim.wo[win][0][name] ~= value then
    vim.wo[win][0][name] = value
  end
end

local function show(state, mark)
  if not mark.id then
    local ok, id = pcall(api.nvim_buf_set_extmark, state.buf, NS, mark.row, mark.col, mark.opts)
    mark.id = ok and id or nil
  end
end

---Rows drawn as virtual lines go above the next line that is on screen.
local function replacements(marks, count)
  local hidden, groups = {}, {}
  for _, mark in ipairs(marks) do
    if mark.opts.conceal_lines then
      local last = mark.last - (mark.last > mark.row and mark.opts.end_col == 0 and 1 or 0)
      for row = mark.row, last do
        hidden[row] = true
      end
    end
  end
  local replaced = vim.tbl_filter(function(mark)
    return mark.replace ~= nil
  end, marks)
  table.sort(replaced, function(a, b)
    return a.row < b.row
  end)
  for _, mark in ipairs(replaced) do
    local row = mark.row + 1
    while row < count and hidden[row] do
      row = row + 1
    end
    local group = groups[#groups]
    if not group or group.row ~= row then
      group = { row = row, col = 0, opts = { virt_lines = {}, virt_lines_above = true, strict = false } }
      groups[#groups + 1] = group
    end
    vim.list_extend(group.opts.virt_lines, mark.replace)
  end
  return groups
end

---Put the marks on screen, leaving the cursor line (or the selection) as source in editable buffers.
local function display(state, win, mode)
  local first, last = -1, -1
  if state.buf == api.nvim_get_current_buf() and vim.bo[state.buf].modifiable then
    first = api.nvim_win_get_cursor(win)[1] - 1
    last = first
    if mode == "v" or mode == "V" or mode == "\22" then
      local start = fn.line("v") - 1
      first, last = math.min(first, start), math.max(last, start)
    else
      first, last = first - reveal, last + reveal
    end
  end
  local shown = {}
  for _, mark in ipairs(state.marks) do
    if not mark.keep and mark.row <= last and mark.last >= first then
      if mark.id then
        api.nvim_buf_del_extmark(state.buf, NS, mark.id)
        mark.id = nil
      end
    else
      show(state, mark)
      shown[#shown + 1] = mark
    end
  end

  local groups = replacements(shown, api.nvim_buf_line_count(state.buf))
  local same = #groups == #state.groups
  for i, group in ipairs(groups) do
    local old = state.groups[i]
    same = same and group.row == old.row and vim.deep_equal(group.opts, old.opts)
  end
  if not same then
    for _, group in ipairs(state.groups) do
      if group.id then
        api.nvim_buf_del_extmark(state.buf, NS, group.id)
      end
    end
    state.groups = groups
    for _, group in ipairs(groups) do
      show(state, group)
    end
  end
end

local function clear(state)
  api.nvim_buf_clear_namespace(state.buf, NS, 0, -1)
  state.marks, state.groups, state.tick = {}, {}, nil
end

---The marks change how many lines a float of `vim.lsp.util.open_floating_preview` needs.
local function fit_lsp_float(state, win)
  if not vim.w[win].lsp_floating_bufnr then
    return
  end
  local height = api.nvim_win_text_height(win, {}).all
  for _, mark in ipairs(state.marks) do
    height = height + #(mark.replace or {}) + #(mark.opts.virt_lines or {}) - (mark.opts.conceal_lines and 1 or 0)
  end
  if height < api.nvim_win_get_height(win) then
    api.nvim_win_set_height(win, height)
  end
  local widest = fn.max(vim.tbl_map(width, api.nvim_buf_get_lines(state.buf, 0, -1, false)))
  if widest <= api.nvim_win_get_width(win) then
    vim.wo[win][0].wrap = false
  end
end

local function run(state, force)
  local buf = state.buf
  local win = api.nvim_buf_is_valid(buf) and buf_win(buf)
  if not win then
    return
  end
  local mode = fn.mode(true)
  local readonly = not vim.bo[buf].modifiable
  local render = state.enabled
    and (state.all_modes or readonly or mode == "n" or mode == "c" or mode == "t")
    and api.nvim_win_call(win, fn.winsaveview).leftcol == 0
    and not vim.wo[win].diff
  local wins = fn.win_findbuf(buf)
  for _, w in ipairs(wins) do
    set_wo(w, "conceallevel", render and (readonly and 2 or 3) or vim.go.conceallevel)
    set_wo(w, "concealcursor", render and (readonly and "nvic" or "") or vim.go.concealcursor)
  end
  if not render then
    return clear(state)
  end
  local tick = api.nvim_buf_get_changedtick(buf)
  if force or state.tick ~= tick or not covered(state, win) then
    local ranges = vim.tbl_map(function(w)
      return visible(buf, w, 10)
    end, wins)
    table.sort(ranges, function(a, b)
      return a[1] < b[1]
    end)
    local merged = {}
    for _, range in ipairs(ranges) do
      local last = merged[#merged]
      if last and range[1] <= last[2] + 1 then
        last[2] = math.max(last[2], range[2])
      else
        merged[#merged + 1] = range
      end
    end
    local marks = build_marks(buf, win, merged)
    clear(state)
    state.marks, state.ranges, state.tick = marks, merged, tick
    if not state.rendered then
      state.rendered = true
      fit_lsp_float(state, win)
    end
  end
  display(state, win, mode)
end

local function update(buf, force)
  local state = bufs[buf]
  local win = state and api.nvim_buf_is_valid(buf) and buf_win(buf)
  if not win then
    return
  end
  local parse = state.tick ~= api.nvim_buf_get_changedtick(buf) or not covered(state, win)
  local callback = vim.schedule_wrap(function()
    run(state, force)
  end)
  if force or not parse then
    return callback()
  end
  -- the first change renders at once, the ones that follow wait for a pause
  if not state.timer:is_active() then
    callback()
    callback = function() end
  end
  state.timer:start(DEBOUNCE_MS, 0, callback)
end

local function set_buf(buf, value)
  local state = bufs[buf]
  if state then
    if value == nil then
      value = not state.enabled
    end
    state.enabled = value
    update(buf, true)
  end
end

function M.is_enabled()
  return enabled
end

function M.set_enabled(value)
  if value == nil then
    value = not enabled
  end
  enabled = value
  for buf in pairs(bufs) do
    set_buf(buf, value)
  end
end

function M.attach(buf)
  if bufs[buf] then
    return
  end
  local stat = vim.uv.fs_stat(api.nvim_buf_get_name(buf))
  if stat and stat.size > MAX_BYTES then
    return
  end
  local all_modes = vim.bo[buf].buftype == "nofile"
  bufs[buf] = {
    buf = buf, enabled = enabled, all_modes = all_modes, timer = assert(vim.uv.new_timer()), marks = {}, groups = {},
  }
  local events = {
    "BufWinEnter", "BufLeave", "CmdlineChanged", "CursorHold", "CursorMoved", "DiffUpdated", "ModeChanged",
    "TextChanged", "WinScrolled",
  }
  if all_modes then
    vim.list_extend(events, { "CursorHoldI", "CursorMovedI", "TextChangedI" })
  end
  api.nvim_create_autocmd(events, {
    group = GROUP,
    buffer = buf,
    callback = function()
      if bufs[buf] and bufs[buf].enabled then
        update(buf)
      end
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = GROUP,
    buffer = buf,
    once = true,
    callback = function()
      bufs[buf].timer:close()
      bufs[buf] = nil
    end,
  })
  if enabled then
    update(buf, true)
  end
end

-- Commands -----------------------------------------------------------------------------------------------------------

---Rendered copy in a split, following the source; run again to close it.
local function preview()
  local src = api.nvim_get_current_buf()
  local state = bufs[src]
  if not state then
    return
  end
  if state.preview then
    return api.nvim_buf_delete(state.preview, {})
  end
  local src_win = api.nvim_get_current_win()
  set_buf(src, false)
  local buf = api.nvim_create_buf(false, true)
  state.preview = buf
  local win = api.nvim_open_win(buf, false, { split = "right" })
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = vim.bo[src].filetype
  local function sync(ev)
    if not api.nvim_win_is_valid(win) or not api.nvim_win_is_valid(src_win) then
      return
    end
    if not ev or ev.event:find("^Text") then
      vim.bo[buf].modifiable = true
      api.nvim_buf_set_lines(buf, 0, -1, false, api.nvim_buf_get_lines(src, 0, -1, false))
      vim.bo[buf].modifiable = false
    end
    pcall(api.nvim_win_set_cursor, win, api.nvim_win_get_cursor(src_win))
    update(buf)
  end
  sync()
  local follow = api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "TextChanged", "TextChangedI" }, {
    buffer = src,
    callback = sync,
  })
  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      state.preview = nil
      pcall(api.nvim_del_autocmd, follow)
      set_buf(src, true)
    end,
  })
end

local function set_reveal(amount)
  reveal = math.max(reveal + amount, 0)
  M.set_enabled(true)
end

local function set_current(value)
  set_buf(api.nvim_get_current_buf(), value)
end

-- stylua: ignore
local COMMANDS = {
  enable = function() M.set_enabled(true) end,
  disable = function() M.set_enabled(false) end,
  toggle = function() M.set_enabled() end,
  set = M.set_enabled,
  buf_enable = function() set_current(true) end,
  buf_disable = function() set_current(false) end,
  buf_toggle = function() set_current() end,
  set_buf = set_current,
  expand = function() set_reveal(1) end,
  contract = function() set_reveal(-1) end,
  preview = preview,
  debug = function()
    local state = bufs[api.nvim_get_current_buf()] or { marks = {}, groups = {} }
    require("weld.markdown.debug").show(vim.list_extend(vim.list_extend({}, state.marks), state.groups))
  end,
  config = function() require("weld.markdown.debug").config() end,
  log = function()
    flush_log()
    vim.cmd.tabnew(fn.stdpath("state") .. "/render-markdown.log")
  end,
}

local function matching(prefix, words)
  return vim.tbl_filter(function(word)
    return vim.startswith(word, prefix)
  end, words)
end

local ready = false

---Called for every markdown buffer; only the first one does anything.
function M.setup()
  if ready then
    return
  end
  ready = true
  set_highlights()
  -- these hide whole fence lines, which the code block rendering draws on
  local query = ts.query.get("markdown", "highlights")
  for id, directives in pairs(query and query.info.patterns or {}) do
    for _, directive in ipairs(directives) do
      if directive[1] == "set!" and directive[2] == "conceal_lines" then
        query.query:disable_pattern(id)
      end
    end
  end

  api.nvim_create_autocmd("ColorScheme", { group = GROUP, callback = set_highlights })
  api.nvim_create_autocmd("User", {
    group = GROUP,
    pattern = "WeldRound",
    callback = function()
      for buf, state in pairs(bufs) do
        if state.enabled then
          update(buf, true)
        end
      end
    end,
  })
  api.nvim_create_autocmd("VimLeave", {
    group = GROUP,
    callback = function()
      if #log > 0 then
        flush_log()
      end
    end,
  })
  api.nvim_create_autocmd("WinResized", {
    group = GROUP,
    callback = function()
      for _, win in ipairs(vim.v.event.windows or {}) do
        local state = api.nvim_win_is_valid(win) and bufs[api.nvim_win_get_buf(win)]
        if state and state.enabled then
          update(state.buf, true)
        end
      end
    end,
  })
  api.nvim_create_user_command("RenderMarkdown", function(opts)
    local name, value = opts.fargs[1] or "enable", opts.fargs[2]
    local err
    if #opts.fargs > 2 then
      err = "invalid # arguments - " .. #opts.fargs
    elseif not COMMANDS[name] then
      err = "invalid command - " .. name
    elseif value and name ~= "set" and name ~= "set_buf" then
      err = "no arguments allowed - " .. name
    elseif value and value ~= "true" and value ~= "false" then
      err = ("invalid argument - %s(%s)"):format(name, value)
    end
    if err then
      return vim.notify("render-markdown.nvim: " .. err, vim.log.levels.ERROR)
    end
    local arg
    if value then
      arg = value == "true"
    end
    COMMANDS[name](arg)
  end, {
    nargs = "*",
    desc = "render-markdown.nvim commands",
    complete = function(lead, cmdline)
      if cmdline:find("%sset%s") or cmdline:find("%sset_buf%s") then
        return matching(lead, { "true", "false" })
      end
      local names = vim.tbl_keys(COMMANDS)
      table.sort(names)
      return matching(lead, names)
    end,
  })
  require("weld.toggles")
    .new({ name = "Render Markdown", get = M.is_enabled, set = M.set_enabled })
    :map("<leader>um")
end

return M
