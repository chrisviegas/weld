-- Unified Omarchy-colored Nerd Font icon registry (zero-plugin `mini.icons` replacement).
-- Every glyph is verified present in JetBrainsMono Nerd Font.
local M = {}

local api = vim.api
local AUGROUP = api.nvim_create_augroup("WeldIcons", { clear = true })
local initialized = false

function M.refresh_highlights()
  local ok, theme = pcall(require, "weld.theme")
  local p = (ok and type(theme.palette) == "function" and theme.palette()) or {}

  local accent = p.accent or "#6e94b2"
  local red = p.color1 or "#d8647e"
  local green = p.color2 or "#7fa563"
  local yellow = p.color3 or "#f3be7c"
  local blue = p.color4 or "#6e94b2"
  local magenta = p.color5 or "#bb9dbd"
  local cyan = p.color6 or "#aeaed1"
  local muted = p.color8 or "#606079"
  local bright_blue = p.color12 or blue
  local bright_cyan = p.color14 or cyan

  local defs = {
    WeldIconAccent = { fg = accent },
    WeldIconBlue = { fg = blue },
    WeldIconAzure = { fg = bright_blue },
    WeldIconCyan = { fg = cyan },
    WeldIconBrightCyan = { fg = bright_cyan },
    WeldIconGreen = { fg = green },
    WeldIconYellow = { fg = yellow },
    WeldIconRed = { fg = red },
    WeldIconMagenta = { fg = magenta },
    WeldIconMuted = { fg = muted },
  }
  for name, spec in pairs(defs) do
    api.nvim_set_hl(0, name, spec)
  end
end

local function ensure_init()
  if initialized then
    return
  end
  initialized = true
  M.refresh_highlights()
  api.nvim_create_autocmd("ColorScheme", {
    group = AUGROUP,
    callback = M.refresh_highlights,
  })
end

local EXACT_FILES = {
  ["Dockerfile"] = { "󰡨", "WeldIconBlue" },
  ["dockerfile"] = { "󰡨", "WeldIconBlue" },
  ["docker-compose.yml"] = { "󰡨", "WeldIconBlue" },
  ["docker-compose.yaml"] = { "󰡨", "WeldIconBlue" },
  ["compose.yml"] = { "󰡨", "WeldIconBlue" },
  ["compose.yaml"] = { "󰡨", "WeldIconBlue" },
  ["Makefile"] = { "", "WeldIconYellow" },
  ["makefile"] = { "", "WeldIconYellow" },
  ["Justfile"] = { "", "WeldIconYellow" },
  ["justfile"] = { "", "WeldIconYellow" },
  ["Cargo.toml"] = { "", "WeldIconRed" },
  ["Cargo.lock"] = { "", "WeldIconMuted" },
  ["go.mod"] = { "", "WeldIconCyan" },
  ["go.sum"] = { "", "WeldIconMuted" },
  ["package.json"] = { "", "WeldIconGreen" },
  ["package-lock.json"] = { "", "WeldIconMuted" },
  ["pnpm-lock.yaml"] = { "", "WeldIconMuted" },
  ["tsconfig.json"] = { "", "WeldIconBlue" },
  ["README.md"] = { "󰂺", "WeldIconCyan" },
  ["AGENTS.md"] = { "󰂺", "WeldIconAccent" },
  ["LICENSE"] = { "󰿃", "WeldIconYellow" },
  ["LICENSE.md"] = { "󰿃", "WeldIconYellow" },
  [".gitignore"] = { "", "WeldIconRed" },
  [".gitmodules"] = { "", "WeldIconRed" },
  [".gitattributes"] = { "", "WeldIconRed" },
  [".gitconfig"] = { "", "WeldIconRed" },
  [".editorconfig"] = { "", "WeldIconMuted" },
  [".env"] = { "", "WeldIconYellow" },
  [".env.local"] = { "", "WeldIconYellow" },
  [".env.example"] = { "", "WeldIconMuted" },
  ["mise.toml"] = { "", "WeldIconMagenta" },
}

local EXT_FILES = {
  lua = { "", "WeldIconBlue" },
  rs = { "", "WeldIconRed" },
  go = { "", "WeldIconBrightCyan" },
  py = { "", "WeldIconYellow" },
  ts = { "", "WeldIconAzure" },
  tsx = { "", "WeldIconBrightCyan" },
  js = { "", "WeldIconYellow" },
  jsx = { "", "WeldIconYellow" },
  mjs = { "", "WeldIconYellow" },
  cjs = { "", "WeldIconYellow" },
  json = { "", "WeldIconYellow" },
  jsonc = { "", "WeldIconYellow" },
  json5 = { "", "WeldIconYellow" },
  toml = { "", "WeldIconYellow" },
  yaml = { "", "WeldIconMagenta" },
  yml = { "", "WeldIconMagenta" },
  md = { "", "WeldIconCyan" },
  markdown = { "", "WeldIconCyan" },
  sh = { "", "WeldIconGreen" },
  bash = { "", "WeldIconGreen" },
  zsh = { "", "WeldIconGreen" },
  fish = { "", "WeldIconGreen" },
  html = { "", "WeldIconRed" },
  htm = { "", "WeldIconRed" },
  css = { "", "WeldIconBlue" },
  scss = { "", "WeldIconMagenta" },
  sass = { "", "WeldIconMagenta" },
  c = { "", "WeldIconBlue" },
  h = { "", "WeldIconMagenta" },
  cpp = { "", "WeldIconBlue" },
  cc = { "", "WeldIconBlue" },
  hpp = { "", "WeldIconMagenta" },
  java = { "", "WeldIconRed" },
  rb = { "", "WeldIconRed" },
  php = { "", "WeldIconMagenta" },
  sql = { "", "WeldIconCyan" },
  vim = { "", "WeldIconGreen" },
  zig = { "", "WeldIconYellow" },
  nix = { "", "WeldIconBlue" },
  env = { "", "WeldIconYellow" },
  lock = { "", "WeldIconMuted" },
  scm = { "󰐅", "WeldIconGreen" },
  svg = { "󰜡", "WeldIconYellow" },
  png = { "󰋩", "WeldIconMagenta" },
  jpg = { "󰋩", "WeldIconMagenta" },
  jpeg = { "󰋩", "WeldIconMagenta" },
  webp = { "󰋩", "WeldIconMagenta" },
  gif = { "󰋩", "WeldIconMagenta" },
  pdf = { "", "WeldIconRed" },
  txt = { "󰈙", "WeldIconMuted" },
  xml = { "󰗀", "WeldIconYellow" },
  csv = { "", "WeldIconGreen" },
  vue = { "", "WeldIconGreen" },
  svelte = { "", "WeldIconRed" },
  astro = { "", "WeldIconMagenta" },
  graphql = { "", "WeldIconMagenta" },
  gql = { "", "WeldIconMagenta" },
  proto = { "", "WeldIconCyan" },
  tf = { "󱁢", "WeldIconMagenta" },
  conf = { "", "WeldIconMuted" },
  ini = { "", "WeldIconMuted" },
}

local FT_FILES = {
  lua = EXT_FILES.lua,
  rust = EXT_FILES.rs,
  go = EXT_FILES.go,
  gomod = EXACT_FILES["go.mod"],
  gosum = EXACT_FILES["go.sum"],
  python = EXT_FILES.py,
  typescript = EXT_FILES.ts,
  typescriptreact = EXT_FILES.tsx,
  javascript = EXT_FILES.js,
  javascriptreact = EXT_FILES.jsx,
  json = EXT_FILES.json,
  jsonc = EXT_FILES.jsonc,
  toml = EXT_FILES.toml,
  yaml = EXT_FILES.yaml,
  ["yaml.docker-compose"] = EXACT_FILES["docker-compose.yml"],
  dockerfile = EXACT_FILES.Dockerfile,
  markdown = EXT_FILES.md,
  sh = EXT_FILES.sh,
  bash = EXT_FILES.bash,
  zsh = EXT_FILES.zsh,
  html = EXT_FILES.html,
  css = EXT_FILES.css,
  scss = EXT_FILES.scss,
  sql = EXT_FILES.sql,
  c = EXT_FILES.c,
  cpp = EXT_FILES.cpp,
  vim = EXT_FILES.vim,
  query = EXT_FILES.scm,
  gitcommit = EXACT_FILES[".gitignore"],
  help = { "󰋖", "WeldIconCyan" },
}

local LSP_KINDS = {
  Text = { "󰉿", "WeldIconMuted" },
  File = { "󰈙", "WeldIconMuted" },
  Folder = { "", "WeldIconBlue" },
  Module = { "󰏗", "WeldIconMagenta" },
  Namespace = { "󰌗", "WeldIconMagenta" },
  Package = { "󰏗", "WeldIconYellow" },
  Class = { "󰠱", "WeldIconYellow" },
  Method = { "󰊕", "WeldIconBlue" },
  Property = { "󰜢", "WeldIconAzure" },
  Field = { "󰇽", "WeldIconAzure" },
  Constructor = { "", "WeldIconYellow" },
  Enum = { "", "WeldIconYellow" },
  Interface = { "", "WeldIconCyan" },
  Function = { "󰊕", "WeldIconBlue" },
  Variable = { "󰀫", "WeldIconAccent" },
  Constant = { "󰏿", "WeldIconYellow" },
  String = { "󰀬", "WeldIconGreen" },
  Number = { "󰎠", "WeldIconYellow" },
  Boolean = { "◩", "WeldIconYellow" },
  Array = { "󰅪", "WeldIconCyan" },
  Object = { "󰅩", "WeldIconCyan" },
  Key = { "󰌋", "WeldIconMagenta" },
  Keyword = { "󰌋", "WeldIconMagenta" },
  Snippet = { "", "WeldIconGreen" },
  Color = { "󰏘", "WeldIconMagenta" },
  Reference = { "󰈇", "WeldIconCyan" },
  Unit = { "󰑭", "WeldIconYellow" },
  Value = { "󰎠", "WeldIconYellow" },
  Null = { "󰟢", "WeldIconMuted" },
  EnumMember = { "", "WeldIconCyan" },
  Struct = { "󰙅", "WeldIconYellow" },
  Event = { "", "WeldIconYellow" },
  Operator = { "󰆕", "WeldIconCyan" },
  TypeParameter = { "󰊄", "WeldIconMagenta" },
}

local WK_GROUPS = {
  ai = { "", "WeldIconGreen" },
  buffer = { "󰓩", "WeldIconCyan" },
  code = { "", "WeldIconYellow" },
  ["file/find"] = { "", "WeldIconBlue" },
  git = { "", "WeldIconRed" },
  hunks = { "", "WeldIconRed" },
  ["live-server"] = { "󰖟", "WeldIconGreen" },
  ["quit/session"] = { "󰗼", "WeldIconRed" },
  search = { "󰍉", "WeldIconBlue" },
  ["ui/toggle"] = { "󰙵", "WeldIconMagenta" },
  windows = { "", "WeldIconAzure" },
  ["diagnostics/quickfix"] = { "", "WeldIconYellow" },
  tabs = { "󰓩", "WeldIconCyan" },
}

function M.dir(expanded)
  ensure_init()
  return expanded and "" or "", "WeldIconBlue"
end

function M.file(path_or_name, ft)
  ensure_init()
  if path_or_name and path_or_name ~= "" then
    local base = path_or_name:match("([^/\\]+)$") or path_or_name
    local exact = EXACT_FILES[base]
    if exact then
      return exact[1], exact[2]
    end
    if vim.startswith(base, ".git") then
      return "", "WeldIconRed"
    end
    local ext = base:match("%.([^%.]+)$")
    if ext then
      local by_ext = EXT_FILES[ext:lower()]
      if by_ext then
        return by_ext[1], by_ext[2]
      end
    end
  end
  if ft and ft ~= "" and FT_FILES[ft] then
    return FT_FILES[ft][1], FT_FILES[ft][2]
  end
  return "󰈙", "WeldIconMuted"
end

function M.lsp_kind(kind)
  ensure_init()
  local entry = LSP_KINDS[kind]
  if entry then
    return entry[1], entry[2]
  end
  return "󰆧", "WeldIconMuted"
end

function M.wk_group(name)
  ensure_init()
  local entry = WK_GROUPS[name]
  if entry then
    return entry[1], entry[2]
  end
  return "󰉋", "WeldIconAccent"
end

function M.setup()
  ensure_init()
  return M
end

return M
