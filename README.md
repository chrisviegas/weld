# weld

Um único plugin em **Rust** (`cdylib` via `mlua` + `eventfd`) sobre **Neovim puro (0.12.6+)** que substitui o LazyVim e toda a colcha de retalhos de 65 plugins por um núcleo unificado, multi-thread e de baixíssima manutenção.

## Estrutura

- `crates/weld-core` — Rust puro (zero deps do Neovim): fuzzy ranking (`nucleo-matcher`), file walker (`ignore`), grep (`grep-searcher` + `grep-regex`), futuramente git, persistência e runners.
- `crates/weld-nvim` — `cdylib` (`mlua =0.11.6` com `luajit`), pool de threads + Linux `eventfd` observado via `vim.uv.new_poll` e `catch_unwind` em todas as fronteiras FFI.
- `lua/weld/` — casca fina: shim loader, drain assíncrono, opções/autocmds/keymaps nativos (paridade LazyVim + overrides pessoais) e UI.
- `nvim-config/init.lua` — config standalone sem `lazy.nvim` nem `LazyVim`.
- `docs/` — [01-lazyvim-native-inventory.md](docs/01-lazyvim-native-inventory.md) e [02-architecture-and-roadmap.md](docs/02-architecture-and-roadmap.md).

## Build & Teste

```bash
# Testes unitários do core em Rust
mise exec -- cargo test --workspace

# Compilar a biblioteca nativa libweld_nvim.so
mise exec -- cargo build --release

# Abrir Neovim puro com weld (sem mexer no seu ~/.config/nvim atual)
nvim -u /home/viegas/Work/weld/nvim-config/init.lua
```
