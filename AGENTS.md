# AGENTS.md — weld

## Goal
Replace LazyVim + 65 external plugins with **plain Neovim (0.12.6+)** + **one unified Rust plugin (`weld`)**, keeping 100% of the muscle memory (options, autocmds, keymaps and workflows listed in `docs/01-lazyvim-native-inventory.md`).

## Language
Everything in the repository is written in **English**: docs, comments, commit messages, interface text.

## Architectural Invariants (Do Not Break)
1. **Never use `nvim-oxi`:** keep `mlua = "=0.11.6"` with `features = ["module", "luajit"]`, for a stable ABI across Neovim versions.
2. **Never abort the Neovim process:** keep `panic = "unwind"` in `Cargo.toml` and `std::panic::catch_unwind` in every function exported to Lua and in every Rust worker.
3. **Rust workers never touch Lua state:** everything comes back through a bounded queue (`crossbeam-channel`) + a Linux `eventfd` watched with `vim.uv.new_poll` and drained on the main loop with `vim.schedule`.
4. **Decoupled core:** domain logic lives in `crates/weld-core` (no dependency on `mlua` or Neovim), with unit tests (`cargo test -p weld-core`).
5. **Reuse native Neovim whenever it is good:** `vim.lsp.config`, `vim.lsp.inline_completion`, `vim.diagnostic`, `vim.treesitter`, `vim.snippet`, `gc`/`gcc`, `vim.ui.clipboard.osc52`.

## Parity
- **Port everything:** the behavior of LazyVim, of its plugins and of the user's customizations. "It exists but behaves differently" counts as missing.
- The reference is the **real LazyVim** running side by side, not memory or documentation: the configuration `install.sh --default` put aside (`~/.config/nvim.before-weld-*`), with its sources in `~/.local/share/nvim/lazy/<plugin>`. Compare both screens in tmux.
- Left out by the user's decision: bufferline, DBUI, the Lazy/Mason screens, the LazyVim changelog, vim-be-good.
- Code adapted from a plugin carries the header `-- Derived from <plugin> (<license>, <author>)`. `diffview.nvim` is GPL-3: never copy it, only reimplement its behavior.

## Where to Work
- Never edit or commit in the main checkout. Use a worktree in `.worktrees/<slug>`.
- Always remove the worktree (`git worktree remove .worktrees/<slug>`) and delete its merged branch right after its changes are merged into `main`.
- `lua/weld/native.lua` loads `<worktree root>/target/release/libweld_nvim.so`: each worktree needs its own `cargo build --release`.

## Clipboard (Hard Rule)
A Neovim under test **never** writes to the system clipboard (the configuration uses `unnamedplus`, so every `y`/`d` would go there).
- Tests in the repository: load `tests/clipboard.lua` (an in-memory clipboard) before any key.
- Manual tests in tmux: put fake `wl-copy`, `wl-paste`, `xclip` and `xsel` first in `PATH`.

## Model Orchestration (User Preference)
- Parallel work goes to **Claude Opus 5.6, high effort**, one worktree each. **No Codex.**

## Essential Commands
- `mise exec -- cargo test --workspace`
- `mise exec -- cargo build --release`
- `tests/run.sh` runs every suite with isolated state and clipboard; `tests/run.sh core ui` runs only those. `parity` compares keymaps, options and LSP servers with what was recorded from the real LazyVim (`tests/fixtures/lazyvim`)
- `nvim -u nvim-config/init.lua` opens this worktree's editor
