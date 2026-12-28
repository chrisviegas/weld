-- How the language tools look: every float opened through `vim.lsp.util`, diagnostic floats, and the tones of
-- what weld and Neovim write between the code (hints, lenses, suggestions, labels, guides).
local api, fn = vim.api, vim.fn
local round = require("weld.round")
local baseline = require("weld.lsp.baseline")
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
    groups["DiagnosticVirtualText" .. state] = { fg = round.mix(color, c.bg, 0.45) }
    groups["DiagnosticVirtualLines" .. state] = { fg = color }
    groups["DiagnosticSign" .. state] = { fg = color }
    groups["DiagnosticFloating" .. state] = { fg = color }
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

  if syntax == "markdown" then
    contents = baseline.replace(contents)
  end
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
  if vim.bo[buf].filetype == "markdown" then
    baseline.paint(buf)
    -- the panel has its own air at the top and the bottom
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
    local width, extra, room = math.min(config.width + 2, right - 2), {}, nil
    if (opts.relative or "cursor") == "cursor" and at.row > 0 then
      local above = config.anchor:sub(1, 1) == "S"
      extra = {
        relative = "editor",
        anchor = above and "SW" or "NW",
        row = above and at.row - 1 or at.row,
        col = math.max(0, math.min(at.col - 3, right - width - 2)), -- the text starts at the cursor
      }
      room = (above and at.row - 1 or vim.o.lines - vim.o.cmdheight - at.row) - 2
    end
    extra.height = math.max(1, config.height - removed) + (title and 1 or 0)
    dress(win, width, extra)
    vim.w[win].weld_look = true
    vim.wo[win].foldcolumn = "1"
    vim.wo[win].spell = false
    vim.wo[win].scrolloff = 0
    vim.wo[win].concealcursor = "nvic"
    -- the original counts rows cut at any character, and lines break between words
    local rows = api.nvim_win_text_height(win, {}).all + (title and 1 or 0)
    rows = math.min(rows, room or 0, opts.max_height or rows)
    if rows > extra.height then
      api.nvim_win_set_height(win, rows)
    end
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

local settling = false

--- Keep the last line of an LSP float at the bottom, with no empty rows below it.
function M.settle(win)
  if settling or not (api.nvim_win_is_valid(win) and vim.w[win].weld_look) then
    return
  end
  settling = true
  pcall(api.nvim_win_call, win, function()
    local view = fn.winsaveview()
    if view.topline <= 1 and view.skipcol == 0 then
      return
    end
    local height = api.nvim_win_get_height(win)
    local start_row, last_row = view.topline - 1, api.nvim_buf_line_count(0) - 1
    while
      start_row < last_row
      and api.nvim_win_text_height(win, { start_row = start_row, end_row = start_row }).all == 0
    do
      start_row = start_row + 1
    end
    local below = api.nvim_win_text_height(win, { start_row = start_row, start_vcol = view.skipcol }).all
    if below < height then
      vim.cmd("normal! " .. (height - below) .. "\25")
      api.nvim__redraw({ win = win, valid = false })
    end
  end)
  settling = false
end

function M.setup()
  tones()
  vim.lsp.util.open_floating_preview = open_preview
  local group = api.nvim_create_augroup("WeldLspLook", { clear = true })
  local function on(event, callback, pattern)
    api.nvim_create_autocmd(event, { group = group, pattern = pattern, callback = callback })
  end
  on("ColorScheme", tones)
  on("WinScrolled", function()
    for key in pairs(vim.v.event) do
      local win = tonumber(key)
      if win and api.nvim_win_is_valid(win) and vim.w[win].weld_look then
        M.settle(win)
      end
    end
  end)
  on("CursorMoved", function()
    local win = api.nvim_get_current_win()
    if vim.w[win].weld_look then
      M.settle(win)
    end
  end)
  on("User", function()
    for _, win in ipairs(api.nvim_list_wins()) do
      if vim.w[win].weld_look then
        dress(win, api.nvim_win_get_width(win))
        baseline.paint(api.nvim_win_get_buf(win))
      end
    end
  end, "WeldRound")
end

return M
