# weld

Um único plugin unificado em **Rust** (`cdylib` via `mlua =0.11.6` + Linux `eventfd`) sobre **Neovim 0.12.6 puro** — substituindo LazyVim e 65 plugins externos com paridade de memória muscular, tema nativo Omarchy com hot-reload e startup em ~30ms.

## Arquitetura (Hot Paths em Rust + Casca Lua Fina)

- **`crates/weld-core`** — Rust puro (zero deps do Neovim, 100% testável com `cargo test`):
  - **File Walker & Fuzzy Ranker**: `ignore` + `nucleo-matcher` com posições UTF-8 exatas.
  - **Live Grep & Atomic Search/Replace**: `grep-searcher` + `grep-regex` + `globset` + capturas regex `$1` + persistência atômica via `tempfile`.
  - **Linter Worker & Native JSON Parsers**: execução off-main-thread + parsers `serde_json`/texto para `golangci-lint`, `shellcheck`, `hadolint`, `sqlfluff` e `markdownlint-cli2`.
  - **Omarchy Theme Engine**: parser nativo de `colors.toml` + luminância sRGB + color blending.
  - **Explorer & Git Plumbing**: `list_dir` nativo, `git_status_tree` assíncrono, leitor `.git/HEAD` (com worktrees) e scanner rápido de `TODO`/`FIXME`/`HACK`/`NOTE`/`WARN`/`PERF`.
  - **Atomic Store**: persistência atômica via `tempfile` + `sync_all` + `persist` (usada pelo Harpoon).
- **`crates/weld-nvim`** — `cdylib` (`mlua =0.11.6` LuaJIT), pool bounded de workers (`crossbeam-channel`) + Linux `eventfd` observado via `vim.uv.new_poll`, com `panic = "unwind"` e `catch_unwind` em todas as fronteiras FFI.
- **`lsp/`** — 19 configs nativas `vim.lsp.config` (18 servidores da stack + `copilot`) sem `nvim-lspconfig`.
- **`queries/`** — queries `textobjects.scm` próprias para 14 linguagens sobre `vim.treesitter` nativo.
- **`lua/weld/`** — casca Lua coesa e integrada visualmente:
  - Visual: `theme.lua` (Omarchy + transparência), `statusline.lua`, `statuscolumn.lua`, `ui.lua` (`vim.ui.input`, `vim.ui.select` fuzzy Rust, toasts `vim.notify`), `dashboard.lua`, `visuals.lua` (hex color swatches + markdown polish).
  - Edição & Código: `lsp.lua`, `root.lua`, `treesitter.lua`, `copilot.lua` (`vim.lsp.inline_completion`, OFF por padrão), `editing.lua` (`jj`, autopairs, TS autotag, `vim.lsp.completion`), `format.lua`, `lint.lua`.
  - Navegação & Ferramentas: `picker/`, `replace.lua`, `explorer.lua`, `git.lua`, `terminal.lua`, `harpoon.lua`, `sessions.lua`, `trouble.lua`, `flash.lua`, `whichkey.lua`, `venv.lua`, `liveserver.lua`, `bufs.lua`, `toggles.lua`.
- **`nvim-config/init.lua`** — config standalone sem `lazy.nvim` nem `LazyVim`.
- **`docs/`** — [01-lazyvim-native-inventory.md](docs/01-lazyvim-native-inventory.md) e [02-architecture-and-roadmap.md](docs/02-architecture-and-roadmap.md).

## Build, Teste & Uso

```bash
# 1. Testes unitários do core em Rust
mise exec -- cargo test --workspace

# 2. Compilar a biblioteca nativa libweld_nvim.so
mise exec -- cargo build --release

# 3. Rodar a suíte headless completa no Neovim 0.12.6
nvim --headless -u /home/viegas/Work/weld/nvim-config/init.lua \
  --cmd 'set columns=120 lines=40' \
  "+luafile /home/viegas/Work/weld/tests/smoke.lua" +qa!

# 4. Abrir Neovim puro com weld (sem mexer no seu ~/.config/nvim atual)
nvim -u /home/viegas/Work/weld/nvim-config/init.lua

# Opcional — perfil isolado com NVIM_APPNAME:
ln -s /home/viegas/Work/weld/nvim-config ~/.config/weld
NVIM_APPNAME=weld nvim
```
