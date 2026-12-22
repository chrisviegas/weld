# 02 — Arquitetura Técnica: Neovim 0.12.6 Nativo + Plugin Único em Rust

Resultado consolidado da auditoria local do runtime do Neovim `0.12.6` (LuaJIT `2.1.1795877850`, libuv `1.53.0`), do bridge `mlua` do `blink.cmp` e do smoke-test de `eventfd` + `vim.uv.new_poll`.

---

## 1. Princípio Arquitetural

- **Neovim puro** é dono de: buffers, undo, janelas/splits, renderização, protocolo LSP base, Tree-sitter base, `vim.diagnostic`, `vim.snippet`, `gc`/`gcc`, OSC 52.
- **Um único `cdylib` Rust (`mlua` `luajit`)** é dono de: busca/indexação, fuzzy ranking, grep/replace paralelo, scan/watch de arquivos, git engine, persistência (bookmarks/sessões), runners paralelos e serviços opcionais (live-server).
- **Casca fina em Lua (`lua/weld/`)** é dona de: keymaps (paridade LazyVim + customizações do usuário), autocmds, UI de floats/statusline e tradução entre estado do editor e jobs Rust.

---

## 2. Matriz: Neovim 0.12.6 Nativo vs. Implementação Própria

| Área | Reaproveitar no Neovim 0.12.6 | O que o plugin Rust/Lua constrói |
|---|---|---|
| **LSP & Inlay Hints** | `vim.lsp.config`, `vim.lsp.enable`, `LspAttach`, `client:supports_method`, `vim.lsp.inlay_hint.enable`, `vim.lsp.buf.*` | Presets enxutos em `lsp/*.lua` só pros ~14 servidores usados (cmd, root markers, settings). Desabilita `documentHighlight` no `LspAttach` conforme config do usuário. |
| **Diagnósticos** | `vim.diagnostic.config/get/set/jump/open_float/setqflist`, `DiagnosticChanged` | Linters externos publicam em namespaces dedicados; painel de problemas (Trouble-like) lê direto de `vim.diagnostic.get`. |
| **Tree-sitter** | `vim.treesitter.start`, `language.add/register`, `foldexpr`, `select()`, `query.get` | Reaproveita parsers `.so` e queries `.scm` fixados juntos; textobjects (`af`/`if`, `ac`/`ic`, `ao`/`io`, etc.) e `]f`/`[f`, `]c`/`[c`, `]a`/`[a` sobre `query.get`. |
| **Comentários & Snippets** | `gc`/`gcc`/`'commentstring'` nativos; `vim.snippet.expand/jump/active/stop` | Carregamento/descoberta rápida de catálogos de snippets em Rust; expansão e tabstops ficam 100% no `vim.snippet` nativo. |
| **Completion** | `vim.lsp.completion.enable/get`, `complete()`, hooks `cmp`/`convert` | Fase inicial sobre completion nativo + ranking/frecency/indexação (buffer/path/snippets) em Rust; se evoluir pra menu unificado custom, cobrir `itemDefaults`, `resolve`, `additionalTextEdits`, UTF-16 offsets e snippets antes da troca. |
| **Copilot (Inline AI)** | **`vim.lsp.inline_completion.enable/get/select`** (nativo no 0.12.6!) | Configurar `copilot-language-server --stdio`, fluxo de sign-in e toggle `<leader>ac` (OFF por padrão) coordenando `<Tab>` com popup de completion e snippets. |
| **Picker, Grep & Replace** | `nvim_open_win`, quickfix, `vim.ui.select/input` | Streaming de arquivos (`ignore`), ranking (`nucleo-matcher`) e grep (`grep-searcher`/`grep-regex`) em threads Rust; replace com preview por byte-range, validação de `changedtick`/conteúdo e escrita atômica (`tempfile`). |
| **File Explorer** | `vim.fs.dir/root`, `vim.ui.open` | Listagem cancelável + watcher/invalidação em Rust; árvore, preview e mutações em Lua (enviando `workspace/willRenameFiles`/`didRenameFiles` pro LSP). |
| **Git Signs & Hunks** | `vim.text.diff(..., { result_type = 'indices' })`, `nvim_buf_attach`, extmarks | Plumbing/index Git (ou `gix`) mantendo baselines staged/unstaged separados, diff contra buffer vivo (incluindo edições não salvas) e validação de contexto antes de stage hunk. Fluxo pesado Git: `lazygit` em terminal float/pane. |
| **Format & Lint** | `vim.lsp.buf.format`, `vim.system`, `vim.diagnostic.set` | Roteamento por filetype/root (1 dono por buffer), format-on-save com snapshot + timeout curto; lint assíncrono (`golangci-lint --allow-parallel-runners`, `hadolint`, `shellcheck`, `sqlfluff`, `markdownlint-cli2`) descartando resultados stale. |
| **Micro-UX de Edição** | `vim.keymap.set` (`expr`), `nvim_buf_set_text`, extmarks, jumplist | Autopairs contextuais via TS, `mini.ai` textobjects, Flash labels via extmarks, Better Escape (`jj`) com timeout local. Testar undo, macros e `.` repeat. |
| **Statusline / UI / Notifs** | `'statusline'`, `'statuscolumn'`, `vim.notify`, `vim.ui.input` | Statusline/statuscolumn leves em Lua lendo estado em cache; evitar acoplar em `vim.ui_attach` experimental por padrão (manter cmdline flutuante opcional atrás de flag). |
| **Harpoon / Sessões / Trouble / TODOs** | `:mksession`, ShaDa, `vim.diagnostic.get`, `documentSymbol` | Bookmarks ordenados por projeto e metadados persistidos em Rust; TODOs alimentados pela mesma engine de grep. |
| **Tema Omarchy & Transparência** | `:colorscheme`, `ColorScheme`, `nvim_set_hl`, `vim.uv.new_fs_event` | Watch no diretório pai do tema (para atomic swaps) com debounce + reaplicação automática de transparência e `ColorColumn` no `ColorScheme`. |
| **OSC 52 & Navegação Panes** | `vim.ui.clipboard.osc52`, `wincmd`, `vim.system` | Tenta `wincmd` primeiro; na borda chama `herdr pane focus --current --direction <dir>` (verificado no `herdr 0.9.5`) ou `tmux select-pane`. |
| **Live Server** | `vim.ui.open` | Feature flag opcional em Rust (`tokio` + `axum` + SSE em loopback + `notify` recursivo, corrigindo o bug do Linux no `live-server.nvim`). |

---

## 3. Ponte Assíncrona Rust ↔ Neovim (`mlua` + `eventfd`)

Escolhido o padrão **fila limitada em Rust + Linux `eventfd` observado por `vim.uv.new_poll`**:
- **Zero wakeups periódicos** em idle (diferente de timer polling).
- **Zero acoplamento à ABI interna do Neovim** (linka só contra LuaJIT 2.1 estável via `mlua = { version = "=0.11.6", features = ["module", "luajit"] }`, carregado via `package.loadlib(abs_path, "luaopen_weld_nvim")`).
- **Fluxo seguro de threads:**
  1. Lua chama `submit`/`cancel`/`drain`/`shutdown` passando snapshots/IDs owned. Workers Rust **nunca** tocam no estado Lua.
  2. Ao publicar um lote na fila (`crossbeam-channel` bounded), o worker sinaliza o `eventfd` (`EFD_NONBLOCK | EFD_CLOEXEC` via `rustix`).
  3. O callback rápido de `vim.uv.new_poll` pausa o watcher e chama `vim.schedule`.
  4. Na main loop do Neovim, o callback lê/limpa o `eventfd` **antes** de drenar um lote limitado por tempo; se restar item, agenda outro drain; quando esvaziar, rearma o poll.
  5. Antes de aplicar qualquer efeito no buffer, valida `generation` do request, `nvim_buf_is_valid` e `changedtick`.
- **Contenção de falhas e shutdown limpo:**
  - `panic = "unwind"` + `std::panic::catch_unwind` em **todo** export Lua, init de módulo, callback e job worker → erros viram erro Lua/job estruturado, nunca derrubam o Neovim.
  - No `VimLeavePre`: invalida callbacks, cancela jobs, fecha poll handle, libera FD sem dar `join()` bloqueante na thread do editor.

---

## 4. Estrutura do Workspace Cargo & Crates

```text
weld/
├── Cargo.toml                  # workspace (resolver = "2", panic = "unwind")
├── Cargo.lock                  # commitado (builds com --locked)
├── mise.toml                   # rust = "stable"
├── crates/
│   ├── weld-core/            # Rust puro (zero deps Neovim, 100% testável com cargo test)
│   │   └── deps: nucleo-matcher, ignore, grep-searcher, grep-regex, serde, serde_json, toml, tempfile
│   │       (opcionais por feature: frizbee, gix, notify, tokio+axum+tower-http para live-server)
│   └── weld-nvim/            # cdylib (mlua =0.11.6 luajit, rustix eventfd, crossbeam-channel, thread pool)
├── lua/weld/                 # casca fina: shim loader, async drain, keymaps, autocmds, UI floats
├── nvim-config/                # config standalone para testar com `NVIM_APPNAME=weld nvim`
└── docs/
    ├── 01-lazyvim-native-inventory.md
    └── 02-architecture-and-roadmap.md
```

---

## 5. Migração Strangler Fig (Sem Quebrar Seu Setup Atual)

1. **Perfil isolado em paralelo:** testar tudo via `NVIM_APPNAME=weld nvim` (config/data/state/cache isolados do LazyVim).
2. **Fase 1 — Base nativa + ponte Rust validada:** options/keymaps/autocmds do LazyVim + LSP (`vim.lsp.config`) + diagnósticos + Tree-sitter + comentários/snippets + OSC 52 + `herdr`/tmux + Copilot nativo (`vim.lsp.inline_completion`) + tema transparente/Omarchy + `.so` Rust carregando com `eventfd` + `vim.uv.new_poll`.
3. **Fase 2 — Módulos read-only em Rust:** file picker (`nucleo` + `ignore`), live grep (`grep-searcher`), file explorer, TODOs e painel de diagnósticos/símbolos.
4. **Fase 3 — Escritas & Completion:** search & replace atômico, file ops no explorer (com rename LSP), git signs/hunks, format-on-save/lint runner e ranking/completion unificado em Rust.
5. **Fase 4 — Micro-UX final & Corte do LazyVim:** harpoon, sessões, flash, autopair, which-key, statusline, `mini.ai`, `render-markdown`, live-server opcional → trocar `~/.config/nvim` pro perfil puro e remover `lazy.nvim`/`LazyVim`.
