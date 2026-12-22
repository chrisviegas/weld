-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/config/{defaults,highlights,layouts}.lua
local U = require("weld.picker.util")

local M = {}

-- stylua: ignore
M.icons = {
  files = {
    enabled = true, -- show file icons
    dir = "󰉋 ",
    dir_open = "󰝰 ",
    file = "󰈔 "
  },
  keymaps = {
    nowait = "󰓅 "
  },
  tree = {
    vertical = "│ ",
    middle   = "├╴",
    last     = "└╴",
  },
  undo = {
    saved   = " ",
  },
  ui = {
    live        = "󰐰 ",
    hidden      = "h",
    ignored     = "i",
    follow      = "f",
    selected    = "● ",
    unselected  = "○ ",
    -- selected = " ",
  },
  git = {
    enabled   = true, -- show git icons
    commit    = "󰜘 ", -- used by git log
    staged    = "●", -- staged changes. always overrides the type icons
    added     = "",
    deleted   = "",
    ignored   = " ",
    modified  = "○",
    renamed   = "",
    unmerged  = " ",
    untracked = "?",
  },
  diagnostics = {
    Error = " ",
    Warn  = " ",
    Hint  = " ",
    Info  = " ",
  },
  kinds = {
    Array         = " ",
    Boolean       = "󰨙 ",
    Class         = " ",
    Color         = " ",
    Control       = " ",
    Collapsed     = " ",
    Constant      = "󰏿 ",
    Constructor   = " ",
    Copilot       = " ",
    Enum          = " ",
    EnumMember    = " ",
    Event         = " ",
    Field         = " ",
    File          = " ",
    Folder        = " ",
    Function      = "󰊕 ",
    Interface     = " ",
    Key           = " ",
    Keyword       = " ",
    Method        = "󰊕 ",
    Module        = " ",
    Namespace     = "󰦮 ",
    Null          = " ",
    Number        = "󰎠 ",
    Object        = " ",
    Operator      = " ",
    Package       = " ",
    Property      = " ",
    Reference     = " ",
    Snippet       = "󱄽 ",
    String        = " ",
    Struct        = "󰆼 ",
    Text          = " ",
    TypeParameter = " ",
    Unit          = " ",
    Unknown        = " ",
    Value         = " ",
    Variable      = "󰀫 ",
  },
}

M.keys = {
  input = {
    ["/"] = "toggle_focus",
    ["s"] = "flash",
    ["<a-s>"] = { "flash", mode = { "n", "i" } },
    ["<a-c>"] = { "toggle_cwd", mode = { "n", "i" } },
    ["<a-t>"] = { "trouble_open", mode = { "n", "i" } },
    ["<C-Down>"] = { "history_forward", mode = { "i", "n" } },
    ["<C-Up>"] = { "history_back", mode = { "i", "n" } },
    ["<C-c>"] = { "cancel", mode = "i" },
    ["<C-w>"] = { "<c-s-w>", mode = { "i" }, expr = true, desc = "delete word" },
    ["<CR>"] = { "confirm", mode = { "n", "i" } },
    ["<Down>"] = { "list_down", mode = { "i", "n" } },
    ["<Esc>"] = "cancel",
    ["<S-CR>"] = { { "pick_win", "jump" }, mode = { "n", "i" } },
    ["<S-Tab>"] = { "select_and_prev", mode = { "i", "n" } },
    ["<Tab>"] = { "select_and_next", mode = { "i", "n" } },
    ["<Up>"] = { "list_up", mode = { "i", "n" } },
    ["<a-d>"] = { "inspect", mode = { "n", "i" } },
    ["<a-f>"] = { "toggle_follow", mode = { "i", "n" } },
    ["<a-h>"] = { "toggle_hidden", mode = { "i", "n" } },
    ["<a-i>"] = { "toggle_ignored", mode = { "i", "n" } },
    ["<a-r>"] = { "toggle_regex", mode = { "i", "n" } },
    ["<a-m>"] = { "toggle_maximize", mode = { "i", "n" } },
    ["<a-p>"] = { "toggle_preview", mode = { "i", "n" } },
    ["<a-w>"] = { "cycle_win", mode = { "i", "n" } },
    ["<c-a>"] = { "select_all", mode = { "n", "i" } },
    ["<c-b>"] = { "preview_scroll_up", mode = { "i", "n" } },
    ["<c-d>"] = { "list_scroll_down", mode = { "i", "n" } },
    ["<c-f>"] = { "preview_scroll_down", mode = { "i", "n" } },
    ["<c-g>"] = { "toggle_live", mode = { "i", "n" } },
    ["<c-j>"] = { "list_down", mode = { "i", "n" } },
    ["<c-k>"] = { "list_up", mode = { "i", "n" } },
    ["<c-n>"] = { "list_down", mode = { "i", "n" } },
    ["<c-p>"] = { "list_up", mode = { "i", "n" } },
    ["<c-q>"] = { "qflist", mode = { "i", "n" } },
    ["<c-s>"] = { "edit_split", mode = { "i", "n" } },
    ["<c-t>"] = { "tab", mode = { "n", "i" } },
    ["<c-u>"] = { "list_scroll_up", mode = { "i", "n" } },
    ["<c-v>"] = { "edit_vsplit", mode = { "i", "n" } },
    ["<c-r>#"] = { "insert_alt", mode = "i" },
    ["<c-r>%"] = { "insert_filename", mode = "i" },
    ["<c-r><c-a>"] = { "insert_cWORD", mode = "i" },
    ["<c-r><c-f>"] = { "insert_file", mode = "i" },
    ["<c-r><c-l>"] = { "insert_line", mode = "i" },
    ["<c-r><c-p>"] = { "insert_file_full", mode = "i" },
    ["<c-r><c-w>"] = { "insert_cword", mode = "i" },
    ["<c-w>H"] = "layout_left",
    ["<c-w>J"] = "layout_bottom",
    ["<c-w>K"] = "layout_top",
    ["<c-w>L"] = "layout_right",
    ["?"] = "toggle_help_input",
    ["G"] = "list_bottom",
    ["gg"] = "list_top",
    ["j"] = "list_down",
    ["k"] = "list_up",
    ["q"] = "cancel",
  },
  list = {
    ["/"] = "toggle_focus",
    ["<2-LeftMouse>"] = "confirm",
    ["<CR>"] = "confirm",
    ["<Down>"] = "list_down",
    ["<Esc>"] = "cancel",
    ["<S-CR>"] = { { "pick_win", "jump" } },
    ["<S-Tab>"] = { "select_and_prev", mode = { "n", "x" } },
    ["<Tab>"] = { "select_and_next", mode = { "n", "x" } },
    ["<Up>"] = "list_up",
    ["<a-d>"] = "inspect",
    ["<a-f>"] = "toggle_follow",
    ["<a-h>"] = "toggle_hidden",
    ["<a-i>"] = "toggle_ignored",
    ["<a-m>"] = "toggle_maximize",
    ["<a-p>"] = "toggle_preview",
    ["<a-w>"] = "cycle_win",
    ["<c-a>"] = "select_all",
    ["<c-b>"] = "preview_scroll_up",
    ["<c-d>"] = "list_scroll_down",
    ["<c-f>"] = "preview_scroll_down",
    ["<c-j>"] = "list_down",
    ["<c-k>"] = "list_up",
    ["<c-n>"] = "list_down",
    ["<c-p>"] = "list_up",
    ["<c-q>"] = "qflist",
    ["<c-g>"] = "print_path",
    ["<c-s>"] = "edit_split",
    ["<c-t>"] = "tab",
    ["<c-u>"] = "list_scroll_up",
    ["<c-v>"] = "edit_vsplit",
    ["<c-w>H"] = "layout_left",
    ["<c-w>J"] = "layout_bottom",
    ["<c-w>K"] = "layout_top",
    ["<c-w>L"] = "layout_right",
    ["?"] = "toggle_help_list",
    ["G"] = "list_bottom",
    ["gg"] = "list_top",
    ["i"] = "focus_input",
    ["j"] = "list_down",
    ["k"] = "list_up",
    ["q"] = "cancel",
    ["zb"] = "list_scroll_bottom",
    ["zt"] = "list_scroll_top",
    ["zz"] = "list_scroll_center",
  },
  preview = {
    ["<Esc>"] = "cancel",
    ["q"] = "cancel",
    ["i"] = "focus_input",
    ["<a-w>"] = "cycle_win",
  },
}

local highlights = {
  Match = "Special",
  Search = "Search",
  Prompt = "Special",
  InputSearch = "@keyword",
  Special = "Special",
  Label = "WeldPickerSpecial",
  Totals = "NonText",
  File = "", -- basename of a file path
  Link = "Comment",
  LinkBroken = "DiagnosticError",
  Directory = "Directory", -- basename of a directory path
  PathIgnored = "NonText", -- any ignored file or directory
  PathHidden = "NonText", -- any hidden file or directory
  Dir = "NonText", -- dirname of a path
  Toggle = "DiagnosticVirtualTextInfo",
  Dimmed = "Conceal",
  Row = "String",
  Col = "LineNr",
  Comment = "Comment",
  Desc = "Comment",
  Delim = "Delimiter",
  Spinner = "Special",
  Selected = "Number",
  Cmd = "Function",
  CmdBuiltin = "@constructor",
  Unselected = "NonText",
  Idx = "Number",
  Bold = "Bold",
  Tree = "LineNr",
  Italic = "Italic",
  Code = "@markup.raw.markdown_inline",
  AuPattern = "String",
  AuEvent = "Constant",
  AuGroup = "Type",
  DiagnosticCode = "Special",
  DiagnosticSource = "Comment",
  Register = "Number",
  KeymapMode = "Number",
  KeymapLhs = "Special",
  KeymapNowait = "@variable.builtin",
  BufNr = "Number",
  BufFlags = "NonText",
  BufType = "Function",
  FileType = "DiagnosticHint",
  KeymapRhs = "NonText",
  Time = "Special",
  UndoAdded = "Added",
  UndoRemoved = "Removed",
  UndoCurrent = "@variable.builtin",
  UndoSaved = "Special",
  GitCommit = "@variable.builtin",
  GitBreaking = "Error",
  GitDetached = "DiagnosticWarn",
  GitBranch = "Title",
  GitBranchCurrent = "Number",
  GitDate = "Special",
  GitIssue = "Number",
  GitAuthor = "Constant",
  GitType = "Title", -- conventional commit type
  GitScope = "Italic", -- conventional commit scope
  GitStatus = "Special",
  GitStatusAdded = "Added",
  GitStatusModified = "DiagnosticWarn",
  GitStatusDeleted = "Removed",
  GitStatusRenamed = "WeldPickerGitStatus",
  GitStatusCopied = "WeldPickerGitStatus",
  GitStatusUntracked = "NonText",
  GitStatusIgnored = "NonText",
  GitStatusUnmerged = "DiagnosticError",
  GitStatusStaged = "DiagnosticHint",
  ManSection = "Number",
  PickWin = "Search",
  PickWinCurrent = "CurSearch",
  ManPage = "Special",
  -- Icons
  Icon = "Special",
  IconSource = "@constant",
  IconName = "@keyword",
  IconCategory = "@module",
  -- LSP Symbol Kinds
  IconArray = "@punctuation.bracket",
  IconBoolean = "@boolean",
  IconClass = "@type",
  IconConstant = "@constant",
  IconConstructor = "@constructor",
  IconEnum = "@lsp.type.enum",
  IconEnumMember = "@lsp.type.enumMember",
  IconEvent = "Special",
  IconField = "@variable.member",
  IconFile = "Normal",
  IconFunction = "@function",
  IconInterface = "@lsp.type.interface",
  IconKey = "@lsp.type.keyword",
  IconMethod = "@function.method",
  IconModule = "@module",
  IconNamespace = "@module",
  IconNull = "@constant.builtin",
  IconNumber = "@number",
  IconObject = "@constant",
  IconOperator = "@operator",
  IconPackage = "@module",
  IconProperty = "@property",
  IconString = "@string",
  IconStruct = "@lsp.type.struct",
  IconTypeParameter = "@lsp.type.typeParameter",
  IconVariable = "@variable",
  Rule = "@punctuation.special.markdown",
  -- Used by the other weld UIs
  Border = "FloatBorder",
  LineNr = "LineNr",
  PreviewLine = "CursorLine",
  Selection = "Visual",
}

function M.set_highlights()
  U.set_hl(highlights, { prefix = "WeldPicker" })
end

local L = {}

L.default = {
  layout = {
    box = "horizontal",
    width = 0.8,
    min_width = 120,
    height = 0.8,
    {
      box = "vertical",
      border = true,
      title = "{title} {live} {flags}",
      { win = "input", height = 1, border = "bottom" },
      { win = "list", border = "none" },
    },
    { win = "preview", title = "{preview}", border = true, width = 0.5 },
  },
}

L.sidebar = {
  preview = "main",
  layout = {
    backdrop = false,
    width = 40,
    min_width = 40,
    height = 0,
    position = "left",
    border = "none",
    box = "vertical",
    {
      win = "input",
      height = 1,
      border = true,
      title = "{title} {live} {flags}",
      title_pos = "center",
    },
    { win = "list", border = "none" },
    { win = "preview", title = "{preview}", height = 0.4, border = "top" },
  },
}

L.ivy = {
  layout = {
    box = "vertical",
    backdrop = false,
    row = -1,
    width = 0,
    height = 0.4,
    border = "top",
    title = " {title} {live} {flags}",
    title_pos = "left",
    { win = "input", height = 1, border = "bottom" },
    {
      box = "horizontal",
      { win = "list", border = "none" },
      { win = "preview", title = "{preview}", width = 0.6, border = "left" },
    },
  },
}

L.vertical = {
  layout = {
    backdrop = false,
    width = 0.5,
    min_width = 80,
    height = 0.8,
    min_height = 30,
    box = "vertical",
    border = true,
    title = "{title} {live} {flags}",
    title_pos = "center",
    { win = "input", height = 1, border = "bottom" },
    { win = "list", border = "none" },
    { win = "preview", title = "{preview}", height = 0.4, border = "top" },
  },
}

L.select = {
  hidden = { "preview" },
  layout = {
    backdrop = false,
    width = 0.5,
    min_width = 80,
    max_width = 100,
    height = 0.4,
    min_height = 2,
    box = "vertical",
    border = true,
    title = "{title}",
    title_pos = "center",
    { win = "input", height = 1, border = "bottom" },
    { win = "list", border = "none" },
    { win = "preview", title = "{preview}", height = 0.4, border = "top" },
  },
}

L.vscode = {
  hidden = { "preview" },
  layout = {
    backdrop = false,
    row = 1,
    width = 0.4,
    min_width = 80,
    height = 0.4,
    border = "none",
    box = "vertical",
    { win = "input", height = 1, border = true, title = "{title} {live} {flags}", title_pos = "center" },
    { win = "list", border = "hpad" },
    { win = "preview", title = "{preview}", border = true },
  },
}

L.left = L.sidebar
L.right = { preset = "sidebar", layout = { position = "right" } }
L.top = { preset = "ivy", layout = { position = "top" } }
L.bottom = { preset = "ivy", layout = { position = "bottom" } }

M.layouts = L

-- Shown in the title while the option has `value`; `toggle_<name>` flips it.
M.toggles = {
  { name = "follow", icon = "f", value = true },
  { name = "hidden", icon = "h", value = true },
  { name = "ignored", icon = "i", value = true },
  { name = "modified", icon = "m", value = true },
  { name = "regex", icon = "R", value = false },
}

M.defaults = {
  focus = "input",
  show_delay = 5000,
  limit_live = 10000,
  layout = {
    cycle = true,
    preset = function()
      return vim.o.columns >= 120 and "default" or "vertical"
    end,
  },
  matcher = {},
  formatters = {
    text = {},
    file = { truncate = "center", min_width = 40, icon_width = 2 },
    severity = { icons = true },
  },
  previewers = {
    diff = { wo = { breakindent = true, wrap = true, linebreak = true, showbreak = "" } },
    file = { max_size = 1024 * 1024, max_line_length = 500 },
  },
  jump = { jumplist = true, tagstack = false, reuse_win = false, close = true, match = false },
}

-- Same key, one spelling, so a source can override a default mapping.
local function norm_keys(win)
  for name, w in pairs(win) do
    local keys = {}
    for key, spec in pairs(w.keys or {}) do
      keys[U.normkey(key)] = spec
    end
    win[name] = U.merge(w, {})
    win[name].keys = keys
  end
  return win
end

local normalized = false

-- Defaults, then the source, then the caller.
function M.get(opts)
  local defaults = M.defaults
  if not normalized then
    normalized = true
    M.set_highlights()
    defaults.icons = M.icons
    defaults.win = norm_keys({
      input = { keys = M.keys.input },
      list = { keys = M.keys.list },
      preview = { keys = M.keys.preview },
    })
  end
  local source = opts.source and require("weld.picker.sources")[opts.source] or {}
  local todo = { vim.deepcopy(defaults), vim.deepcopy(source), opts }
  for i = 2, 3 do
    todo[i] = vim.tbl_extend("force", {}, todo[i])
    todo[i].win = norm_keys(vim.deepcopy(todo[i].win or {}))
    if todo[i].confirm then
      todo[i].actions = vim.tbl_extend("force", todo[i].actions or {}, { confirm = todo[i].confirm })
    end
  end
  local ret = U.merge(unpack(todo))
  ret.cwd = ret.cwd and vim.fs.normalize(vim.fn.fnamemodify(ret.cwd, ":p")):gsub("(.)/$", "%1") or nil
  return ret
end

-- `name_field` is `field` of weld.picker.source.<name>.
local function field(spec)
  local name, key = spec:match("^(%a+)_(.+)$")
  return require("weld.picker.source." .. name)[key]
end

function M.format(opts)
  local format = opts.format or "file"
  return type(format) == "string" and (require("weld.picker.format")[format] or field(format)) or format
end

function M.preview(opts)
  local preview = opts.preview or "file"
  return type(preview) == "string" and (require("weld.picker.preview")[preview] or field(preview)) or preview
end

function M.finder(opts)
  return type(opts.finder) == "string" and field(opts.finder) or opts.finder or function()
    return opts.items
  end
end

function M.action(name)
  local action = require("weld.picker.actions")[name]
  if not action and vim.startswith(name, "gh_") then
    action = require("weld.picker.source.gh").actions[name]
  end
  return action
end

-- Resolve the layout: a preset (which may extend another one) below the given options.
function M.layout(opts)
  local layout = type(opts.layout) == "string" and { preset = opts.layout } or opts.layout
  layout = vim.deepcopy(layout)
  local preset, todo = layout.preset, { layout }
  while preset do
    preset = type(preset) == "function" and preset() or preset
    table.insert(todo, 1, vim.deepcopy(L[preset]))
    preset = L[preset].preset
  end
  layout = U.merge(unpack(todo))
  layout.hidden = layout.hidden or {}
  if layout.preview == false then
    table.insert(layout.hidden, "preview")
    layout.preview = nil
  end
  if layout.config then
    layout.config(layout)
  end
  return layout
end

return M
