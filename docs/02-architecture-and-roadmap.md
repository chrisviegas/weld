# 02 — Technical Architecture: Native Neovim 0.12.6 + One Rust Plugin

Findings from a local audit of the Neovim `0.12.6` runtime (LuaJIT `2.1.1795877850`, libuv `1.53.0`), of `blink.cmp`'s `mlua` bridge, and of a smoke test of `eventfd` + `vim.uv.new_poll`.

---

## 1. Architectural Principle

- **Plain Neovim** owns: buffers, undo, windows/splits, rendering, the base LSP protocol, base Tree-sitter, `vim.diagnostic`, `vim.snippet`, `gc`/`gcc`, OSC 52.
- **One Rust `cdylib` (`mlua` `luajit`)** owns: search/indexing, fuzzy ranking, parallel grep/replace, file scanning/watching, the git engine, persistence (bookmarks/sessions), parallel runners and optional services (live server).
- **A thin Lua shell (`lua/weld/`)** owns: keymaps (LazyVim parity + the user's customizations), autocmds, the UI of floats/statusline, and the translation between editor state and Rust jobs.

---

## 2. Matrix: Native Neovim 0.12.6 vs. Our Own

| Area | Reused from Neovim 0.12.6 | What the Rust/Lua plugin builds |
|---|---|---|
| **LSP & Inlay Hints** | `vim.lsp.config`, `vim.lsp.enable`, `LspAttach`, `client:supports_method`, `vim.lsp.inlay_hint.enable`, `vim.lsp.buf.*` | Lean presets in `lsp/*.lua`, only for the ~14 servers in use (cmd, root markers, settings). Turns `documentHighlight` off on `LspAttach`, as the user's config does. |
| **Diagnostics** | `vim.diagnostic.config/get/set/jump/open_float/setqflist`, `DiagnosticChanged` | External linters publish in their own namespaces; the problems panel (Trouble-like) reads straight from `vim.diagnostic.get`. |
| **Tree-sitter** | `vim.treesitter.start`, `language.add/register`, `foldexpr`, `select()`, `query.get` | Reuses `.so` parsers and `.scm` queries pinned together: weld installs parsers in `stdpath("data")/weld/treesitter` and only reads the `site` folder it shares with LazyVim, whose queries need other revisions; textobjects (`af`/`if`, `ac`/`ic`, `ao`/`io`, etc.) and `]f`/`[f`, `]c`/`[c`, `]a`/`[a` on top of `query.get`. |
| **Comments & Snippets** | Native `gc`/`gcc`/`'commentstring'`; `vim.snippet.expand/jump/active/stop` | Fast loading/discovery of snippet catalogs in Rust; expansion and tabstops stay 100% in the native `vim.snippet`. |
| **Completion** | `vim.lsp.completion.enable/get`, `complete()`, `cmp`/`convert` hooks | First on top of native completion, with ranking/frecency/indexing (buffer/path/snippets) in Rust; before a custom unified menu, cover `itemDefaults`, `resolve`, `additionalTextEdits`, UTF-16 offsets and snippets. |
| **Copilot (Inline AI)** | **`vim.lsp.inline_completion.enable/get/select`** (native in 0.12.6!) | Set up `copilot-language-server --stdio`, the sign-in flow and the `<leader>ac` toggle (OFF by default), coordinating `<Tab>` with the completion popup and snippets. |
| **Picker, Grep & Replace** | `nvim_open_win`, quickfix, `vim.ui.select/input` | File streaming (`ignore`), ranking (`nucleo-matcher`) and grep (`grep-searcher`/`grep-regex`) on Rust threads; replace with a byte-range preview, `changedtick`/content validation and atomic writes (`tempfile`). |
| **File Explorer** | `vim.fs.dir/root`, `vim.ui.open` | Cancelable listing + watcher/invalidation in Rust; tree, preview and mutations in Lua (sending `workspace/willRenameFiles`/`didRenameFiles` to the LSP). |
| **Git Signs & Hunks** | `vim.text.diff(..., { result_type = 'indices' })`, `nvim_buf_attach`, extmarks | Git plumbing/index (or `gix`) with separate staged/unstaged baselines, a diff against the live buffer (unsaved edits included) and context validation before staging a hunk. Everything else about Git: the git page (`lua/weld/git/home.lua`). |
| **Format & Lint** | `vim.lsp.buf.format`, `vim.system`, `vim.diagnostic.set` | Routing by filetype/root (one owner per buffer), format on save with a snapshot + short timeout; asynchronous lint (`golangci-lint --allow-parallel-runners`, `hadolint`, `shellcheck`, `sqlfluff`, `markdownlint-cli2`) that drops stale results. |
| **Editing Micro-UX** | `vim.keymap.set` (`expr`), `nvim_buf_set_text`, extmarks, jumplist | Contextual autopairs through TS, `mini.ai` textobjects, Flash labels with extmarks, Better Escape (`jj`) with a local timeout. Test undo, macros and `.` repeat. |
| **Statusline / UI / Notifications** | `'statusline'`, `'statuscolumn'`, `vim.notify`, `vim.ui.input` | Light statusline/statuscolumn in Lua reading cached state; avoid depending on the experimental `vim.ui_attach` by default (the floating cmdline stays optional, behind a flag). |
| **Harpoon / Sessions / Trouble / TODOs** | `:mksession`, ShaDa, `vim.diagnostic.get`, `documentSymbol` | Ordered bookmarks per project and metadata persisted in Rust; TODOs fed by the same grep engine. |
| **Omarchy Theme & Transparency** | `:colorscheme`, `ColorScheme`, `nvim_set_hl`, `vim.uv.new_fs_event` | A watch on the theme's parent directory (for atomic swaps) with a debounce + transparency and `ColorColumn` applied again on `ColorScheme`. |
| **OSC 52 & Pane Navigation** | `vim.ui.clipboard.osc52`, `wincmd`, `vim.system` | Tries `wincmd` first; at the edge calls `herdr pane focus --current --direction <dir>` (checked on `herdr 0.9.5`) or `tmux select-pane`. |
| **Live Server** | `vim.ui.open` | Optional feature flag in Rust (`tokio` + `axum` + SSE on loopback + recursive `notify`, fixing the Linux bug of `live-server.nvim`). |

---

## 3. Asynchronous Bridge Rust ↔ Neovim (`mlua` + `eventfd`)

The pattern chosen is a **bounded queue in Rust + a Linux `eventfd` watched by `vim.uv.new_poll`**:
- **No periodic wakeups** when idle (unlike timer polling).
- **No coupling to Neovim's internal ABI** (it links only against the stable LuaJIT 2.1 through `mlua = { version = "=0.11.6", features = ["module", "luajit"] }`, loaded with `package.loadlib(abs_path, "luaopen_weld_nvim")`).
- **Safe flow between threads:**
  1. Lua calls `submit`/`cancel`/`drain`/`shutdown` with owned snapshots/IDs. Rust workers **never** touch Lua state.
  2. After publishing a batch in the queue (bounded `crossbeam-channel`), the worker signals the `eventfd` (`EFD_NONBLOCK | EFD_CLOEXEC` through `rustix`).
  3. The fast `vim.uv.new_poll` callback pauses the watcher and calls `vim.schedule`.
  4. On Neovim's main loop, the callback reads/clears the `eventfd` **before** draining a time-limited batch; if items remain, it schedules another drain; once empty, it arms the poll again.
  5. Before any effect on a buffer, it checks the request's `generation`, `nvim_buf_is_valid` and `changedtick`.
- **Failure containment and clean shutdown:**
  - `panic = "unwind"` + `std::panic::catch_unwind` in **every** Lua export, module init, callback and job worker → failures become a structured Lua/job error and never take Neovim down.
  - On `VimLeavePre`: invalidates callbacks, cancels jobs, closes the poll handle and frees the FD without a blocking `join()` on the editor's thread.

---

## 4. Cargo Workspace & Crates

```text
weld/
├── Cargo.toml                  # workspace (resolver = "2", panic = "unwind")
├── Cargo.lock                  # committed (builds use --locked)
├── mise.toml                   # rust = "stable"
├── crates/
│   ├── weld-core/              # pure Rust (no Neovim dependency, 100% testable with cargo test)
│   │   └── deps: nucleo-matcher, ignore, grep-searcher, grep-regex, serde, serde_json, toml, tempfile
│   │       (optional by feature: frizbee, gix, notify, tokio+axum+tower-http for the live server)
│   └── weld-nvim/              # cdylib (mlua =0.11.6 luajit, rustix eventfd, crossbeam-channel, thread pool)
├── lua/weld/                   # thin shell: shim loader, async drain, keymaps, autocmds, UI floats
├── nvim-config/                # standalone config, also for `NVIM_APPNAME=weld nvim`
└── docs/
    ├── 01-lazyvim-native-inventory.md
    └── 02-architecture-and-roadmap.md
```

---

## 5. Strangler Fig Migration (Without Breaking the Existing Setup)

1. **Isolated profile side by side:** test everything with `NVIM_APPNAME=weld nvim` (config/data/state/cache apart from LazyVim).
2. **Phase 1 — Native base + a proven Rust bridge:** LazyVim's options/keymaps/autocmds + LSP (`vim.lsp.config`) + diagnostics + Tree-sitter + comments/snippets + OSC 52 + `herdr`/tmux + native Copilot (`vim.lsp.inline_completion`) + transparent/Omarchy theme + the Rust `.so` loading with `eventfd` + `vim.uv.new_poll`.
3. **Phase 2 — Read-only modules in Rust:** file picker (`nucleo` + `ignore`), live grep (`grep-searcher`), file explorer, TODOs and the diagnostics/symbols panel.
4. **Phase 3 — Writes & Completion:** atomic search & replace, file operations in the explorer (with LSP rename), git signs/hunks, format-on-save/lint runner and unified ranking/completion in Rust.
5. **Phase 4 — Final micro-UX & cutting LazyVim:** harpoon, sessions, flash, autopair, which-key, statusline, `mini.ai`, `render-markdown`, optional live server → switch `~/.config/nvim` to the plain profile and remove `lazy.nvim`/`LazyVim`.
