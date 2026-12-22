# AGENTS.md — weld

## Objetivo do Projeto
Substituir LazyVim + 65 plugins externos por **Neovim puro (0.12.6+)** + **um único plugin unificado em Rust (`weld`)**, preservando 100% da memória muscular (options, autocmds, keymaps e fluxos catalogados em `docs/01-lazyvim-native-inventory.md`).

## Invariantes Arquiteturais (Não Quebrar)
1. **Nunca usar `nvim-oxi`:** manter `mlua = "=0.11.6"` com `features = ["module", "luajit"]` para estabilidade de ABI entre versões do Neovim.
2. **Nunca abortar o processo do Neovim:** manter `panic = "unwind"` no `Cargo.toml` e `std::panic::catch_unwind` em toda função exportada para Lua e em todo worker Rust.
3. **Workers Rust nunca tocam em estado Lua:** toda comunicação volta por fila bounded (`crossbeam-channel`) + Linux `eventfd` observado via `vim.uv.new_poll` e drenado na main loop via `vim.schedule`.
4. **Core desacoplado:** lógica de domínio fica em `crates/weld-core` (zero dependência de `mlua`/Neovim) com testes unitários (`cargo test -p weld-core`).
5. **Reaproveitar Neovim nativo sempre que for bom:** `vim.lsp.config`, `vim.lsp.inline_completion`, `vim.diagnostic`, `vim.treesitter`, `vim.snippet`, `gc`/`gcc`, `vim.ui.clipboard.osc52`.

## Orquestração de Modelos (Preferência do Usuário)
- Balancear tarefas entre **Antigravity** e **GPT (`codex_2`)** sem desperdiçar cota (usar `reasoningEffort` adequado ao escopo, ex.: `medium` para design/revisão/módulos claros, `high` apenas para problemas complexos).

## Comandos Essenciais
- `mise exec -- cargo test --workspace`
- `mise exec -- cargo build --release`
- `nvim --headless -u nvim-config/init.lua "+lua print(require('weld.native').load().ping())" +qa`
