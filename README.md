<div align="center">

# weld

**All of Neovim, in one piece.**

Everything LazyVim does with 65 plugins, in a Rust core with a Lua shell,<br>
with a look of its own that follows the active theme.

![Neovim 0.12+](https://img.shields.io/badge/Neovim-0.12+-7dbfa8?style=flat-square&logo=neovim&logoColor=white&labelColor=282828)
![Rust](https://img.shields.io/badge/core-Rust-d65d0e?style=flat-square&logo=rust&logoColor=white&labelColor=282828)
![Linux](https://img.shields.io/badge/Linux-only-d8a657?style=flat-square&logo=linux&logoColor=white&labelColor=282828)

[Install](#install) · [Screens](#screens) · [Git](#git) · [Themes](#themes) · [Performance](#performance) · [Shortcuts](#shortcuts) · [Inside](#inside)

<img src="docs/images/hero.webp" alt="weld with a Rust file open, the status pill at the top and the file tree at the right" width="100%">

</div>

## Why

- **No plugin manager.** Nothing to sync, nothing that breaks on its own after an update. One `git pull` updates everything together.
- **The same fingers.** LazyVim's shortcuts, commands and behavior, checked against the real one.
- **Fast where it hurt.** The tree opens 4× faster, file search filters 3.6× faster, and a 45,000-line file no longer stalls. [See the numbers](#performance).
- **Calm.** One pill at the top, round panels, no lines and boxes everywhere. Colors come from whatever theme is active.
- **Leaves your setup alone.** Clone it, run one script, and get a `weld` command next to the `nvim` you already have.

<div align="center">
<img src="docs/images/demo.gif" alt="Finding a file, opening the shortcuts menu and the tree, reading a function's documentation and switching themes with the editor open" width="100%">
<br><sub>Search, shortcuts, tree, documentation, and switching themes with the editor open.</sub>
</div>

## Install

You need Linux, Neovim 0.12+ and Rust (or [mise](https://mise.jdx.dev)). Colors for more languages also need the `tree-sitter` CLI and a C compiler. Building takes about a minute.

```bash
git clone git@github.com:chrisviegas/weld.git ~/weld
~/weld/install.sh
```

That's it: `weld` opens ours, and the machine's own `nvim` stays as it was, with separate configuration, data and history.

To make `nvim` itself open weld, use `--default`. The old configuration is kept next to it under another name:

```bash
~/weld/install.sh --default
```

| To | Do this |
|---|---|
| Update | `git pull`, then `install.sh` again with the same option |
| See which servers and formatters are missing | `:checkhealth weld` |
| Change something on this machine only | `~/.config/weld/init.lua`, below weld's line (with `--default`, `~/.config/nvim/init.lua`) |
| Remove it | `rm -r ~/.config/weld ~/.local/{share,state}/weld ~/.cache/weld ~/.local/bin/weld ~/.local/bin/weld-git` |

Round corners are drawn in terminals that support kitty graphics, such as Ghostty and kitty, tmux included. Elsewhere they become `╭ ╮` outlines. You also need a [Nerd Font](https://www.nerdfonts.com).

## Screens

<table>
<tr>
<td width="50%"><img src="docs/images/search.webp" alt="File search with a preview"><br><b>Find</b> <kbd>Space</kbd> <kbd>Space</kbd><br><sub>Files, text, symbols, Git and more, with a preview beside them.</sub></td>
<td width="50%"><img src="docs/images/complete.webp" alt="Completion list with the documentation below it"><br><b>Complete</b><br><sub>LSP, snippets, paths and words, with their documentation.</sub></td>
</tr>
<tr>
<td><img src="docs/images/hover.webp" alt="A function's documentation in a round panel"><br><b>Read</b> <kbd>K</kbd><br><sub>Types and documentation without leaving the line.</sub></td>
<td><img src="docs/images/keys.webp" alt="Menu with the available shortcuts"><br><b>Remember</b> <kbd>Space</kbd><br><sub>Wait a moment and the menu shows what comes next.</sub></td>
</tr>
<tr>
<td colspan="2"><img src="docs/images/diff.webp" alt="A file's changes side by side, with the list of changed files at the left"><br><b>Compare</b> <code>:DiffviewOpen</code><br><sub>Changes side by side, and conflicts with the three versions in view.</sub></td>
</tr>
</table>

## Git

<kbd>Space</kbd> <kbd>g</kbd> <kbd>g</kbd> opens one page for everything: changes, branches, commits, stashes, worktrees and pull requests. The list is at the right, and at the left is the diff of what the cursor is on. From a terminal, `weld-git` opens the same page.

<img src="docs/images/git.webp" alt="The git page: changed and staged files at the right, the diff of the chosen one at the left" width="100%">

Its keys are Vim's. Counts, <kbd>V</kbd>, <kbd>y</kbd> <kbd>y</kbd>, <kbd>.</kbd>, <kbd>{</kbd> <kbd>}</kbd> and <kbd>]</kbd> <kbd>c</kbd> do what they do anywhere else. <kbd>g</kbd> <kbd>?</kbd> shows the rest.

| Key | What it does | Key | What it does |
|---|---|---|---|
| <kbd>s</kbd> / <kbd>u</kbd> / <kbd>x</kbd> | Stage / unstage / discard: files, a hunk or the selected lines | <kbd>u</kbd> / <kbd>Ctrl</kbd> <kbd>r</kbd> | Undo / redo a commit, switch, reset or rebase |
| <kbd>H</kbd> <kbd>L</kbd>, or <kbd>g</kbd> and a letter | Another list | <kbd>J</kbd> / <kbd>R</kbd> / <kbd>x</kbd> | Join / reword / drop commits |
| <kbd>Tab</kbd> | To the diff and back | <kbd>Alt</kbd> <kbd>j</kbd> <kbd>k</kbd> | Move a commit |
| <kbd>Enter</kbd> | Open, switch, go there | <kbd>c</kbd> <kbd>p</kbd> <kbd>P</kbd> <kbd>b</kbd> <kbd>r</kbd> … | Menus to commit, pull, push, branch, rebase |

`:Git` followed by any command runs it.

## Themes

No color is fixed: panels, pills and highlights are worked out from the active theme, dark or light. On [Omarchy](https://omarchy.org), changing the system theme changes the editor right away. Elsewhere, it follows your `:colorscheme`.

<table>
<tr>
<td width="50%"><img src="docs/images/theme-tokyo-night.webp" alt="weld in Tokyo Night"><br><sub>Tokyo Night</sub></td>
<td width="50%"><img src="docs/images/theme-catppuccin.webp" alt="weld in Catppuccin"><br><sub>Catppuccin</sub></td>
</tr>
<tr>
<td><img src="docs/images/theme-kanagawa.webp" alt="weld in Kanagawa"><br><sub>Kanagawa</sub></td>
<td><img src="docs/images/theme-rose-pine.webp" alt="weld in Rosé Pine Dawn, a light theme"><br><sub>Rosé Pine Dawn</sub></td>
</tr>
</table>

## Performance

Compared with the LazyVim setup it replaced: same files, same keys, same terminal. Times run from the key press until the result leaves Neovim.

<img src="docs/images/bench-speed.svg" alt="weld and LazyVim in milliseconds. Open a file with colors: 96 and 170. Markdown: 350 and 568. Tree: 52 and 210. Filter files: 28 and 101. Open the search: 59 and 90. Git signs: 472 and 1104. Neogit: 173 and 436." width="100%">

In a large file, the difference is in the stalls, the slowest keys out of every hundred:

<img src="docs/images/bench-typing.svg" alt="A file of 45,000 lines, 95th percentile, weld and LazyVim in milliseconds. Type a letter: 50 and 255. Scroll half a page: 10 and 245. Move down a line: 7.5 and 229." width="100%">

<details>
<summary><b>All results</b>, ties included</summary>
<br>

Median / 95th percentile, in milliseconds. Text search, blame and memory are practically the same.

| | LazyVim | weld | gain |
|---|--:|--:|--:|
| Open a file: text on screen | 154.4 / 173.0 | 94.7 / 118.3 | 1.6× |
| Open a file: colors | 170.1 / 283.6 | 95.9 / 129.2 | 1.8× |
| Open without a file: start screen | 68.8 / 83.5 | 53.2 / 67.7 | 1.3× |
| Open Markdown: rendered | 567.6 / 654.3 | 350.2 / 414.8 | 1.6× |
| Type: small file | 7.1 / 21.4 | 5.2 / 8.8 | 1.4× |
| Type: 45,000 lines | 24.0 / 254.7 | 15.7 / 49.8 | 1.5× |
| Type: large repository | 8.1 / 25.2 | 6.8 / 12.5 | 1.2× |
| `j`: small file | 4.2 / 6.1 | 3.3 / 5.0 | 1.3× |
| `j`: 45,000 lines | 39.3 / 229.5 | 3.5 / 7.5 | 11.2× |
| `j`: large repository | 4.5 / 8.6 | 3.7 / 5.9 | 1.2× |
| `<C-d>`: small file | 7.7 / 17.7 | 6.9 / 14.4 | 1.1× |
| `<C-d>`: 45,000 lines | 17.5 / 244.7 | 6.6 / 10.3 | 2.7× |
| `<C-d>`: large repository | 9.2 / 24.8 | 8.6 / 17.4 | 1.1× |
| `:e` another file | 55.9 / 88.1 | 43.5 / 79.7 | 1.3× |
| File search: open | 90.4 / 111.9 | 59.5 / 86.9 | 1.5× |
| File search: filter | 100.7 / 134.8 | 28.3 / 31.4 | 3.6× |
| Search text everywhere | 138.9 / 298.7 | 128.1 / 183.7 | 1.1× |
| File tree | 209.7 / 299.7 | 52.0 / 56.6 | 4.0× |
| Git signs on open | 1103.7 / 1439.2 | 472.2 / 488.5 | 2.3× |
| Blame over 300 commits | 202.8 / 227.9 | 201.0 / 234.7 | 1.0× |
| Neogit with 500 changes | 435.7 / 478.1 | 172.6 / 181.8 | 2.5× |
| Memory (MiB) | 170.6 / 170.9 | 164.5 / 166.2 | 1.0× |

Measured on 2026-12-22 at commit `bb5a228`, on a Ryzen 7 5700U with Neovim straight in the terminal. LazyVim is the personal setup weld replaced, with its own plugins. To run it again: `uv run bench/bench.py --json out.json`.

</details>

## Shortcuts

They are LazyVim's, with <kbd>Space</kbd> as the leader. The everyday ones:

| Shortcut | What it does | Shortcut | What it does |
|---|---|---|---|
| <kbd>Space</kbd> <kbd>Space</kbd> | Find files | <kbd>g</kbd> <kbd>d</kbd> / <kbd>g</kbd> <kbd>r</kbd> | Definition / references |
| <kbd>Space</kbd> <kbd>/</kbd> | Search text in the project | <kbd>K</kbd> | Documentation |
| <kbd>Space</kbd> <kbd>e</kbd> | File tree | <kbd>Space</kbd> <kbd>c</kbd> <kbd>a</kbd> / <kbd>c</kbd> <kbd>r</kbd> | Actions / rename |
| <kbd>Space</kbd> <kbd>s</kbd> <kbd>r</kbd> | Search and replace | <kbd>Space</kbd> <kbd>x</kbd> <kbd>x</kbd> | Errors and warnings |
| <kbd>Space</kbd> <kbd>H</kbd> / <kbd>h</kbd> | Mark a file / see marked files | <kbd>Space</kbd> <kbd>g</kbd> <kbd>g</kbd> / <kbd>g</kbd> <kbd>G</kbd> | [Git page](#git) / Lazygit |
| <kbd>s</kbd> | Jump anywhere on the screen | <kbd>Ctrl</kbd> <kbd>/</kbd> | Terminal |

The full list is in the [inventory](docs/01-lazyvim-native-inventory.md).

## Inside

Heavy work stays out of the way of your keys: file and text search, linters and Git status run in Rust, on other threads. The rest is Lua on top of what Neovim already has: LSP, tree-sitter, snippets and diagnostics.

```mermaid
flowchart LR
    K([key]) --> L["<b>lua/weld</b><br>shortcuts, screens, LSP"]
    L -- request --> R["<b>crates/weld-core</b><br>search, text, Git, linters"]
    R -- "queue + eventfd" --> L
    L --> S([screen])
    N["Neovim<br>LSP · tree-sitter · snippets"] <--> L
```

<details>
<summary><b>Where everything is</b></summary>
<br>

| Folder | What it holds |
|---|---|
| `crates/weld-core` | The logic in Rust, independent of Neovim: file search (`ignore`, `nucleo-matcher`), text search and replace (`grep-searcher`), linters, themes, tree, Git, atomic writes |
| `crates/weld-nvim` | The bridge to Neovim (`mlua`, LuaJIT): threads, queue and `eventfd`. An error in Rust never takes the editor down |
| `lua/weld` | Shortcuts, screens and tools. Tools load on first use |
| `lsp/` | 19 servers on the native `vim.lsp.config` |
| `queries/` | Tree-sitter colors and text objects for over 300 languages |
| `vendor/friendly-snippets` | Snippet catalog |
| `nvim-config/init.lua` | The entry point that `weld` and `nvim` load |
| `docs/` | [LazyVim inventory](docs/01-lazyvim-native-inventory.md), [architecture](docs/02-architecture-and-roadmap.md) and [layout in diagrams](docs/03-structure.html) |

</details>

## Development

```bash
mise exec -- cargo build --release          # libweld_nvim.so, one per worktree
nvim -u nvim-config/init.lua                # open this checkout without installing it
mise exec -- cargo test --workspace         # core tests
tests/run.sh                                # tests in Neovim; `tests/run.sh core ui` runs only those
uv run bench/bench.py --json out.json       # weld against LazyVim
uv run --with pyte bench/chart.py out.json  # redraw the charts above
```

## Credits

weld stands on the work of many people. Every adapted file says in its first line where it came from, with license and author. Special thanks to [LazyVim](https://github.com/LazyVim/LazyVim), [snacks](https://github.com/folke/snacks.nvim), [flash](https://github.com/folke/flash.nvim), [which-key](https://github.com/folke/which-key.nvim), [trouble](https://github.com/folke/trouble.nvim), [neogit](https://github.com/NeogitOrg/neogit), [gitsigns](https://github.com/lewis6991/gitsigns.nvim), [blink.cmp](https://github.com/saghen/blink.cmp), [nvim-treesitter](https://github.com/nvim-treesitter/nvim-treesitter) and [friendly-snippets](https://github.com/rafamadriz/friendly-snippets), and to [diffview](https://github.com/sindrets/diffview.nvim), whose behavior ours follows.
