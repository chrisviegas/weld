-- Derived from neogit (MIT, NeogitOrg)
-- Highlight groups, computed from the colorscheme.
local M = {}

local function color(name, attr)
  local hl = vim.api.nvim_get_hl(0, { name = name, link = false })
  if hl.reverse then
    attr = attr == "fg" and "bg" or "fg"
  end
  return hl[attr] and ("#%06x"):format(hl[attr])
end

local function rgb(hex)
  local n = tonumber(hex:sub(2), 16)
  return { bit.rshift(n, 16) / 255, bit.band(bit.rshift(n, 8), 255) / 255, bit.band(n, 255) / 255 }
end

local function css(c)
  return ("#%02x%02x%02x"):format(unpack(vim.tbl_map(function(v)
    return bit.tobit(v * 255) -- rounds halves to even, as neogit does
  end, c)))
end

--- Towards white (f > 0) or black, then with another HSV saturation.
local function shade(hex, f, saturation)
  local c = vim.tbl_map(function(v)
    return v + ((f < 0 and 0 or 1) - v) * math.abs(f)
  end, rgb(hex))
  local max, min = math.max(unpack(c)), math.min(unpack(c))
  if saturation and max == min then
    c = { max, max * (1 - saturation), max * (1 - saturation) } -- no hue counts as red
  elseif saturation then
    c = vim.tbl_map(function(v)
      return max - (max - v) / (max - min) * max * saturation
    end, c)
  end
  return css(c)
end

local function palette()
  local dark = vim.o.background == "dark"
  local s = dark and 1 or -1
  local bg = color("Normal", "bg") or (dark and "#22252a" or "#eeeeee")
  local p = {
    white = dark and "#fcfcfc" or "#22252a",
    red = color("ErrorMsg", "fg") or "#e06c75",
    orange = color("SpecialChar", "fg") or "#ffcb6b",
    yellow = color("PreProc", "fg") or "#ffe082",
    green = color("String", "fg") or "#c3e88d",
    cyan = color("Operator", "fg") or "#89ddff",
    blue = color("Macro", "fg") or "#82aaff",
    purple = color("Include", "fg") or "#c792ea",
    bg0 = bg,
    bg1 = shade(bg, s * 0.019),
    bg2 = shade(bg, s * 0.065),
    bg3 = shade(bg, s * 0.11),
    grey = shade(bg, s * 0.4),
  }
  for name, f in pairs({ red = 0.18, orange = 0.17, yellow = 0.17, green = 0.18, cyan = 0.18, blue = 0.18, purple = 0.18 }) do
    p["bg_" .. name] = shade(p[name], -s * f)
  end
  p.md_purple = shade(p.purple, 0.18)
  p.line_red = color("DiffDelete", "bg") or shade(p.red, -s * 0.6, 0.4)
  p.line_green = color("DiffAdd", "bg") or shade(p.green, -s * 0.72, 0.2)
  p.inline_green = shade(p.green, -s * 0.2, 0.65)
  p.inline_red = shade(p.red, s * 0.3, 0.65)
  return p
end

local modes = {
  M = "Modified", A = "Added", N = "NewFile", D = "Deleted", C = "Copied", U = "Updated", R = "Renamed", T = "Updated",
  DD = "Unmerged", UU = "Unmerged", AA = "Unmerged", DU = "Unmerged", UD = "Unmerged", AU = "Unmerged", UA = "Unmerged",
}

--- The group of a file's mode in the status buffer.
function M.change(mode)
  return modes[mode] and "NeogitChange" .. modes[mode] or nil
end

function M.setup()
  local p = palette()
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
    NeogitSubtleText = { link = "Comment" },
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
    NeogitCursorLine = { link = "CursorLine" },
    NeogitCursorLineNr = { link = "CursorLineNr" },
    NeogitHunkMergeHeader = { fg = p.bg2, bg = p.grey, bold = true },
    NeogitHunkMergeHeaderHighlight = { fg = p.bg0, bg = p.bg_cyan, bold = true },
    NeogitHunkMergeHeaderCursor = { fg = p.bg0, bg = p.bg_cyan, bold = true },
    NeogitHunkHeader = { fg = p.bg0, bg = p.grey, bold = true },
    NeogitHunkHeaderHighlight = { fg = p.bg0, bg = p.md_purple, bold = true },
    NeogitHunkHeaderCursor = { fg = p.bg0, bg = p.md_purple, bold = true },
    NeogitDiffContext = { bg = p.bg1 },
    NeogitDiffContextHighlight = { bg = p.bg2 },
    NeogitDiffContextCursor = { bg = p.bg1 },
    NeogitDiffAdditions = { fg = p.bg_green },
    NeogitDiffAdd = { bg = p.line_green, fg = p.bg_green },
    NeogitDiffAddHighlight = { bg = p.line_green, fg = p.green },
    NeogitDiffAddCursor = { bg = p.bg1, fg = p.green },
    NeogitDiffDeletions = { fg = p.bg_red },
    NeogitDiffDelete = { bg = p.line_red, fg = p.bg_red },
    NeogitDiffDeleteHighlight = { bg = p.line_red, fg = p.red },
    NeogitDiffDeleteCursor = { bg = p.bg1, fg = p.red },
    NeogitDiffAddInline = { bg = p.inline_green, fg = p.line_green, bold = true },
    NeogitDiffDeleteInline = { bg = p.inline_red, fg = p.bg0, bold = true },
    NeogitPopupSectionTitle = { link = "Function" },
    NeogitPopupBranchName = { link = "String" },
    NeogitPopupBold = { bold = true },
    NeogitPopupSwitchKey = { fg = p.purple },
    NeogitPopupSwitchEnabled = { link = "SpecialChar" },
    NeogitPopupSwitchDisabled = { link = "NeogitSubtleText" },
    NeogitPopupOptionKey = { fg = p.purple },
    NeogitPopupOptionEnabled = { link = "SpecialChar" },
    NeogitPopupOptionDisabled = { link = "NeogitSubtleText" },
    NeogitPopupConfigKey = { fg = p.purple },
    NeogitPopupConfigEnabled = { link = "SpecialChar" },
    NeogitPopupConfigDisabled = { link = "NeogitSubtleText" },
    NeogitPopupActionKey = { fg = p.purple },
    NeogitPopupActionDisabled = { link = "NeogitSubtleText" },
    NeogitFilePath = { fg = p.blue, italic = true },
    NeogitCommitViewHeader = { bg = p.bg_cyan, fg = p.bg0 },
    NeogitCommitViewDescription = { link = "String" },
    NeogitDiffHeader = { bg = p.bg3, fg = p.blue, bold = true },
    NeogitDiffHeaderHighlight = { bg = p.bg3, fg = p.orange, bold = true },
    NeogitCommandText = { link = "NeogitSubtleText" },
    NeogitCommandTime = { link = "NeogitSubtleText" },
    NeogitCommandCodeNormal = { link = "String" },
    NeogitCommandCodeError = { link = "Error" },
    NeogitBranch = { fg = p.blue, bold = true },
    NeogitBranchHead = { fg = p.blue, bold = true, underline = true },
    NeogitRemote = { fg = p.green, bold = true },
    NeogitUnmergedInto = { fg = p.bg_purple, bold = true },
    NeogitUnpushedTo = { fg = p.bg_purple, bold = true },
    NeogitUnpulledFrom = { fg = p.bg_purple, bold = true },
    NeogitStatusHEAD = {},
    NeogitObjectId = { link = "NeogitSubtleText" },
    NeogitStash = { link = "NeogitSubtleText" },
    NeogitRebaseDone = { link = "NeogitSubtleText" },
    NeogitFold = { fg = "None", bg = "None" },
    NeogitFoldColumn = { fg = "None", bg = "None" },
    NeogitWinSeparator = { link = "WinSeparator" },
    NeogitChangeModified = { fg = p.bg_blue, bold = true, italic = true },
    NeogitChangeAdded = { fg = p.bg_green, bold = true, italic = true },
    NeogitChangeDeleted = { fg = p.bg_red, bold = true, italic = true },
    NeogitChangeRenamed = { fg = p.bg_purple, bold = true, italic = true },
    NeogitChangeUpdated = { fg = p.bg_orange, bold = true, italic = true },
    NeogitChangeCopied = { fg = p.bg_cyan, bold = true, italic = true },
    NeogitChangeUnmerged = { fg = p.bg_yellow, bold = true, italic = true },
    NeogitChangeNewFile = { fg = p.bg_green, bold = true, italic = true },
    NeogitSectionHeader = { fg = p.bg_purple, bold = true },
    NeogitSectionHeaderCount = {},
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
    NeogitTagName = { fg = p.yellow },
    NeogitTagDistance = { fg = p.cyan },
    NeogitFloatHeader = { bg = p.bg0, bold = true },
    NeogitFloatHeaderHighlight = { bg = p.bg2, fg = p.cyan, bold = true },
    NeogitActiveItem = { bg = p.bg_orange, fg = p.bg0, bold = true },
  }
  for name, hl in pairs(groups) do
    hl.default = true
    vim.api.nvim_set_hl(0, name, hl)
  end
end

return M
