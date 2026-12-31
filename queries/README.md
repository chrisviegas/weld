Vendored queries (Apache-2.0, see LICENSE):

- everything except `textobjects.scm`: nvim-treesitter `ac130d8d0b6bbcd7e1bb77c350790739557b224b` (`runtime/queries`), the same revision as `lua/weld/treesitter/parsers.lua`
- except those of the languages LazyVim installs: `bd2f04e914c14758628908b07439165861055615`, whose parsers are at the same revision for all of them but `vim`, left at the first one
- `textobjects.scm`: nvim-treesitter-textobjects `5c7b0263797dfd1bd6202f2b219f3b53a80b2187`

Local changes: `sql/textobjects.scm` is weld's own; blocks marked "Added by weld" in `lua/` and `markdown/`.
Update queries and parser revisions together: a query only fits the parser revision it was written for.
