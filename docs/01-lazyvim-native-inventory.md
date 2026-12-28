# 01 — Full Inventory: LazyVim + the User's Customizations

This document lists **everything** that LazyVim (`v16.0.3`) and the configuration in `~/.config/nvim` provided before the switch, to guarantee **faithful parity in daily use** on plain Neovim + `weld` (one Rust plugin).

---

## 1. Neovim Options (LazyVim + User Overrides)

Based on `lazyvim/config/options.lua`, `~/.config/nvim/lua/config/options.lua` and `~/.config/nvim/after/ftplugin/{go,python}.lua`:

- **Leaders:** `mapleader = " "`, `maplocalleader = "\\"`
- **Editing & Indentation:**
  - Global: `expandtab = true`, `tabstop = 2`, `shiftwidth = 2`, `shiftround = true`, `smartindent = true`, `formatoptions = "jcroqlnt"`
  - Go (`ftplugin/go.lua`): `expandtab = false`, `tabstop = 4`, `shiftwidth = 4`, `softtabstop = 4`, `textwidth = 79`
  - Python (`ftplugin/python.lua`): `expandtab = true`, `tabstop = 4`, `shiftwidth = 4`, `softtabstop = 4`, `textwidth = 79`
  - Markdown: `vim.g.markdown_recommended_style = 0`
- **Look & Layout:**
  - `number = true`, `relativenumber = true`, `cursorline = true`, `signcolumn = "yes"`, `colorcolumn = "80"`
  - `laststatus = 3`, `showmode = false`, `ruler = false`, `termguicolors = true`
  - `scrolloff = 4`, `sidescrolloff = 8`, `smoothscroll = true`, `wrap = false`, `linebreak = true`, `list = true`
  - `splitbelow = true`, `splitright = true`, `splitkeep = "screen"`, `winminwidth = 5`
  - `conceallevel = 2` (`0` in JSON/JSONC/JSON5)
  - `fillchars`: `foldopen = ""`, `foldclose = ""`, `fold = " "`, `foldsep = " "`, `diff = "╱"`, `eob = " "`
  - `foldlevel = 99`, `foldmethod = "indent"` (upgraded to LSP/TS `expr`), `foldtext = ""`
  - `pumblend = 10`, `pumheight = 10`, `completeopt = "menu,menuone,noselect"`
  - Transparent highlight groups (`Normal`, `NormalFloat`, `FloatBorder`, `Pmenu`, `SignColumn`, `LineNr`, etc.)
- **Search, Undo, Session & Behavior:**
  - `ignorecase = true`, `smartcase = true`, `inccommand = "nosplit"`, `grepprg = "rg --vimgrep"`, `grepformat = "%f:%l:%c:%m"`
  - `undofile = true`, `undolevels = 10000`, `autowrite = true`, `confirm = true`
  - `updatetime = 200`, `timeoutlen = 300`, `virtualedit = "block"`, `wildmode = "longest:full,full"`, `jumpoptions = "view"`, `mouse = "a"`
  - `shortmess` += `W, I, c, C`
  - `sessionoptions = { "buffers", "curdir", "tabpages", "winsize", "help", "globals", "skiprtp", "folds" }`
  - `spelllang = { "en" }`
- **Remote Clipboard (`remote_clipboard.lua`):**
  - `tmux` / `SSH` / `herdr` sessions: yank emits OSC 52 + `wl-copy --sensitive` (when Wayland is there); paste prefers `wl-paste --no-newline` or an OSC 52 query.

---

## 2. Autocmds (LazyVim + User)

1. **Auto-reload (`checktime`):** `FocusGained`, `TermClose`, `TermLeave` (when `buftype ~= "nofile"`).
2. **Highlight on yank:** `TextYankPost` → `vim.hl.on_yank()` (`vim.hl.hl_op()` on 0.13+).
3. **Auto-resize splits:** `VimResized` → `tabdo wincmd =` keeping the current tab.
4. **Last cursor position:** `BufReadPost` → restores the `'"` mark (skips `gitcommit`).
5. **Close helper windows with `q`:** `FileType` (`help`, `qf`, `checkhealth`, `lspinfo`, `notify`, `startuptime`, `grug-far`, `dbout`, `gitsigns-blame`, etc.) → `buflisted = false` + `q` closes/deletes.
6. **`man` unlisted:** `FileType man` → `buflisted = false`.
7. **Wrap + spell in prose:** `FileType` (`text`, `plaintex`, `typst`, `gitcommit`, `markdown`) → `wrap = true`, `spell = true`.
8. **JSON without conceal:** `FileType` (`json`, `jsonc`, `json5`) → `conceallevel = 0`.
9. **Auto-mkdir on save:** `BufWritePre` → creates missing parent directories (skips `scheme://` URIs).
10. **Autoformat on save:** `BufWritePre` → runs the active formatter if global/buffer `autoformat` is on.
11. **Visible ColorColumn:** `ColorScheme` → adjusts `ColorColumn` (`#d6d0ca` light / `#3b3432` dark).
12. **Turn off the LSP's `documentHighlight`:** `LspAttach` → `client.server_capabilities.documentHighlightProvider = false`.
13. **Omarchy theme hot reload:** watches for theme changes and applies the palette + transparency + `ColorColumn` again, without hacky reloads of Lua modules.

---

## 3. Root Detection & Formatting

- **Root detection (`root_spec`):** `lsp` first (ignoring `copilot`) → upward search for `{ ".git", "lua" }` → `cwd`, with a per-buffer cache invalidated on `LspAttach`/`BufWritePost`/`DirChanged`/`BufEnter`.
- **Autoformat (`vim.g.autoformat = true`):**
  - Primary: external formatters set per filetype; fallback: LSP (`timeout_ms = 3000`).
  - Toggles `<leader>uf` (global) and `<leader>uF` (buffer), manual `<leader>cf` and injected `<leader>cF`.

---

## 4. Full Keymap List (Muscle Memory)

### Navigation, Windows & Editing (LazyVim + User)
| Key | Mode | Action | From |
|---|---|---|---|
| `j` / `k` / `<Down>` / `<Up>` | `n, x` | `gj`/`gk` when `v:count == 0` | LazyVim |
| `H` / `L` | `n, v, o` | Start (`^`) / end (`$`) of the line | User |
| `jj` | `i` | `<Esc>` without a delay on `j` | User (`better-escape`) |
| `<leader>p` | `x` | Paste without overwriting the register (`"_dp`) | User |
| `<C-d>` / `<C-u>` | `n` | Half page + center (`zz`) | User |
| `<C-h/j/k/l>` | `n` | Move between splits → fallback `herdr` → fallback `tmux` | User |
| `<C-S-h/j/k/l>` | `n` | Move the window (`<C-w>H/J/K/L`) | User |
| `<C-Up/Down/Left/Right>` | `n` | Resize the window (`±2`) | LazyVim |
| `<A-j>` / `<A-k>` | `n, i, v` | Move line(s) down/up + reindent | LazyVim |
| `<S-h>` / `<S-l>` / `[b` / `]b` | `n` | Previous / next buffer (the user's `H`/`L` override `<S-h>`/`<S-l>`) | LazyVim |
| `<leader>bb` / `` <leader>` `` | `n` | Switch to the last buffer (`#`) | LazyVim |
| `<leader>bd` / `bo` / `bi` / `bD` | `n` | Close the buffer (keeping the window) / others / hidden / +window | LazyVim |
| `<Esc>` | `i, n, s` | Clear `hlsearch` + stop the snippet | LazyVim |
| `<leader>ur` | `n` | `nohlsearch` + `diffupdate` + redraw | LazyVim |
| `n` / `N` | `n, x, o` | Consistent direction + `zv` | LazyVim |
| `,` / `.` / `;` | `i` | Undo breakpoints (`<C-g>u`) | LazyVim |
| `<C-s>` | `i, x, n, s` | Save the file | LazyVim |
| `<` / `>` | `x` | Indent and keep the selection (`<gv`/`>gv`) | LazyVim |
| `gco` / `gcO` | `n` | Add a comment below / above | LazyVim |
| `<leader>-` / `<leader>\|` / `<leader>wd` | `n` | Horizontal / vertical split / close the window | LazyVim |
| `<leader><tab>*` | `n` | Tabs (`<tab>`, `]`, `[`, `d`, `o`, `f`, `l`) | LazyVim |
| `<leader>qq` / `<leader>fn` | `n` | Quit all / new file | LazyVim |

### LSP, Diagnostics, Quickfix & Code
- `gd` (def), `gr` (refs), `gI` (impl), `gy` (type def), `gD` (decl), `K` (hover), `gK` / `<C-k>`(i) (signature), `<leader>ca` / `<leader>cA` (code/source action), `<leader>co` (organize imports), `<leader>cr` (rename incremental), `<leader>cR` (rename file), `<leader>cf` / `<leader>cF` (format), `<leader>cl` (LSP info), `<leader>i` (toggle inlay hints — user)
- TS (`vtsls`): `<leader>cM` (add missing imports), `<leader>cD` (fix all)
- Diagnostics: `<leader>cd`, `]d`/`[d`, `]e`/`[e`, `]w`/`[w`, `<leader>xx`/`xX`/`cs`/`cS`/`xL`/`xQ`/`xt`/`xT`, `<leader>xl`/`xq`, `[q`/`]q`
- Treesitter move & textobjects: `]f`/`[f`/`]F`/`[F`, `]c`/`[c`/`]C`/`[C`, `]a`/`[a`/`]A`/`[A`; `mini.ai` (`o`, `f`, `c`, `t`, `d`, `e`, `g`, `u`, `U`)

### Search, Picker, Explorer, Flash, Harpoon & Toggles
- Picker: `<leader><space>` / `<leader>ff`/`fF`/`fg`/`fr`/`fR`/`fb`/`fB`/`fc`, `<leader>,`, `<leader>/`, `<leader>:`, `<leader>sr` (search & replace), `<leader>ss`/`sS`, `<leader>sd`/`sD`, `<leader>sh`/`sk`/`sm`/`sj`/`su`/`st`/`sT`/`sR`/`sH`/`sc`/`sC`/`sa`/`si`, `<leader>n`/`un`
- Explorer: `<leader>e` (root), `<leader>E` (cwd)
- Flash: `s`, `S`, `r`(o), `R`(o/x), `<C-s>`(c), `<C-space>` (TS incremental selection)
- Harpoon: `<leader>H` (mark), `<leader>h` (menu), `<leader>1..5` (jump)
- Git: `<leader>gg`/`gG` (lazygit), `<leader>gn`/`gN` (git UI), `<leader>gl`/`gL`/`gb`/`gf`/`gB`/`gY`, hunks `]h`/`[h`/`]H`/`[H`, `<leader>ghs`/`ghr`/`ghS`/`ghu`/`ghR`/`ghp`/`ghb`/`ghB`/`ghd`/`ghD`, `ih`
- Floating terminal: `<C-/>`, `<leader>ft`, `<leader>fT`
- Toggles `<leader>u*`: `uf`/`uF`, `us`, `uw`, `uL`, `ul`, `ud`, `uc`, `uA`, `uT`, `ub`, `uD`, `ug`, `uh`, `uG`, `wm`/`uZ`, `uz`, `ui`/`uI`
- User extras: `<leader>ac` (Copilot toggle, OFF by default, debounce 75ms, `<Tab>` accept, `<C-Right>` accept word, `<M-]>`/`<M-[>` next/prev, `<C-]>` dismiss), `<leader>cp` (Markdown preview), `<leader>cv` (Python venv), `<leader>D` (DBUI), `<leader>ls`/`lx`/`lt` (Live server)

---

## 5. Languages, LSPs, Formatters & Linters (19 Extras + Mason)

| Language / Domain | LSP(s) | Formatter(s) | Linter(s) | Notes |
|---|---|---|---|---|
| **Go** | `gopls` | `goimports`, `gofumpt` | `golangci-lint` (`--allow-parallel-runners`) | `inlay_hints` off by default |
| **Python** | `basedpyright` | `ruff_fix`, `ruff_format` | `ruff` (through LSP/CLI) | `venv-selector`, `inlay_hints` off |
| **TS / JS / JSX / TSX** | `vtsls`, `eslint` | `prettier` | `eslint` | `inlay_hints` off; `nvim-ts-autotag` |
| **HTML / CSS / Tailwind** | `html`, `cssls`, `emmet_language_server`, `tailwindcss` | `prettier` | — | `mini.hipatterns` for colors/Tailwind; typing follows VS Code instead of LazyVim (`lua/weld/web.lua`) |
| **JSON / YAML / TOML** | `jsonls`, `yamlls`, `taplo` | `prettier` | — | SchemaStore schemas |
| **Docker** | `dockerls`, `docker_compose_language_service` | — | `hadolint` | — |
| **Markdown** | `marksman` | `prettier`, `markdownlint-cli2`, `markdown-toc` | `markdownlint-cli2` | `render-markdown` + preview |
| **SQL** | — | `sqlfluff` | `sqlfluff` | `vim-dadbod` + UI + completion |
| **Shell / Lua** | `bashls`, `lua_ls` | `shfmt`, `stylua` | `shellcheck` | — |

---

## 6. The 65 Plugins → Where They Went in `weld`

- **Dropped (native in Neovim 0.12.6, or redundant):**
  - `LazyVim`, `lazy.nvim`, `plenary.nvim`, `nui.nvim`, `lazydev.nvim`, `mason-lspconfig.nvim`, `nvim-lspconfig` (→ `vim.lsp.config`), `ts-comments.nvim` (→ native `gc` + TS override), `vim-be-good`, `18 theme plugins` (→ Omarchy palette loader in Rust).
- **Rewritten inside `weld`:**
  - Picker + Grep + Search/Replace (`snacks.nvim`, `grug-far.nvim`)
  - File Explorer (`neo-tree.nvim`)
  - Completion + Snippets + Frecency (`blink.cmp`, `friendly-snippets`)
  - Git Signs + Hunks + Blame + Status (`gitsigns.nvim`; heavy git work through `lazygit` in a float, or a later phase for `neogit`/`diffview`)
  - Parallel format + lint runner (`conform.nvim`, `nvim-lint`)
  - Harpoon + Sessions + Trouble/Todos (`harpoon`, `persistence.nvim`, `trouble.nvim`, `todo-comments.nvim`)
  - Omarchy environment + Clipboard + Pane Nav + Live-Server + Copilot (`omarchy-theme-hotreload`, `remote_clipboard`, `vim-tmux-navigator`, `live-server.nvim`, `copilot.lua`)
  - Unified micro-UX (`flash.nvim`, `which-key.nvim`, `lualine.nvim`, a light `noice.nvim`, `ultimate-autopair.nvim`, `better-escape.nvim`, `inc-rename.nvim`, `mini.ai`, `mini.icons`, `mini.hipatterns`, `render-markdown.nvim`, `nvim-ts-autotag`, `venv-selector.nvim`, `SchemaStore` cache)
- **Phase 2 / Delegate or build in:** `neogit` + `diffview.nvim`, `vim-dadbod*`, `markdown-preview.nvim`, `mason.nvim` (tools already in `~/.local/share/nvim/mason/bin`, or managed with `mise`).
