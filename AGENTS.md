# AGENTS.md — weld

## Objetivo do Projeto
Substituir LazyVim + 65 plugins externos por **Neovim puro (0.12.6+)** + **um único plugin unificado em Rust (`weld`)**, preservando 100% da memória muscular (options, autocmds, keymaps e fluxos catalogados em `docs/01-lazyvim-native-inventory.md`).

## Invariantes Arquiteturais (Não Quebrar)
1. **Nunca usar `nvim-oxi`:** manter `mlua = "=0.11.6"` com `features = ["module", "luajit"]` para estabilidade de ABI entre versões do Neovim.
2. **Nunca abortar o processo do Neovim:** manter `panic = "unwind"` no `Cargo.toml` e `std::panic::catch_unwind` em toda função exportada para Lua e em todo worker Rust.
3. **Workers Rust nunca tocam em estado Lua:** toda comunicação volta por fila bounded (`crossbeam-channel`) + Linux `eventfd` observado via `vim.uv.new_poll` e drenado na main loop via `vim.schedule`.
4. **Core desacoplado:** lógica de domínio fica em `crates/weld-core` (zero dependência de `mlua`/Neovim) com testes unitários (`cargo test -p weld-core`).
5. **Reaproveitar Neovim nativo sempre que for bom:** `vim.lsp.config`, `vim.lsp.inline_completion`, `vim.diagnostic`, `vim.treesitter`, `vim.snippet`, `gc`/`gcc`, `vim.ui.clipboard.osc52`.

## Critério de Paridade
- **Portar tudo:** comportamento do LazyVim, dos plugins e das customizações do usuário. "Existe, mas se comporta diferente" conta como falta.
- A referência é o **LazyVim real**, rodando ao lado (`~/.config/nvim`, fontes em `~/.local/share/nvim/lazy/<plugin>`), não a memória nem a documentação. Compare as duas telas em tmux.
- Fora por decisão do usuário: bufferline, DBUI, telas do Lazy/Mason, changelog do LazyVim, vim-be-good.
- Código adaptado de plugin leva o cabeçalho `-- Derived from <plugin> (<licença>, <autor>)`. `diffview.nvim` é GPL-3: nunca copiar, só reimplementar pelo comportamento.

## Onde Trabalhar
- Nunca editar nem commitar no checkout principal. Use uma worktree em `.worktrees/<slug>`.
- `lua/weld/native.lua` carrega `<raiz da worktree>/target/release/libweld_nvim.so`: cada worktree precisa do seu próprio `cargo build --release`.

## Área de Transferência (Regra Dura)
Neovim de teste **nunca** escreve no clipboard do sistema (a config usa `unnamedplus`, então todo `y`/`d` iria para lá).
- Teste no repositório: carregar `tests/clipboard.lua` (clipboard em memória) antes de qualquer tecla.
- Teste manual em tmux: pôr `wl-copy`, `wl-paste`, `xclip` e `xsel` falsos na frente do `PATH`.

## Orquestração de Modelos (Preferência do Usuário)
- Frentes paralelas em **Claude Opus 5.6, esforço high**, uma worktree por frente. **Sem Codex.**

## Comandos Essenciais
- `mise exec -- cargo test --workspace`
- `mise exec -- cargo build --release`
- `tests/run.sh` roda todas as suítes com estado e clipboard isolados; `tests/run.sh core ui` roda só essas. `parity` compara mapas, opções e servidores LSP com o que foi gravado do LazyVim real (`tests/fixtures/lazyvim`)
- `nvim -u nvim-config/init.lua` abre o editor desta worktree
