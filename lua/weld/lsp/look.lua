-- How the language tools look: every float opened through `vim.lsp.util`, diagnostics in the text, and the tones of
-- what weld and Neovim write between the code (hints, lenses, suggestions, labels, guides).
local api, fn = vim.api, vim.fn
local round = require("weld.round")
local M = {}

-- Tones -------------------------------------------------------------------------------------------

local STATES = { "Error", "Warn", "Info", "Hint", "Ok" }

local function tones()
  local c = round.colors()
  local groups = {
    LspInlayHint = { fg = c.faint },
    LspCodeLens = { fg = c.faint },
    LspCodeLensSeparator = { fg = c.faint },
    LspSignatureActiveParameter = { fg = c.accent, bold = true },
    ComplHint = { fg = c.faint },
    ComplHintMore = { fg = c.faint, italic = true },
    CopilotSuggestion = { fg = c.faint },
    CopilotAnnotation = { fg = c.faint, italic = true },
    SnippetTabstop = { bg = c.panel },
    SnippetTabstopActive = { bg = c.pill },
    WeldPreview = { fg = c.accent, bg = c.pill, bold = true }, -- a name being typed into its places
    FlashBackdrop = { fg = c.faint },
    FlashMatch = { fg = c.text, bg = c.pill },
    FlashCurrent = { fg = c.accent, bg = c.pill, bold = true },
    FlashLabel = { fg = c.bg, bg = c.accent, bold = true },
    SnacksIndent = { fg = round.mix(c.bg, c.text, 0.12) },
    SnacksIndentScope = { fg = round.mix(c.bg, c.text, 0.3) },
  }
  for _, name in ipairs({ "Text", "Read", "Write", "Target" }) do
    groups["LspReference" .. name] = { bg = round.mix(c.bg, c.text, 0.12) }
  end
  for _, state in ipairs(STATES) do
    local color = api.nvim_get_hl(0, { name = "Diagnostic" .. state, link = false }).fg or c.accent
    local tint = round.mix(c.panel, color, 0.18)
    groups["DiagnosticVirtualText" .. state] = { fg = round.mix(color, c.bg, 0.45) }
    groups["DiagnosticVirtualLines" .. state] = { fg = color }
    groups["DiagnosticSign" .. state] = { fg = color }
    groups["DiagnosticFloating" .. state] = { fg = color }
    groups["WeldState" .. state] = { fg = color, bg = tint }
    groups["WeldStateEdge" .. state] = { fg = tint }
  end
  for name, spec in pairs(groups) do
    api.nvim_set_hl(0, name, spec)
  end
end

-- Floats ------------------------------------------------------------------------------------------

--- Make the float `width` cells wide a rounded panel; `config` goes along in the same step.
local function dress(win, width, config)
  local frame, tone = round.border(width)
  frame.width = width
  -- the outline has no title nor footer; those of a filled panel would stay
  api.nvim_win_set_config(win, vim.tbl_extend("force", { title = "", footer = "" }, frame, config or {}))
  local groups = {
    ("NormalFloat:%s,Normal:%s,FoldColumn:%s,WinBar:%s,WinBarNC:%s"):format(tone, tone, tone, tone, tone),
    "FloatBorder:WeldOutline,RenderMarkdownCode:,RenderMarkdownCodeInline:",
    "RenderMarkdownDash:WeldFaint",
  }
  for level = 1, 6 do
    groups[#groups + 1] = ("RenderMarkdownH%dBg:"):format(level)
  end
  -- the state is told by the dot, the message is text
  for _, state in ipairs(STATES) do
    groups[#groups + 1] = ("DiagnosticFloating%s:%s"):format(state, tone)
  end
  api.nvim_set_option_value("winhighlight", table.concat(groups, ","), { scope = "local", win = win })
end

local open = vim.lsp.util.open_floating_preview

--- The original decides on size and side; the panel adds a column of air at each side of the text.
local function open_preview(contents, syntax, opts)
  opts = vim.tbl_extend("force", opts or {}, { border = "rounded" })
  local title = opts.title
  opts.title = nil
  local cursor = api.nvim_win_get_cursor(0)
  local at = fn.screenpos(0, cursor[1], cursor[2] + 1)
  local right = round.right()
  right = at.col > right and vim.o.columns or right
  opts.max_width = math.max(1, math.min(opts.max_width or 120, right - 4))

  local buf, win = open(contents, syntax, opts)
  local lines, removed = api.nvim_buf_get_lines(buf, 0, -1, false), 0
  vim.bo[buf].modifiable = true
  for row = #lines, 1, -1 do
    if lines[row]:find("^─") and not lines[row]:find("[^─]") then -- Neovim's rule between parts: air is enough
      local fence = (lines[row - 1] or ""):find("^%s*```") -- an empty row already
      api.nvim_buf_set_lines(buf, row - 1, row, false, fence and {} or { "" })
      removed = removed + (fence and 1 or 0)
    end
  end
  vim.bo[buf].modifiable = false
  if vim.bo[buf].filetype == "markdown" then -- the panel has its own air at the top and the bottom
    local last = api.nvim_buf_line_count(buf)
    for _, row in ipairs({ 1, last > 1 and last or nil }) do
      if api.nvim_buf_get_lines(buf, row - 1, row, false)[1]:find("^%s*```") then
        api.nvim_buf_set_extmark(buf, api.nvim_create_namespace("weld_lsp_look"), row - 1, 0, { conceal_lines = "" })
        removed = removed + 1
      end
    end
  end
  local config = api.nvim_win_get_config(win)
  if opts._update_win then
    dress(win, config.width, { height = math.max(1, config.height - removed) })
  elseif vim.w[win].weld_look then
    return buf, win -- it was already open and now has the focus
  else
    local width, extra = math.min(config.width + 2, right - 2), {}
    if (opts.relative or "cursor") == "cursor" and at.row > 0 then
      local above = config.anchor:sub(1, 1) == "S"
      extra = {
        relative = "editor",
        anchor = above and "SW" or "NW",
        row = above and at.row - 1 or at.row,
        col = math.max(0, math.min(at.col - 3, right - width - 2)), -- the text starts at the cursor
      }
    end
    extra.height = math.max(1, config.height - removed) + (title and 1 or 0)
    dress(win, width, extra)
    vim.w[win].weld_look = true
    vim.wo[win].foldcolumn = "1"
    vim.wo[win].spell = false
  end
  if title then
    title = type(title) == "table" and vim.iter(title):map(function(chunk) return chunk[1] end):join("") or title
    vim.wo[win].winbar = " %#WeldAccent#\u{25cf}%* %#Bold#" .. vim.trim(title):gsub("%%", "%%%%")
  end
  return buf, win
end

-- Diagnostics -------------------------------------------------------------------------------------

local severities = vim.diagnostic.severity

local function state_of(diagnostic)
  local name = severities[diagnostic.severity]
  return name:sub(1, 1) .. name:sub(2):lower()
end

--- For `vim.diagnostic.config`.
M.float = {
  header = "",
  source = "if_many",
  prefix = function(diagnostic)
    return "\u{25cf} ", "Diagnostic" .. state_of(diagnostic)
  end,
  suffix = function(diagnostic)
    return diagnostic.code and "  " .. diagnostic.code or "", "WeldMuted"
  end,
}

-- The cursor's line, once the cursor rests, tells its diagnostics in pills below it instead of at its end.
local ns = api.nvim_create_namespace("weld_diagnostic_pill")
local pill ---@type { buf: integer, row: integer, ends: { ns: integer, id: integer, opts: table }[] }?
local rested = false

--- `stale`: Neovim has written the text at the line ends again.
local function hide_pill(stale)
  local old = pill
  pill = nil
  if not old or not api.nvim_buf_is_valid(old.buf) then
    return
  end
  api.nvim_buf_clear_namespace(old.buf, ns, 0, -1)
  if stale or not vim.diagnostic.is_enabled({ bufnr = old.buf }) then
    return
  end
  for _, mark in ipairs(old.ends) do
    local at = api.nvim_buf_get_extmark_by_id(old.buf, mark.ns, mark.id, {})
    if at[1] then
      api.nvim_buf_set_extmark(old.buf, mark.ns, at[1], at[2], mark.opts)
    end
  end
end

--- Take the text at the end of the line away; what `hide_pill` needs to put it back.
local function empty_end(buf, row)
  local ends = {}
  for _, meta in pairs(vim.diagnostic.get_namespaces()) do
    local text_ns = meta.user_data.virt_text_ns
    for _, mark in ipairs(text_ns and api.nvim_buf_get_extmarks(buf, text_ns, { row, 0 }, { row, -1 }, { details = true }) or {}) do
      local opts = { id = mark[1], virt_text = mark[4].virt_text, virt_text_pos = mark[4].virt_text_pos, hl_mode = mark[4].hl_mode }
      ends[#ends + 1] = { ns = text_ns, id = mark[1], opts = opts }
      api.nvim_buf_set_extmark(buf, text_ns, row, mark[3], { id = mark[1] })
    end
  end
  return ends
end

local function show_pill()
  hide_pill()
  local buf, row = api.nvim_get_current_buf(), fn.line(".") - 1
  if api.nvim_get_mode().mode ~= "n" or fn.foldclosed(row + 1) ~= -1 or not vim.diagnostic.is_enabled({ bufnr = buf }) then
    return
  end
  local found = vim.tbl_filter(function(diagnostic)
    return diagnostic.lnum == row
  end, vim.diagnostic.get(buf, { lnum = row }))
  -- Neovim does not scroll for virtual lines: without room below, the text stays at the end of the line.
  local used = #found > 0 and api.nvim_win_text_height(0, { start_row = fn.line("w0") - 1, end_row = row }).all
  local room = used and fn.winheight(0) - used or 0
  if room <= 0 then
    return
  end
  table.sort(found, function(a, b)
    return a.severity < b.severity
  end)
  local told = {}
  found = vim.tbl_filter(function(diagnostic) -- a server and a linter often say the same
    local new = not told[diagnostic.message]
    told[diagnostic.message] = true
    return new
  end, found)
  local view, info = fn.winsaveview(), fn.getwininfo(api.nvim_get_current_win())[1]
  local indent = math.max(0, fn.indent(row + 1) - view.leftcol - 2) -- the text starts where the code does
  local lines = {}
  for i = 1, math.min(#found, room) do
    local diagnostic, state = found[i], state_of(found[i])
    local text, code = vim.trim(diagnostic.message):gsub("%s*\n%s*", " "), diagnostic.code and "  " .. diagnostic.code or ""
    local width = info.width - info.textoff - indent - 4 - fn.strdisplaywidth(code)
    if fn.strdisplaywidth(text) > width then
      text = fn.strcharpart(text, 0, math.max(1, width - 1)) .. "…"
    end
    local tone = "WeldState" .. state
    lines[i] = {
      { (" "):rep(indent) },
      { round.LEFT, "WeldStateEdge" .. state },
      { " " .. text, tone },
      { code, { tone, "WeldMuted" } },
      { " ", tone },
      { round.RIGHT, "WeldStateEdge" .. state },
    }
  end
  api.nvim_buf_set_extmark(buf, ns, row, 0, { virt_lines = lines })
  -- with fewer pills than diagnostics the end of the line still tells how many there are
  pill = { buf = buf, row = row, ends = #lines == #found and empty_end(buf, row) or {} }
end

function M.setup()
  tones()
  vim.lsp.util.open_floating_preview = open_preview
  local group = api.nvim_create_augroup("WeldLspLook", { clear = true })
  local function on(event, callback, pattern)
    api.nvim_create_autocmd(event, { group = group, pattern = pattern, callback = callback })
  end
  on("ColorScheme", tones)
  on("User", function()
    for _, win in ipairs(api.nvim_list_wins()) do
      if vim.w[win].weld_look then
        dress(win, api.nvim_win_get_width(win))
      end
    end
  end, "WeldRound")
  on("CursorHold", function()
    rested = true
    show_pill()
  end)
  on("CursorMoved", function(ev)
    if not pill or pill.buf ~= ev.buf or pill.row ~= fn.line(".") - 1 then
      rested = false
      hide_pill()
    end
  end)
  on({ "InsertEnter", "WinLeave", "BufLeave", "TextChanged" }, function()
    rested = false
    hide_pill()
  end)
  on("DiagnosticChanged", function(ev)
    if pill and pill.buf == ev.buf then
      hide_pill(true)
    end
    if rested and ev.buf == api.nvim_get_current_buf() then
      show_pill()
    end
  end)
end

return M
