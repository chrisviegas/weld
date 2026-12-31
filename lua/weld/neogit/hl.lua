-- Derived from neogit (MIT, NeogitOrg)
-- Highlight groups, computed from the colorscheme.
local M = {}

local round = require("weld.round")
require("weld.git.look") -- the groups of the git states

local function color(name, attr)
  local hl = vim.api.nvim_get_hl(0, { name = name, link = false })
  if hl.reverse then
    attr = attr == "fg" and "bg" or "fg"
  end
  return hl[attr] and ("#%06x"):format(hl[attr])
end

local function palette()
  local tones = round.colors()
  local text = ("#%06x"):format(tones.text)
  return {
    white = text,
    red = color("DiagnosticError", "fg") or text,
    orange = color("SpecialChar", "fg") or text,
    yellow = color("PreProc", "fg") or text,
    green = color("String", "fg") or text,
    cyan = color("Operator", "fg") or text,
    blue = color("Macro", "fg") or text,
    purple = color("Include", "fg") or text,
    grey = ("#%06x"):format(tones.faint),
  }
end

--- A diff group of the colorscheme, a little closer to the text on the row under the cursor.
local function on_cursor(name)
  local tones = round.colors()
  local hl = vim.api.nvim_get_hl(0, { name = name, link = false })
  if hl.reverse or not hl.bg then
    return { link = name }
  end
  hl.bg = round.mix(hl.bg, tones.text, 0.15)
  return hl
end

--- The group of a file's mode in the status buffer: AA, DD and those with U are conflicts.
function M.change(mode)
  if #mode > 1 then
    return "WeldGitConflict"
  end
  return require("weld.git.look").status(mode == "U" and "M" or mode)
end

function M.setup()
  local p, tones = palette(), round.colors()
  local groups = {
    NeogitGraphAuthor = { fg = p.orange },
    NeogitGraphRed = { fg = p.red },
    NeogitGraphWhite = { fg = p.white },
    NeogitGraphYellow = { fg = p.yellow },
    NeogitGraphGreen = { fg = p.green },
    NeogitGraphCyan = { fg = p.cyan },
    NeogitGraphBlue = { fg = p.blue },
    NeogitGraphPurple = { fg = p.purple },
    NeogitGraphGray = { fg = p.grey },
    NeogitGraphOrange = { fg = p.orange },
    NeogitGraphBoldOrange = { fg = p.orange, bold = true },
    NeogitGraphBoldRed = { fg = p.red, bold = true },
    NeogitGraphBoldWhite = { fg = p.white, bold = true },
    NeogitGraphBoldYellow = { fg = p.yellow, bold = true },
    NeogitGraphBoldGreen = { fg = p.green, bold = true },
    NeogitGraphBoldCyan = { fg = p.cyan, bold = true },
    NeogitGraphBoldBlue = { fg = p.blue, bold = true },
    NeogitGraphBoldPurple = { fg = p.purple, bold = true },
    NeogitGraphBoldGray = { fg = p.grey, bold = true },
    NeogitSubtleText = { link = "WeldFaint" },
    NeogitSignatureGood = { link = "NeogitGraphGreen" },
    NeogitSignatureBad = { link = "NeogitGraphBoldRed" },
    NeogitSignatureMissing = { link = "NeogitGraphPurple" },
    NeogitSignatureNone = { link = "NeogitSubtleText" },
    NeogitSignatureGoodUnknown = { link = "NeogitGraphBlue" },
    NeogitSignatureGoodExpired = { link = "NeogitGraphOrange" },
    NeogitSignatureGoodExpiredKey = { link = "NeogitGraphYellow" },
    NeogitSignatureGoodRevokedKey = { link = "NeogitGraphRed" },
    NeogitNormal = { link = "Normal" },
    NeogitNormalFloat = { link = "NeogitNormal" },
    NeogitFloatBorder = { link = "NeogitNormalFloat" },
    NeogitSignColumn = { fg = "None", bg = "None" },
    NeogitCursorLine = { link = "WeldGitRow" },
    NeogitCursorLineNr = { link = "CursorLineNr" },
    NeogitHunkMergeHeader = { link = "WeldGitConflict" },
    NeogitHunkMergeHeaderHighlight = { link = "WeldGitConflict" },
    NeogitHunkMergeHeaderCursor = { link = "WeldGitConflict" },
    NeogitHunkHeader = { link = "WeldFaint" },
    NeogitHunkHeaderHighlight = { link = "WeldAccent" },
    NeogitHunkHeaderCursor = { fg = tones.accent, bg = tones.panel },
    NeogitDiffContext = {},
    NeogitDiffContextHighlight = {},
    NeogitDiffContextCursor = { link = "WeldGitRow" },
    NeogitDiffAdditions = { link = "WeldGitAdded" },
    NeogitDiffAdd = { link = "DiffAdd" },
    NeogitDiffAddHighlight = { link = "DiffAdd" },
    NeogitDiffAddCursor = on_cursor("DiffAdd"),
    NeogitDiffDeletions = { link = "WeldGitDeleted" },
    NeogitDiffDelete = { link = "DiffDelete" },
    NeogitDiffDeleteHighlight = { link = "DiffDelete" },
    NeogitDiffDeleteCursor = on_cursor("DiffDelete"),
    NeogitDiffAddInline = { bold = true, underline = true },
    NeogitDiffDeleteInline = { bold = true, underline = true },
    NeogitPopupSectionTitle = { link = "WeldGitTitle" },
    NeogitPopupBranchName = { bold = true },
    NeogitPopupBold = { bold = true },
    NeogitPopupSwitchKey = { link = "WeldAccent" },
    NeogitPopupSwitchEnabled = { link = "WeldGitOpen" },
    NeogitPopupSwitchDisabled = { link = "NeogitSubtleText" },
    NeogitPopupOptionKey = { link = "WeldAccent" },
    NeogitPopupOptionEnabled = { link = "WeldGitOpen" },
    NeogitPopupOptionDisabled = { link = "NeogitSubtleText" },
    NeogitPopupConfigKey = { link = "WeldAccent" },
    NeogitPopupConfigEnabled = { link = "WeldGitOpen" },
    NeogitPopupConfigDisabled = { link = "NeogitSubtleText" },
    NeogitPopupActionKey = { link = "WeldAccent" },
    NeogitPopupActionDisabled = { link = "NeogitSubtleText" },
    NeogitFilePath = { fg = tones.text },
    NeogitCommitViewHeader = { link = "WeldGitTitle" },
    NeogitCommitViewDescription = { fg = tones.text },
    NeogitDiffHeader = { link = "WeldGitTitle" },
    NeogitDiffHeaderCursor = { fg = tones.accent, bg = tones.panel, bold = true },
    NeogitDiffHeaderHighlight = { link = "WeldGitOpen" },
    NeogitCommandText = { link = "NeogitSubtleText" },
    NeogitCommandTime = { link = "NeogitSubtleText" },
    NeogitCommandCodeNormal = { link = "WeldFaint" },
    NeogitCommandCodeError = { link = "WeldGitDeleted" },
    NeogitBranch = { link = "WeldAccent" },
    NeogitBranchHead = { link = "WeldGitOpen" },
    NeogitRemote = { link = "WeldGitTitle" },
    NeogitUnmergedInto = { link = "NeogitSectionHeader" },
    NeogitUnpushedTo = { link = "NeogitSectionHeader" },
    NeogitUnpulledFrom = { link = "NeogitSectionHeader" },
    NeogitStatusHEAD = { link = "WeldMuted" },
    NeogitObjectId = { link = "NeogitSubtleText" },
    NeogitStash = { link = "NeogitSubtleText" },
    NeogitRebaseDone = { link = "NeogitSubtleText" },
    NeogitFold = { fg = "None", bg = "None" },
    NeogitFoldColumn = { fg = "None", bg = "None" },
    NeogitWinSeparator = { link = "WinSeparator" },
    NeogitSectionHeader = { link = "WeldGitTitle" },
    NeogitSectionHeaderCount = { link = "WeldFaint" },
    NeogitUntrackedfiles = { link = "NeogitSectionHeader" },
    NeogitUnstagedchanges = { link = "NeogitSectionHeader" },
    NeogitUnmergedchanges = { link = "NeogitSectionHeader" },
    NeogitUnpulledchanges = { link = "NeogitSectionHeader" },
    NeogitUnpushedchanges = { link = "NeogitSectionHeader" },
    NeogitRecentcommits = { link = "NeogitSectionHeader" },
    NeogitStagedchanges = { link = "NeogitSectionHeader" },
    NeogitStashes = { link = "NeogitSectionHeader" },
    NeogitMerging = { link = "NeogitSectionHeader" },
    NeogitBisecting = { link = "NeogitSectionHeader" },
    NeogitRebasing = { link = "NeogitSectionHeader" },
    NeogitPicking = { link = "NeogitSectionHeader" },
    NeogitReverting = { link = "NeogitSectionHeader" },
    NeogitTagName = { link = "WeldMuted" },
    NeogitTagDistance = { link = "WeldFaint" },
    NeogitFloatHeader = { link = "WeldGitTitle" },
    NeogitFloatHeaderHighlight = { link = "WeldAccent" },
    NeogitActiveItem = { link = "WeldGitOpen" },
  }
  for name, hl in pairs(groups) do
    vim.api.nvim_set_hl(0, name, hl)
  end
end

return M
