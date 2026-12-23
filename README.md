# weld

Um único plugin unificado em **Rust** (`cdylib` via `mlua =0.11.6` + Linux `eventfd`) sobre **Neovim 0.12.6 puro** — substituindo LazyVim e 65 plugins externos com o mesmo comportamento, tema Omarchy com troca ao vivo.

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
- **`queries/`** — queries do `nvim-treesitter` (324 linguagens) e do `nvim-treesitter-textobjects` (80) sobre `vim.treesitter` nativo.
- **`vendor/friendly-snippets/`** — catálogo de snippets, sem depender da pasta do `lazy.nvim`.
- **`lua/weld/`** — porta o LazyVim e os plugins que ele usa. Cada arquivo adaptado diz na primeira linha de qual plugin veio, com licença e autor:
  - Visual: `theme.lua` (Omarchy com troca ao vivo: usa o plugin de tema que o `neovim.lua` do tema pede, já instalado ou clonado em `~/.local/share/nvim/weld/themes`), `theme/aether.lua` (temas gerados e reserva enquanto clona), `theme/lualine.lua` + `lua/lualine/themes` (cores de cada modo), `hl.lua` (grupos padrão), `statusline.lua` (a ilha, na tabline), `statuscolumn.lua`, `noice.lua`, `ui.lua` (notificações, `vim.ui.input`, `vim.ui.select`), `dashboard.lua`, `indent.lua`, `zen.lua`, `dim.lua`, `visuals.lua`.
  - Edição: `completion/`, `snippets.lua`, `copilot.lua` (desligado por padrão), `autopair.lua`, `autotag.lua`, `comments.lua`, `textobjects.lua`, `flash/`, `editing.lua`.
  - Código: `lsp.lua` + `lsp/`, `treesitter/`, `format.lua`, `lint.lua`, `schemastore.lua`, `venv.lua`.
  - Ferramentas: `picker/`, `explorer.lua`, `git/` (sinais, hunks, blame), `neogit/`, `diffview/`, `replace.lua`, `trouble.lua`, `todo.lua`, `harpoon.lua`, `sessions.lua`, `terminal.lua`, `scratch.lua`, `whichkey.lua`, `toggles.lua`, `liveserver.lua`, `mdpreview.lua`. `tools.lua` registra atalhos, comandos e gatilhos; cada ferramenta carrega no primeiro uso.
- **`nvim-config/init.lua`** — config standalone sem `lazy.nvim` nem `LazyVim`.
- **`docs/`** — [01-lazyvim-native-inventory.md](docs/01-lazyvim-native-inventory.md), [02-architecture-and-roadmap.md](docs/02-architecture-and-roadmap.md); [03-estrutura.html](docs/03-estrutura.html) mostra o repositório em diagramas.

## Instalar em qualquer máquina (Linux, Neovim 0.12+)

```bash
git clone <este repo> ~/weld && cd ~/weld
./install.sh             # cria o comando `weld`; o `nvim` que já está na máquina fica como está
./install.sh --default   # o próprio `nvim` passa a abrir o weld; a configuração antiga fica guardada ao lado
```

- Compila a parte em Rust com `mise` ou `cargo`. Depois de um `git pull`, rode de novo.
- `weld` tem perfil próprio (`NVIM_APPNAME=weld`): dados, histórico e parsers separados. Para tirar: `rm -r ~/.config/weld ~/.local/share/weld ~/.local/state/weld ~/.cache/weld ~/.local/bin/weld`.
- O que for só daquela máquina vai em `~/.config/weld/init.lua` (ou `~/.config/nvim/init.lua`), embaixo da linha do weld.
- `:checkhealth weld` diz quais servidores e formatadores faltam e como instalar cada um. Fora do Omarchy vale o `:colorscheme` que estiver ativo.
- Dentro de uma configuração que já existe: `vim.opt.rtp:prepend("~/weld")` e `require("weld").setup()`.

## Desenvolvimento

```bash
mise exec -- cargo test --workspace     # core em Rust
mise exec -- cargo build --release      # libweld_nvim.so (uma por worktree)
tests/run.sh                            # todas as suítes no Neovim; `tests/run.sh core ui` roda só essas
uv run bench/bench.py                   # weld contra o LazyVim
nvim -u nvim-config/init.lua            # abre este checkout sem instalar
```
