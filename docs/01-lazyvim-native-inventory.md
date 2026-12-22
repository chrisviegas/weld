# 01 — Inventário Completo: LazyVim Nativo + Customizações do Usuário

Este documento cataloga **tudo** o que o LazyVim (`v16.0.3`) e as configs em `~/.config/nvim` entregam hoje, para garantir **paridade fiel no uso diário** ao migrar para Neovim puro + `weld` (plugin único em Rust).

---

## 1. Opções Nativas do Neovim (LazyVim + Overrides do Usuário)

Baseado em `lazyvim/config/options.lua`, `~/.config/nvim/lua/config/options.lua` e `~/.config/nvim/after/ftplugin/{go,python}.lua`:

- **Leaders:** `mapleader = " "`, `maplocalleader = "\\"`
- **Edição & Indentação:**
  - Global: `expandtab = true`, `tabstop = 2`, `shiftwidth = 2`, `shiftround = true`, `smartindent = true`, `formatoptions = "jcroqlnt"`
  - Go (`ftplugin/go.lua`): `expandtab = false`, `tabstop = 4`, `shiftwidth = 4`, `softtabstop = 4`, `textwidth = 79`
  - Python (`ftplugin/python.lua`): `expandtab = true`, `tabstop = 4`, `shiftwidth = 4`, `softtabstop = 4`, `textwidth = 79`
  - Markdown: `vim.g.markdown_recommended_style = 0`
- **Visual & Layout:**
  - `number = true`, `relativenumber = true`, `cursorline = true`, `signcolumn = "yes"`, `colorcolumn = "80"`
  - `laststatus = 3`, `showmode = false`, `ruler = false`, `termguicolors = true`
  - `scrolloff = 4`, `sidescrolloff = 8`, `smoothscroll = true`, `wrap = false`, `linebreak = true`, `list = true`
  - `splitbelow = true`, `splitright = true`, `splitkeep = "screen"`, `winminwidth = 5`
  - `conceallevel = 2` (`0` em JSON/JSONC/JSON5)
  - `fillchars`: `foldopen = ""`, `foldclose = ""`, `fold = " "`, `foldsep = " "`, `diff = "╱"`, `eob = " "`
  - `foldlevel = 99`, `foldmethod = "indent"` (upgrade para LSP/TS `expr`), `foldtext = ""`
  - `pumblend = 10`, `pumheight = 10`, `completeopt = "menu,menuone,noselect"`
  - Transparência em highlight groups (`Normal`, `NormalFloat`, `FloatBorder`, `Pmenu`, `SignColumn`, `LineNr`, etc.)
- **Busca, Undo, Sessão & Comportamento:**
  - `ignorecase = true`, `smartcase = true`, `inccommand = "nosplit"`, `grepprg = "rg --vimgrep"`, `grepformat = "%f:%l:%c:%m"`
  - `undofile = true`, `undolevels = 10000`, `autowrite = true`, `confirm = true`
  - `updatetime = 200`, `timeoutlen = 300`, `virtualedit = "block"`, `wildmode = "longest:full,full"`, `jumpoptions = "view"`, `mouse = "a"`
  - `shortmess` += `W, I, c, C`
  - `sessionoptions = { "buffers", "curdir", "tabpages", "winsize", "help", "globals", "skiprtp", "folds" }`
  - `spelllang = { "en" }`
- **Clipboard Remoto (`remote_clipboard.lua`):**
  - Sessões `tmux` / `SSH` / `herdr`: yank emite OSC 52 + `wl-copy --sensitive` (quando Wayland disponível); paste prefere `wl-paste --no-newline` ou query OSC 52.

---

## 2. Autocmds Nativos (LazyVim + Usuário)

1. **Auto-reload (`checktime`):** `FocusGained`, `TermClose`, `TermLeave` (quando `buftype ~= "nofile"`).
2. **Highlight on yank:** `TextYankPost` → `vim.hl.on_yank()` (`vim.hl.hl_op()` no 0.13+).
3. **Auto-resize splits:** `VimResized` → `tabdo wincmd =` preservando tab atual.
4. **Última posição do cursor:** `BufReadPost` → restaura marca `'"` (ignora `gitcommit`).
5. **Fechar janelas auxiliares com `q`:** `FileType` (`help`, `qf`, `checkhealth`, `lspinfo`, `notify`, `startuptime`, `grug-far`, `dbout`, `gitsigns-blame`, etc.) → `buflisted = false` + `q` fecha/deleta.
6. **`man` unlisted:** `FileType man` → `buflisted = false`.
7. **Wrap + Spell em prosa:** `FileType` (`text`, `plaintex`, `typst`, `gitcommit`, `markdown`) → `wrap = true`, `spell = true`.
8. **JSON sem conceal:** `FileType` (`json`, `jsonc`, `json5`) → `conceallevel = 0`.
9. **Auto-mkdir ao salvar:** `BufWritePre` → cria diretórios pais ausentes (ignora URIs `scheme://`).
10. **Autoformat ao salvar:** `BufWritePre` → roda formatter ativo se `autoformat` global/buffer estiver habilitado.
11. **ColorColumn visível:** `ColorScheme` → ajusta `ColorColumn` (`#d6d0ca` light / `#3b3432` dark).
12. **Desabilitar `documentHighlight` no LSP:** `LspAttach` → `client.server_capabilities.documentHighlightProvider = false`.
13. **Hot-reload de tema Omarchy:** observa mudanças de tema e reaplica paleta + transparência + `ColorColumn` sem reload hacky de módulos Lua.

---

## 3. Root Detection & Formatação

- **Detecção de root (`root_spec`):** prioridade `lsp` (ignorando `copilot`) → busca ascendente `{ ".git", "lua" }` → `cwd`, com cache por buffer invalidado em `LspAttach`/`BufWritePost`/`DirChanged`/`BufEnter`.
- **Autoformat (`vim.g.autoformat = true`):**
  - Primário: formatters externos configurados por filetype; fallback: LSP (`timeout_ms = 3000`).
  - Toggles `<leader>uf` (global) e `<leader>uF` (buffer), manual `<leader>cf` e injetados `<leader>cF`.

---

## 4. Mapa Completo de Keymaps (Memória Muscular)

### Navegação, Janelas & Edição (LazyVim + Usuário)
| Tecla | Modo | Ação | Origem |
|---|---|---|---|
| `j` / `k` / `<Down>` / `<Up>` | `n, x` | `gj`/`gk` quando `v:count == 0` | LazyVim |
| `H` / `L` | `n, v, o` | Início (`^`) / fim (`$`) da linha | Usuário |
| `jj` | `i` | `<Esc>` sem delay no `j` | Usuário (`better-escape`) |
| `<leader>p` | `x` | Colar sem sobrescrever registro (`"_dp`) | Usuário |
| `<C-d>` / `<C-u>` | `n` | Meia página + centralizar (`zz`) | Usuário |
| `<C-h/j/k/l>` | `n` | Navegar splits → fallback `herdr` → fallback `tmux` | Usuário |
| `<C-S-h/j/k/l>` | `n` | Mover janela (`<C-w>H/J/K/L`) | Usuário |
| `<C-Up/Down/Left/Right>` | `n` | Redimensionar janela (`±2`) | LazyVim |
| `<A-j>` / `<A-k>` | `n, i, v` | Mover linha(s) abaixo/acima + reindentar | LazyVim |
| `<S-h>` / `<S-l>` / `[b` / `]b` | `n` | Buffer anterior / próximo (obs: `H`/`L` do usuário sobrescrevem `<S-h>`/`<S-l>`) | LazyVim |
| `<leader>bb` / `` <leader>` `` | `n` | Alternar último buffer (`#`) | LazyVim |
| `<leader>bd` / `bo` / `bi` / `bD` | `n` | Fechar buffer (mantendo janela) / outros / invisíveis / +janela | LazyVim |
| `<Esc>` | `i, n, s` | Limpar `hlsearch` + parar snippet | LazyVim |
| `<leader>ur` | `n` | `nohlsearch` + `diffupdate` + redraw | LazyVim |
| `n` / `N` | `n, x, o` | Direção consistente + `zv` | LazyVim |
| `,` / `.` / `;` | `i` | Undo breakpoints (`<C-g>u`) | LazyVim |
| `<C-s>` | `i, x, n, s` | Salvar arquivo | LazyVim |
| `<` / `>` | `x` | Indentar mantendo seleção (`<gv`/`>gv`) | LazyVim |
| `gco` / `gcO` | `n` | Inserir comentário abaixo / acima | LazyVim |
| `<leader>-` / `<leader>\|` / `<leader>wd` | `n` | Split horizontal / vertical / fechar janela | LazyVim |
| `<leader><tab>*` | `n` | Tabs (`<tab>`, `]`, `[`, `d`, `o`, `f`, `l`) | LazyVim |
| `<leader>qq` / `<leader>fn` | `n` | Sair de tudo / Novo arquivo | LazyVim |

### LSP, Diagnósticos, Quickfix & Code
- `gd` (def), `gr` (refs), `gI` (impl), `gy` (type def), `gD` (decl), `K` (hover), `gK` / `<C-k>`(i) (signature), `<leader>ca` / `<leader>cA` (code/source action), `<leader>co` (organize imports), `<leader>cr` (rename incremental), `<leader>cR` (rename file), `<leader>cf` / `<leader>cF` (format), `<leader>cl` (LSP info), `<leader>i` (toggle inlay hints — usuário)
- TS (`vtsls`): `<leader>cM` (add missing imports), `<leader>cD` (fix all)
- Diagnósticos: `<leader>cd`, `]d`/`[d`, `]e`/`[e`, `]w`/`[w`, `<leader>xx`/`xX`/`cs`/`cS`/`xL`/`xQ`/`xt`/`xT`, `<leader>xl`/`xq`, `[q`/`]q`
- Treesitter move & textobjects: `]f`/`[f`/`]F`/`[F`, `]c`/`[c`/`]C`/`[C`, `]a`/`[a`/`]A`/`[A`; `mini.ai` (`o`, `f`, `c`, `t`, `d`, `e`, `g`, `u`, `U`)

### Busca, Picker, Explorer, Flash, Harpoon & Toggles
- Picker: `<leader><space>` / `<leader>ff`/`fF`/`fg`/`fr`/`fR`/`fb`/`fB`/`fc`, `<leader>,`, `<leader>/`, `<leader>:`, `<leader>sr` (search & replace), `<leader>ss`/`sS`, `<leader>sd`/`sD`, `<leader>sh`/`sk`/`sm`/`sj`/`su`/`st`/`sT`/`sR`/`sH`/`sc`/`sC`/`sa`/`si`, `<leader>n`/`un`
- Explorer: `<leader>e` (root), `<leader>E` (cwd)
- Flash: `s`, `S`, `r`(o), `R`(o/x), `<C-s>`(c), `<C-space>` (TS incremental selection)
- Harpoon: `<leader>H` (marcar), `<leader>h` (menu), `<leader>1..5` (pular)
- Git: `<leader>gg`/`gG` (lazygit), `<leader>gn`/`gN` (git UI), `<leader>gl`/`gL`/`gb`/`gf`/`gB`/`gY`, hunks `]h`/`[h`/`]H`/`[H`, `<leader>ghs`/`ghr`/`ghS`/`ghu`/`ghR`/`ghp`/`ghb`/`ghB`/`ghd`/`ghD`, `ih`
- Terminal flutuante: `<C-/>`, `<leader>ft`, `<leader>fT`
- Toggles `<leader>u*`: `uf`/`uF`, `us`, `uw`, `uL`, `ul`, `ud`, `uc`, `uA`, `uT`, `ub`, `uD`, `ug`, `uh`, `uG`, `wm`/`uZ`, `uz`, `ui`/`uI`
- Extras do usuário: `<leader>ac` (Copilot toggle, OFF por padrão, debounce 75ms, `<Tab>` accept, `<C-Right>` accept word, `<M-]>`/`<M-[>` next/prev, `<C-]>` dismiss), `<leader>cp` (Markdown preview), `<leader>cv` (Python venv), `<leader>D` (DBUI), `<leader>ls`/`lx`/`lt` (Live server)

---

## 5. Stack de Linguagens, LSPs, Formatters & Linters (19 Extras + Mason)

| Linguagem / Domínio | LSP(s) | Formatter(s) | Linter(s) | Notas |
|---|---|---|---|---|
| **Go** | `gopls` | `goimports`, `gofumpt` | `golangci-lint` (`--allow-parallel-runners`) | `inlay_hints` desabilitado por padrão |
| **Python** | `basedpyright` | `ruff_fix`, `ruff_format` | `ruff` (via LSP/CLI) | `venv-selector`, `inlay_hints` off |
| **TS / JS / JSX / TSX** | `vtsls`, `eslint` | `prettier` | `eslint` | `inlay_hints` off; `nvim-ts-autotag` |
| **HTML / CSS / Tailwind** | `html`, `cssls`, `emmet_language_server`, `tailwindcss` | `prettier` | — | `mini.hipatterns` pra cores/Tailwind |
| **JSON / YAML / TOML** | `jsonls`, `yamlls`, `taplo` | `prettier` | — | Schemas do SchemaStore |
| **Docker** | `dockerls`, `docker_compose_language_service` | — | `hadolint` | — |
| **Markdown** | `marksman` | `prettier`, `markdownlint-cli2`, `markdown-toc` | `markdownlint-cli2` | `render-markdown` + preview |
| **SQL** | — | `sqlfluff` | `sqlfluff` | `vim-dadbod` + UI + completion |
| **Shell / Lua** | `bashls`, `lua_ls` | `shfmt`, `stylua` | `shellcheck` | — |

---

## 6. Inventário dos 65 Plugins → Destino no `weld`

- **Eliminados diretamente (nativos do Neovim 0.12.6 ou redundantes):**
  - `LazyVim`, `lazy.nvim`, `plenary.nvim`, `nui.nvim`, `lazydev.nvim`, `mason-lspconfig.nvim`, `nvim-lspconfig` (→ `vim.lsp.config`), `ts-comments.nvim` (→ `gc` nativo + override TS), `vim-be-good`, `18 plugins de tema` (→ loader de paleta Omarchy em Rust).
- **Reescritos em Rust dentro do `weld`:**
  - Picker + Grep + Search/Replace (`snacks.nvim`, `grug-far.nvim`)
  - File Explorer (`neo-tree.nvim`)
  - Completion + Snippets + Frecency (`blink.cmp`, `friendly-snippets`)
  - Git Signs + Hunks + Blame + Status (`gitsigns.nvim`; fluxo pesado de git via `lazygit` em float ou fase posterior pro `neogit`/`diffview`)
  - Format + Lint Runner paralelo (`conform.nvim`, `nvim-lint`)
  - Harpoon + Sessions + Trouble/Todos (`harpoon`, `persistence.nvim`, `trouble.nvim`, `todo-comments.nvim`)
  - Ambiente Omarchy + Clipboard + Pane Nav + Live-Server + Copilot (`omarchy-theme-hotreload`, `remote_clipboard`, `vim-tmux-navigator`, `live-server.nvim`, `copilot.lua`)
  - Micro-UX unificada (`flash.nvim`, `which-key.nvim`, `lualine.nvim`, `noice.nvim` leve, `ultimate-autopair.nvim`, `better-escape.nvim`, `inc-rename.nvim`, `mini.ai`, `mini.icons`, `mini.hipatterns`, `render-markdown.nvim`, `nvim-ts-autotag`, `venv-selector.nvim`, `SchemaStore` cache)
- **Fase 2 / Avaliar delegar vs embutir:** `neogit` + `diffview.nvim`, `vim-dadbod*`, `markdown-preview.nvim`, `mason.nvim` (ferramentas já instaladas em `~/.local/share/nvim/mason/bin` ou gerenciáveis via `mise`).
