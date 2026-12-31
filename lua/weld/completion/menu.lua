-- Derived from blink.cmp (MIT, Liam Dyer)
-- The completion floats: the menu, its documentation and their scrollbars.
local M = {}
local api, fn = vim.api, vim.fn
local screen = require("weld.lsp.float")
local ns = api.nvim_create_namespace("weld_completion")
local Kinds = vim.lsp.protocol.CompletionItemKind
local PADDED = { " ", "", "", " ", "", "", " ", " " }
local MENU_HEIGHT, MENU_WIDTH, DOCS_HEIGHT, DOCS_WIDTH = 10, 15, 20, 80

local function in_cmdline()
  return api.nvim_get_mode().mode == "c"
end

-- Floats ---------------------------------------------------------------------

local function float(options)
  return { options = options }
end

-- `padded` holds one blank column on each side of the docs; the scrollbar uses the right one.
local menu = float({ winhighlight = "Normal:BlinkCmpMenu,FloatBorder:BlinkCmpMenuBorder,CursorLine:BlinkCmpMenuSelection,Search:None", scrolloff = 2 })
local docs = float({
  winhighlight = "Normal:BlinkCmpDoc,FloatBorder:BlinkCmpDocBorder,EndOfBuffer:BlinkCmpDoc", scrolloff = 0,
  wrap = true, linebreak = true,
})
docs.padded = true

local function is_open(f)
  return f.win ~= nil and api.nvim_win_is_valid(f.win)
end

-- Nothing redraws floats while the command line waits for a key.
local redraw_queued = false
local function redraw()
  if redraw_queued or not in_cmdline() then return end
  redraw_queued = true
  vim.schedule(function()
    redraw_queued = false
    for _, f in ipairs({ menu, docs }) do
      for _, win in ipairs({ f.win, f.gutter, f.thumb }) do
        if api.nvim_win_is_valid(win) then api.nvim__redraw({ win = win, flush = true }) end
      end
    end
  end)
end

local function buffer(f)
  if not f.buf or not api.nvim_buf_is_valid(f.buf) then
    f.buf = api.nvim_create_buf(false, true)
    vim.bo[f.buf].tabstop = 1 -- keeps tab widths predictable
  end
  return f.buf
end

local function set_lines(f, lines)
  local buf = buffer(f)
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
end

local function open_float(f)
  if is_open(f) then return end
  f.win = api.nvim_open_win(buffer(f), false, {
    relative = "cursor", style = "minimal", width = 1, height = 1, row = 1, col = 1, zindex = 1001,
    border = f.padded and PADDED or "none", noautocmd = true,
  })
  for name, value in pairs(f.options) do vim.wo[f.win][name] = value end
  vim.wo[f.win].wrap = f.options.wrap or false
  vim.wo[f.win].foldenable = false
  vim.wo[f.win].conceallevel = 2
  vim.wo[f.win].concealcursor = "n"
  vim.wo[f.win].cursorlineopt = "line"
end

local function close_part(f, key)
  if f[key] and api.nvim_win_is_valid(f[key]) then api.nvim_win_close(f[key], true) end
  f[key] = nil
end

local function close_float(f)
  for _, key in ipairs({ "thumb", "gutter", "win" }) do close_part(f, key) end
  redraw()
end

local bar_buf
local function bar(f, key, group, config)
  if f[key] and api.nvim_win_is_valid(f[key]) then return api.nvim_win_set_config(f[key], config) end
  if not bar_buf or not api.nvim_buf_is_valid(bar_buf) then bar_buf = api.nvim_create_buf(false, true) end
  f[key] = api.nvim_open_win(bar_buf, false, vim.tbl_extend("force", config, {
    style = "minimal", focusable = false, noautocmd = true, border = "none",
  }))
  vim.wo[f[key]].winhighlight = ("Normal:%s,EndOfBuffer:%s"):format(group, group)
end

local function scrollbar(f)
  local config = api.nvim_win_get_config(f.win)
  local total = api.nvim_win_text_height(f.win, {}).all
  local height = config.height
  if height >= total then
    close_part(f, "thumb")
    close_part(f, "gutter")
    return redraw()
  end
  local above = fn.line("w0", f.win) > 1 and api.nvim_win_text_height(f.win, { end_row = fn.line("w0", f.win) - 2 }).all or 0
  local size = math.max(1, math.floor(height * height / total + 0.5) - 1)
  local offset = math.min(math.floor(above / (total - height) * (height - size) + 0.5), height - 1)
  local base = { relative = "win", win = f.win, width = 1, col = config.width + (f.padded and 1 or 0) }
  bar(f, "gutter", "BlinkCmpScrollBarGutter", vim.tbl_extend("force", base, { row = 0, height = height, zindex = 1002 }))
  bar(f, "thumb", "BlinkCmpScrollBarThumb", vim.tbl_extend("force", base, {
    row = offset, height = math.max(1, math.min(size, height - offset)), zindex = 1003,
  }))
  redraw()
end

--- Outer size: { width, height }, and the columns taken on the left and right.
local function measure(f)
  local left = f.padded and 1 or 0
  local right = (f.padded or f.thumb) and 1 or 0
  return api.nvim_win_get_width(f.win) + left + right, api.nvim_win_get_height(f.win), left, right
end

-- Rows -----------------------------------------------------------------------

local rows, selected, drawn = {}, nil, nil

local function truncate(text, width)
  if api.nvim_strwidth(text) <= width then return text end
  return fn.strcharpart(text, 0, width - 1) .. "…"
end

local function pad(text, width)
  return text .. (" "):rep(width - api.nvim_strwidth(text))
end

local function clean(text)
  return type(text) == "string" and (text:gsub("\n", "↲"):gsub("…", "… ")) or ""
end

local function row_of(item)
  local icon, group = require("weld.icons").lsp_kind(Kinds[item.kind])
  if item.loading then icon, group = "󰒡", nil end
  local details = type(item.labelDetails) == "table" and item.labelDetails or {}
  local label = clean(item.label) .. (item.kind == Kinds.Snippet and "~" or "")
  return {
    item = item, label = label, text = truncate(label .. clean(details.detail), 60),
    description = truncate(clean(details.description), 30),
    icon = item.color_group and "██" or icon .. " ", group = item.color_group or group,
    deprecated = item.deprecated or (item.tags and vim.list_contains(item.tags, 1)),
  }
end

local label_cache, label_count = {}, 0
local function label_syntax(label)
  local lang = drawn.lang
  if not lang then return {} end
  local key = lang .. "\0" .. label
  if label_cache[key] then return label_cache[key] end
  local marks = {}
  local ok, parser = pcall(vim.treesitter.get_string_parser, label, lang)
  if ok then
    parser:parse(true)
    parser:for_each_tree(function(tree, language)
      local query = tree and vim.treesitter.query.get(language:lang(), "highlights")
      if not query then return end
      for capture, node in query:iter_captures(tree:root(), label) do
        local _, from, _, to = node:range()
        local name = query.captures[capture]
        if name ~= "spell" then marks[#marks + 1] = { from, to, ("@%s.%s"):format(name, lang) } end
      end
    end)
  end
  if label_count > 1000 then label_cache, label_count = {}, 0 end
  label_cache[key], label_count = marks, label_count + 1
  return marks
end

-- Computed only for the rows that reach the screen.
local function row_marks(row)
  if row.marks then return row.marks end
  local start = 1 + #row.icon + 1
  local finish = start + #row.text
  local marks = { { 1, start - 1, row.group, 20000 } }
  local function mark(from, to, group)
    from, to = math.min(start + from, finish), math.min(start + to, finish)
    if from < to then marks[#marks + 1] = { from, to, group } end
  end
  mark(0, #row.label, row.deprecated and "BlinkCmpLabelDeprecated" or "BlinkCmpLabel")
  mark(#row.label, #row.text, "BlinkCmpLabelDetail")
  if row.item.source == "lsp" and not row.deprecated then
    for _, m in ipairs(label_syntax(row.label)) do mark(m[1], m[2], m[3]) end
  end
  if not row.item.loading then
    for _, at in ipairs(require("weld.bridge").complete_offsets(drawn.line, drawn.col, row.item.label)) do
      mark(at, at + 1, "BlinkCmpLabelMatch")
    end
  end
  if row.description ~= "" then
    marks[#marks + 1] = { row.width - 1 - #row.description, row.width - 1, "BlinkCmpLabelDescription" }
  end
  row.marks = marks
  return marks
end

api.nvim_set_decoration_provider(ns, {
  on_win = function(_, win) return win == menu.win end,
  on_line = function(_, _, buf, line)
    local row = rows[line + 1]
    if not row then return end
    local function mark(from, to, group, priority)
      api.nvim_buf_set_extmark(buf, ns, line, from, {
        end_col = to, hl_group = group, hl_mode = "combine", ephemeral = true, priority = priority,
      })
    end
    for _, m in ipairs(row_marks(row)) do
      if m[3] then mark(m[1], m[2], m[3], m[4]) end
    end
    -- 'cursorline' sits below the label colours; its background has to win over theirs.
    if line + 1 == selected then mark(0, row.width, "BlinkCmpMenuSelection", 10000) end
  end,
})

function M.highlights()
  local groups = {
    LabelDeprecated = "PmenuExtra",
    LabelDetail = "PmenuExtra",
    LabelDescription = "PmenuExtra",
    Source = "PmenuExtra",
    Kind = "PmenuKind",
    ScrollBarThumb = "PmenuThumb",
    ScrollBarGutter = "PmenuSbar",
    GhostText = "NonText",
    Menu = "Pmenu",
    MenuBorder = "Pmenu",
    MenuSelection = "PmenuSel",
    Doc = "NormalFloat",
    DocBorder = "NormalFloat",
    DocSeparator = "NormalFloat",
    DocCursorLine = "Visual",
    SignatureHelp = "NormalFloat",
    SignatureHelpBorder = "NormalFloat",
    SignatureHelpActiveParameter = "LspSignatureActiveParameter",
  }
  for _, kind in ipairs(Kinds) do
    groups["Kind" .. kind] = "BlinkCmpKind"
  end
  require("weld.hl").set("BlinkCmp", groups)
end

-- Placement ------------------------------------------------------------------

--- Row (0-based) and column of the command line on screen.
local function cmdline_position()
  local ok, pos = pcall(function() return require("weld.noice").cmdline_pos() end)
  if ok and pos then return pos[1] - 1, pos[2] end
  return vim.o.lines - math.max(1, vim.o.cmdheight), 0
end

--- Screen lines free above and below the cursor.
local function room()
  if in_cmdline() then
    local row = cmdline_position()
    return row, screen.bottom() - row - 1
  end
  local cursor = api.nvim_win_get_cursor(0)
  local row = fn.screenpos(0, cursor[1], cursor[2]).row
  return row - 1, screen.bottom() - row
end

local function place_docs()
  if not is_open(docs) or not is_open(menu) then return end
  local width = 10
  for _, line in ipairs(api.nvim_buf_get_lines(docs.buf, 0, -1, false)) do width = math.max(width, api.nvim_strwidth(line)) end
  -- A narrower window wraps more, so its height comes after its width.
  local function fit(columns)
    api.nvim_win_set_width(docs.win, columns)
    api.nvim_win_set_height(docs.win, math.min(api.nvim_win_text_height(docs.win, {}).all, DOCS_HEIGHT))
  end
  fit(math.min(width, DOCS_WIDTH))

  local config = api.nvim_win_get_config(menu.win)
  local origin = config.relative == "win" and api.nvim_win_get_position(config.win) or { 0, 0 }
  local menu_width, menu_height, _, menu_right = measure(menu)
  local row = config.row + origin[1]
  local col = math.max(0, math.min(config.col + origin[2], vim.o.columns - config.width))
  local above, below = room()
  local up = row < above
  local space = {
    n = { up and row or above, menu.right - col },
    s = { up and below or screen.bottom() - menu_height - row, menu.right - col },
    e = { up and above or below, menu.right - col - menu_width },
    w = { up and above or below, col },
  }
  local docs_width, docs_height, left, right = measure(docs)
  -- First side with a comfortable 50x10; otherwise the one that shows the most.
  local side, best
  for _, dir in ipairs(up and { "e", "w", "n", "s" } or { "e", "w", "s", "n" }) do
    local score = (space[dir][1] >= 10 and space[dir][2] >= 50) and math.huge
      or math.min(docs_height, space[dir][1], space[dir][2])
    if not best or score > best then side, best = dir, score end
  end
  width = math.min(docs_width, space[side][2]) - left - right
  if space[side][1] <= 0 or width <= 0 then return close_float(docs) end
  if width < docs_width - left - right then
    fit(width)
    docs_height = api.nvim_win_get_height(docs.win)
  end
  local height = math.min(docs_height, space[side][1])
  local beside = up and height > menu_height and menu_height - height or 0
  api.nvim_win_set_config(docs.win, {
    relative = "win", win = menu.win, width = width, height = height,
    row = side == "n" and (up and -height or -1 - height) or side == "s" and menu_height + (up and 1 or 0) or beside,
    col = side == "e" and config.width + menu_right or side == "w" and -(width + left + right) or 0,
  })
  scrollbar(docs)
end

function M.position()
  if not is_open(menu) then return end
  local ctx = drawn.ctx
  local above, below = room()
  local down = math.min(MENU_HEIGHT, below) >= math.min(MENU_HEIGHT, above)
  local height = math.min(#rows, MENU_HEIGHT, down and below or above)
  if height <= 0 then return M.close() end
  local config = { width = drawn.width, height = height }
  -- The label column (after the padding, the icon and the gap) lines up with the keyword.
  if in_cmdline() then
    local row, col = cmdline_position()
    config.relative, config.row = "editor", row + (down and 1 or -height)
    config.col = math.max(col + ctx.start + 1 - 4, 0)
  else
    local row, col = unpack(api.nvim_win_get_cursor(0))
    config.relative, config.row = "cursor", down and 1 or -height
    config.col = fn.virtcol({ row, ctx.start }) - fn.virtcol({ row, col }) - 4
    local at = fn.screenpos(0, row, col + 1).col - 1
    if at >= menu.right then menu.right = vim.o.columns end
    local bar = #rows > height and 1 or 0
    config.col = math.max(-at, math.min(config.col, menu.right - drawn.width - bar - at))
  end
  api.nvim_win_set_config(menu.win, config)
  scrollbar(menu)
  place_docs()
end

-- Menu -----------------------------------------------------------------------

local WRAP_FLAGS = { "t", "c", "a" }

--- Draw the items; `show` opens the menu when it is not open yet.
function M.draw(ctx, items, show)
  rows = vim.tbl_map(row_of, items)
  local label, description = 0, 0
  for _, row in ipairs(rows) do
    label = math.max(label, api.nvim_strwidth(row.text))
    description = math.max(description, api.nvim_strwidth(row.description))
  end
  local lines, width = {}, 0
  for i, row in ipairs(rows) do
    local tail = row.description == "" and "" or " " .. row.description
    lines[i] = " " .. row.icon .. " " .. pad(row.text, label + 1 + description - api.nvim_strwidth(tail)) .. tail .. " "
    row.width = #lines[i]
    width = math.max(width, api.nvim_strwidth(lines[i]))
  end
  drawn = {
    ctx = ctx, line = ctx.line, col = ctx.col, width = math.max(width, MENU_WIDTH),
    lang = vim.treesitter.language.get_lang(vim.bo.filetype),
  }
  selected = selected and math.min(selected, #rows)
  set_lines(menu, lines)
  if show and not is_open(menu) then
    -- Wrapping the line while the menu is open would move the keyword away from it.
    local flags = vim.tbl_filter(function(flag) return vim.bo.formatoptions:find(flag, 1, true) end, WRAP_FLAGS)
    menu.restore = { buf = api.nvim_get_current_buf(), flags = table.concat(flags) }
    vim.opt_local.formatoptions:remove(flags)
    open_float(menu)
    menu.right = screen.right(0)
    M.select(selected)
  end
  M.position()
end

function M.select(index)
  selected = index
  if not is_open(menu) then return end
  vim.wo[menu.win].cursorline = index ~= nil
  api.nvim_win_set_cursor(menu.win, { index or 1, 0 })
  scrollbar(menu)
end

function M.close()
  M.close_docs()
  if not menu.win then return end
  close_float(menu)
  local restore = menu.restore
  if restore and api.nvim_buf_is_valid(restore.buf) then
    vim.bo[restore.buf].formatoptions = vim.bo[restore.buf].formatoptions .. restore.flags
  end
  menu.restore = nil
end

function M.is_open()
  return is_open(menu)
end

-- Documentation --------------------------------------------------------------

function M.show_docs(item)
  if not is_open(menu) then return end
  local detail = type(item.detail) == "string" and vim.split(item.detail, "[\r\n]+", { trimempty = true }) or {}
  local doc = item.documentation
  if type(doc) == "string" then doc = { kind = "plaintext", value = doc } end
  -- as noice.nvim: Neovim's own conversion puts blank lines between the @param entries
  local body = type(doc) == "table" and vim.split(doc.value or "", "\n") or {}
  if type(doc) == "table" and doc.kind == "markdown" then body = require("weld.lsp.baseline").replace(body) end
  if type(doc) == "table" and doc.kind == "plaintext" and doc.value ~= "" then body = vim.list_extend(vim.list_extend({ "```" }, body), { "```" }) end
  if #body == 1 and body[1] == "" then body = {} end
  if #detail + #body == 0 then return M.close_docs() end
  if docs.item ~= item or not is_open(docs) then
    docs.item = item
    -- The documentation may start with its own separator.
    if #detail > 0 and #body > 1 and (body[1] == "---" or body[1] == "***") then table.remove(body, 1) end
    -- Blank lines come one at a time, fences take no row, and any other separator is one too: as text, it would make a
    -- heading of the paragraph above it.
    local text, fences, rules, fenced = {}, {}, {}, false
    for _, line in ipairs(body) do
      local fence = line:find("^%s*```") ~= nil
      if fence then fenced = not fenced end
      local rule = not fenced and (line == "---" or line == "***")
      if rule then line = "" end
      if fenced or rule or line ~= "" or text[#text] ~= "" then text[#text + 1] = line end
      if fence then fences[#fences + 1] = #text end
      if rule then rules[#rules + 1] = #text end
    end
    body = text
    local lines = vim.list_extend({}, detail)
    if #detail > 0 and #body > 0 then
      lines[#lines + 1] = ""
      table.insert(rules, 0)
    end
    vim.list_extend(lines, body)
    set_lines(docs, lines)
    api.nvim_buf_clear_namespace(docs.buf, ns, 0, -1)
    if #detail > 0 then screen.highlight(docs.buf, ns, 0, #detail, vim.bo.filetype) end
    if #body > 0 then screen.highlight(docs.buf, ns, #lines - #body, #lines, "markdown") end
    for _, row in ipairs(rules) do
      api.nvim_buf_set_extmark(docs.buf, ns, #lines - #body + row - 1, 0, {
        virt_text = { { ("─"):rep(DOCS_WIDTH), "BlinkCmpDocSeparator" } }, virt_text_pos = "overlay",
      })
    end
    for _, row in ipairs(fences) do
      api.nvim_buf_set_extmark(docs.buf, ns, #lines - #body + row - 1, 0, { conceal_lines = "" })
    end
    require("weld.lsp.baseline").paint(docs.buf)
  end
  open_float(docs)
  api.nvim_win_set_cursor(docs.win, { 1, 0 })
  place_docs()
end

function M.docs_open()
  return is_open(docs)
end

function M.close_docs()
  if docs.win then close_float(docs) end
  docs.item = nil
end

function M.scroll_docs(count)
  if not is_open(docs) then return end
  local line = count < 0 and math.max(1, fn.line("w0", docs.win) + count)
    or math.min(api.nvim_buf_line_count(docs.buf), fn.line("w$", docs.win) + count)
  api.nvim_win_set_cursor(docs.win, { line, 0 })
  scrollbar(docs)
end

return M
