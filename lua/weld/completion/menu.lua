-- Derived from blink.cmp (MIT, Liam Dyer)
-- The completion floats: the menu and its documentation.
local M = {}
local api, fn = vim.api, vim.fn
local round = require("weld.round")
local ns = api.nvim_create_namespace("weld_completion")
local Kinds = vim.lsp.protocol.CompletionItemKind
local MENU_HEIGHT, MENU_WIDTH, DOCS_HEIGHT, DOCS_WIDTH = 10, 15, 20, 80

local function in_cmdline()
  return api.nvim_get_mode().mode == "c"
end

-- Floats ---------------------------------------------------------------------

local menu, docs = {}, {}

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
      if is_open(f) then api.nvim__redraw({ win = f.win, flush = true }) end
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

local function open_float(f, options)
  if is_open(f) then return end
  f.width = nil
  f.win = api.nvim_open_win(buffer(f), false, {
    relative = "editor", style = "minimal", width = 1, height = 1, row = 1, col = 1, zindex = 1001, noautocmd = true,
  })
  local tone = round.filled() and "WeldPanel" or "Normal"
  options.winhighlight = ("NormalFloat:%s,Normal:%s,EndOfBuffer:%s,FoldColumn:%s,FloatBorder:WeldOutline,CursorLine:WeldPill,Search:None")
    :gsub("%%s", tone)
  options.foldenable, options.conceallevel, options.concealcursor, options.cursorlineopt = false, 2, "n", "line"
  for name, value in pairs(options) do vim.wo[f.win][name] = value end
end

--- `width` and `height` are those of the text; the border depends on the width only.
local function place(f, row, col, width, height)
  local config = { relative = "editor", row = row, col = col, width = width, height = height }
  if f.width ~= width then
    config = vim.tbl_extend("force", config, (round.border(width)))
    f.width = width
  end
  api.nvim_win_set_config(f.win, config)
  f.at = { row = row, col = col, width = width + 2, height = height + 2 }
  redraw()
end

local function close_float(f)
  if is_open(f) then api.nvim_win_close(f.win, true) end
  f.win = nil
  redraw()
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
  local icon = item.loading and "󰒡" or require("weld.icons").lsp_kind(Kinds[item.kind])
  local details = type(item.labelDetails) == "table" and item.labelDetails or {}
  local label = clean(item.label) .. (item.kind == Kinds.Snippet and "~" or "")
  return {
    item = item, label = label, text = truncate(label .. clean(details.detail), 60),
    description = truncate(clean(details.description), 30),
    icon = item.color_group and "● " or icon .. " ", group = item.color_group or "WeldMuted",
    deprecated = item.deprecated or (item.tags and vim.list_contains(item.tags, 1)),
  }
end

-- Computed only for the rows that reach the screen.
local function row_marks(row)
  if row.marks then return row.marks end
  local start = 2 + #row.icon + 1
  local finish = start + #row.text
  local marks = { { 2, start - 1, row.group } }
  local function mark(from, to, group)
    from, to = math.min(start + from, finish), math.min(start + to, finish)
    if from < to then marks[#marks + 1] = { from, to, group } end
  end
  if row.deprecated then mark(0, #row.label, "WeldFaint") end
  mark(#row.label, #row.text, "WeldMuted")
  if not row.item.loading then
    for _, at in ipairs(require("weld.bridge").complete_offsets(drawn.line, drawn.col, row.item.label)) do
      mark(at, at + 1, "WeldAccent")
    end
  end
  if row.description ~= "" then
    marks[#marks + 1] = { row.width - 2 - #row.description, row.width - 2, "WeldMuted" }
  end
  row.marks = marks
  return marks
end

api.nvim_set_decoration_provider(ns, {
  on_win = function(_, win) return win == menu.win end,
  on_line = function(_, _, buf, line)
    local row = rows[line + 1]
    if not row then return end
    for _, m in ipairs(row_marks(row)) do
      api.nvim_buf_set_extmark(buf, ns, line, m[1], { end_col = m[2], hl_group = m[3], hl_mode = "combine", ephemeral = true })
    end
    if line + 1 ~= selected then return end
    -- the ends of the pill; 'cursorline' paints what is between them
    local edge = round.filled() and "WeldPillEdge" or "WeldPillEdgeLoose"
    api.nvim_buf_set_extmark(buf, ns, line, 0, { virt_text = { { round.LEFT, edge } }, virt_text_pos = "overlay", ephemeral = true })
    api.nvim_buf_set_extmark(buf, ns, line, 0, {
      virt_text = { { round.RIGHT, edge } }, virt_text_win_col = drawn.width - 1, ephemeral = true,
    })
  end,
})

function M.highlights()
  local groups = { Kind = "PmenuKind" }
  for _, kind in ipairs(Kinds) do
    groups["Kind" .. kind] = "BlinkCmpKind"
  end
  require("weld.hl").set("BlinkCmp", groups)
  api.nvim_create_autocmd("User", {
    group = api.nvim_create_augroup("WeldCompletionLook", { clear = true }),
    pattern = "WeldRound",
    callback = function() M.close() end, -- the corners changed
  })
end

-- Placement ------------------------------------------------------------------

--- Row (0-based) and column of the command line on screen, and the rows its panel has around the text.
local function cmdline_position()
  local ok, pos = pcall(function() return require("weld.noice").cmdline_pos() end)
  if ok and pos then return pos[1] - 1, pos[2], pos[3] or 1 end
  return vim.o.lines - math.max(1, vim.o.cmdheight), 0, 0
end

--- Screen lines free above and below the cursor.
local function room()
  if in_cmdline() then
    local row, _, rim = cmdline_position()
    return row - rim, round.bottom() - row - 1 - rim
  end
  local cursor = api.nvim_win_get_cursor(0)
  local row = fn.screenpos(0, cursor[1], cursor[2]).row
  return row - 1, round.bottom() - row
end

local function place_docs()
  if not is_open(docs) or not is_open(menu) then return end
  local widest = 10
  for _, line in ipairs(api.nvim_buf_get_lines(docs.buf, 0, -1, false)) do widest = math.max(widest, api.nvim_strwidth(line)) end
  widest = math.min(widest, DOCS_WIDTH) + 2 -- one column of air at each side
  local function text_height(width)
    api.nvim_win_set_width(docs.win, width)
    return math.min(api.nvim_win_text_height(docs.win, {}).all, DOCS_HEIGHT)
  end

  -- What each side leaves for the text of a second panel, one cell away from the menu.
  local at, above, below = menu.at, room()
  local up = at.row < above
  local tall, wide = (up and above or below) - 2, menu.right - at.col - 2
  local space = {
    n = { up and at.row - 3 or above - 2, wide },
    s = { up and below - 2 or below - at.height - 3, wide },
    e = { tall, menu.right - at.col - at.width - 3 },
    w = { tall, at.col - 3 },
  }
  -- First side with a comfortable 50x10; otherwise the one that shows the most.
  local wanted, side, best = text_height(widest), nil, nil
  for _, dir in ipairs(up and { "e", "w", "n", "s" } or { "e", "w", "s", "n" }) do
    local score = (space[dir][1] >= 10 and space[dir][2] >= 50) and math.huge or math.min(wanted, space[dir][1], space[dir][2])
    if not best or score > best then side, best = dir, score end
  end
  local width = math.min(widest, space[side][2])
  if width <= 2 or space[side][1] <= 0 then return close_float(docs) end
  local height = math.min(text_height(width), space[side][1])
  local row = up and at.row + at.height - height - 2 or at.row
  local col = at.col
  if side == "e" then
    col = at.col + at.width + 1
  elseif side == "w" then
    col = at.col - 1 - width - 2
  elseif side == "n" then
    row = (up and at.row - 1 or above) - height - 2
  else
    row = up and round.bottom() - below or at.row + at.height + 1
  end
  place(docs, row, col, width, height)
end

function M.position()
  if not is_open(menu) then return end
  local ctx = drawn.ctx
  local above, below = room()
  above, below = above - 2, below - 2 -- the rims
  local down = math.min(MENU_HEIGHT, below) >= math.min(MENU_HEIGHT, above)
  local height = math.min(#rows, MENU_HEIGHT, down and below or above)
  if height <= 0 then return M.close() end
  -- The label column (after the rim, the padding, the icon and the gap) lines up with the keyword.
  local col
  if in_cmdline() then
    col = select(2, cmdline_position()) + ctx.start + 1 - 6
  else
    local cursor = api.nvim_win_get_cursor(0)
    col = fn.screenpos(0, cursor[1], cursor[2] + 1).col - 1
    if col >= menu.right then menu.right = vim.o.columns end
    col = col + fn.virtcol({ cursor[1], ctx.start }) - fn.virtcol(cursor) - 6
  end
  col = math.max(0, math.min(col, menu.right - drawn.width - 2))
  place(menu, down and round.bottom() - below - 2 or above - height, col, drawn.width, height)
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
  local width = math.max(label + 1 + description + 7, MENU_WIDTH)
  local lines = {}
  for i, row in ipairs(rows) do
    local tail = row.description == "" and "" or " " .. row.description
    lines[i] = "  " .. row.icon .. " " .. pad(row.text, width - 7 - api.nvim_strwidth(tail)) .. tail .. "  "
    row.width = #lines[i]
  end
  drawn = { ctx = ctx, line = ctx.line, col = ctx.col, width = width }
  selected = selected and math.min(selected, #rows)
  set_lines(menu, lines)
  if show and not is_open(menu) then
    -- Wrapping the line while the menu is open would move the keyword away from it.
    local flags = vim.tbl_filter(function(flag) return vim.bo.formatoptions:find(flag, 1, true) end, WRAP_FLAGS)
    menu.restore = { buf = api.nvim_get_current_buf(), flags = table.concat(flags) }
    vim.opt_local.formatoptions:remove(flags)
    open_float(menu, { scrolloff = 2, wrap = false })
    menu.right = round.right()
    M.select(selected)
  end
  M.position()
end

function M.select(index)
  selected = index
  if not is_open(menu) then return end
  vim.wo[menu.win].cursorline = index ~= nil
  api.nvim_win_set_cursor(menu.win, { index or 1, 0 })
  redraw()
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

--- Highlight part of the docs buffer as `filetype`; a highlighter would colour all of it as one language.
local function highlight(filetype, first, last)
  local lang = vim.treesitter.language.get_lang(filetype)
  local ok, parser = pcall(vim.treesitter.get_parser, docs.buf, lang)
  if not lang or not ok or not parser then return end
  parser:parse({ first, last })
  parser:for_each_tree(function(tree, language)
    local query = vim.treesitter.query.get(language:lang(), "highlights")
    if not query then return end
    for capture, node, metadata in query:iter_captures(tree:root(), docs.buf, first, last) do
      local name = query.captures[capture]
      local range = vim.treesitter.get_range(node, docs.buf, metadata[capture])
      api.nvim_buf_set_extmark(docs.buf, ns, range[1], range[2], {
        end_line = range[4], end_col = range[5], strict = false,
        hl_group = name:sub(1, 1) ~= "_" and ("@%s.%s"):format(name, language:lang()) or nil,
        priority = tonumber(metadata.priority) or vim.hl.priorities.treesitter,
        conceal = metadata.conceal or (metadata[capture] and metadata[capture].conceal),
      })
    end
  end)
end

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
    -- Any other is air too; under a paragraph it would make a heading of it.
    local text, fences, fenced = {}, {}, false
    for _, line in ipairs(body) do
      local fence = line:find("^%s*```") ~= nil
      if fence then fenced = not fenced end
      if not fenced and (line == "---" or line == "***") then line = "" end
      if fenced or line ~= "" or text[#text] ~= "" then text[#text + 1] = line end
      if fence then fences[#fences + 1] = #text end
    end
    body = text
    local lines = vim.list_extend({}, detail)
    if #detail > 0 and #body > 0 then lines[#lines + 1] = "" end
    vim.list_extend(lines, body)
    set_lines(docs, lines)
    api.nvim_buf_clear_namespace(docs.buf, ns, 0, -1)
    if #detail > 0 then highlight(vim.bo.filetype, 0, #detail) end
    if #body > 0 then highlight("markdown", #lines - #body, #lines) end
    require("weld.lsp.baseline").paint(docs.buf)
    for _, row in ipairs(fences) do
      api.nvim_buf_set_extmark(docs.buf, ns, #lines - #body + row - 1, 0, { conceal_lines = "" })
    end
  end
  open_float(docs, { scrolloff = 0, wrap = true, linebreak = true, foldcolumn = "1" })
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
  redraw()
end

return M
