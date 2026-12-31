-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/config/sources.lua
-- `finder`, `preview` and `format` name a function: `vim_marks` is `marks` in source/vim.lua.
local M = {}

local both = { "n", "i" }

M.files = {
  finder = "files_files",
  show_empty = true,
  supports_live = true,
}

M.git_files = {
  finder = "git_files",
  show_empty = true,
}

M.grep = {
  finder = "files_grep",
  regex = true,
  show_empty = true,
  live = true,
  supports_live = true,
}

M.grep_buffers = {
  finder = "files_grep",
  live = true,
  buffers = true,
  supports_live = true,
}

M.grep_word = {
  finder = "files_grep",
  regex = false,
  word = true,
  search = function(picker)
    return picker:word()
  end,
  live = false,
  supports_live = true,
}

M.todo_comments = {
  finder = "files_grep",
  live = false,
  supports_live = true,
  search = function(picker)
    return require("weld.todo").search_regex(picker.opts.keywords)
  end,
  format = function(...)
    return require("weld.todo").source.format(...)
  end,
  preview = function(ctx)
    return require("weld.todo").source.preview(ctx)
  end,
}

M.buffers = {
  finder = "files_buffers",
  format = "buffer",
  win = {
    input = { keys = { ["<c-x>"] = { "bufdelete", mode = both } } },
    list = { keys = { ["dd"] = "bufdelete" } },
  },
}

M.recent = {
  finder = "files_recent",
  filter = {
    paths = {
      [vim.fn.stdpath("data")] = false,
      [vim.fn.stdpath("cache")] = false,
      [vim.fn.stdpath("state")] = false,
    },
  },
}

M.projects = {
  finder = "files_projects",
  dev = { "~/dev", "~/projects" },
  patterns = { ".git", "_darcs", ".hg", ".bzr", ".svn", "package.json", "Makefile" },
  confirm = "load_session",
  matcher = { sort_empty = true },
  sort = "score",
  actions = {
    new_tab = function(picker)
      vim.cmd("tabnew")
      vim.notify("New tab opened")
      picker:close()
      require("weld.picker").projects()
    end,
  },
  win = {
    preview = { minimal = true },
    input = {
      keys = {
        -- every action first changes the directory of the tab page to the project
        ["<c-e>"] = { { "tcd", "picker_explorer" }, mode = both },
        ["<c-f>"] = { { "tcd", "picker_files" }, mode = both },
        ["<c-g>"] = { { "tcd", "picker_grep" }, mode = both },
        ["<c-r>"] = { { "tcd", "picker_recent" }, mode = both },
        ["<c-w>"] = { "tcd", mode = both },
        ["<c-t>"] = { "new_tab", mode = both },
      },
    },
  },
}

local git_change_keys = {
  input = {
    keys = {
      ["<Tab>"] = { "git_stage", mode = both },
      ["<c-r>"] = { "git_restore", mode = both },
    },
  },
}

M.git_status = {
  finder = "git_status",
  format = "git_status",
  preview = "git_status",
  win = git_change_keys,
}

M.git_diff = {
  finder = "git_diff",
  format = "git_status",
  preview = "diff",
  group = false,
  sort = "score",
  win = git_change_keys,
}

M.git_stash = {
  finder = "git_stash",
  format = "git_stash",
  preview = "git_stash",
  confirm = "git_stash_apply",
}

M.git_log = {
  finder = "git_log",
  format = "git_log",
  preview = "git_show",
  confirm = "git_checkout",
  supports_live = true,
  sort = "score",
}

M.git_log_file = vim.tbl_extend("force", M.git_log, { current_file = true, follow = true, supports_live = false })
M.git_log_line = vim.tbl_extend("force", M.git_log, { current_line = true, follow = true, supports_live = false })

M.gh_issue = {
  title = "  Issues",
  finder = "gh_issue",
  format = "gh_format",
  preview = "gh_preview",
  sort = "score",
  live = true,
  supports_live = true,
  confirm = "gh_actions",
  win = {
    input = {
      keys = {
        ["<a-b>"] = { "gh_browse", mode = both },
        ["<c-y>"] = { "gh_yank", mode = both },
      },
    },
    list = { keys = { ["y"] = { "gh_yank", mode = { "n", "x" } } } },
  },
}

M.gh_pr = vim.tbl_extend("force", M.gh_issue, { title = "  Pull Requests", finder = "gh_pr" })

M.gh_diff = {
  title = "  Pull Request Diff",
  finder = "gh_diff",
  format = "git_status",
  preview = "diff",
  sort = "index",
}

local kinds = {
  "Class",
  "Constructor",
  "Enum",
  "Field",
  "Function",
  "Interface",
  "Method",
  "Module",
  "Namespace",
  "Package",
  "Property",
  "Struct",
  "Trait",
}

M.lsp_symbols = {
  finder = "lsp_symbols",
  format = "lsp_symbol",
  tree = true,
  filter = {
    default = kinds,
    markdown = true,
    help = true,
    -- luals uses packages for control flow structures
    lua = vim.tbl_filter(function(kind)
      return kind ~= "Package"
    end, kinds),
  },
}

M.lsp_workspace_symbols = vim.tbl_extend("force", M.lsp_symbols, {
  workspace = true,
  tree = false,
  live = true,
  supports_live = true,
})

M.lsp_incoming_calls = {
  finder = "lsp_incoming_calls",
  format = "lsp_symbol",
  workspace = true, -- show the file
  auto_confirm = true,
  jump = { tagstack = true, reuse_win = true },
}

M.lsp_outgoing_calls = vim.tbl_extend("force", M.lsp_incoming_calls, { finder = "lsp_outgoing_calls" })

M.diagnostics = {
  finder = "vim_diagnostics",
  format = "diagnostic",
  order = { "is_current", "is_cwd", "severity", "file", "lnum" },
  sort = "index",
  filter = { cwd = true },
}

M.diagnostics_buffer = {
  finder = "vim_diagnostics",
  format = "diagnostic",
  order = { "severity", "file", "lnum" },
  sort = "index",
  filter = { buf = true },
}

M.qflist = {
  finder = "vim_qf",
}

M.loclist = {
  finder = "vim_qf",
  loclist = true,
  main = { current = true },
}

M.lines = {
  finder = "vim_lines",
  format = "lines",
  layout = { preview = "main", preset = "ivy" },
  jump = { match = true },
  main = { current = true },
  sort = "score",
  on_show = function(picker)
    local cursor = vim.api.nvim_win_get_cursor(picker.main)
    local info = vim.api.nvim_win_call(picker.main, vim.fn.winsaveview)
    picker.list:view(cursor[1], info.topline)
    picker:show_preview()
  end,
}

M.help = {
  finder = "vim_help",
  format = "text",
  previewers = { file = { ft = "help" } },
  win = { preview = { minimal = true } },
  confirm = "help",
}

M.man = {
  finder = "vim_man",
  format = "man",
  preview = "man",
  confirm = function(picker, item, action)
    picker:close()
    if item then
      vim.schedule(function()
        local mods = action.cmd == "vsplit" and "vert " or action.cmd == "tab" and "tab " or ""
        vim.cmd(mods .. "Man " .. item.ref)
      end)
    end
  end,
}

M.keymaps = {
  finder = "vim_keymaps",
  format = "keymap",
  preview = "preview",
  global = true,
  ["local"] = true,
  plugs = false,
  modes = { "n", "v", "x", "s", "o", "i", "c", "t" },
  confirm = function(picker, item)
    picker:norm(function()
      if item then
        picker:close()
        vim.api.nvim_input(item.item.lhs)
      end
    end)
  end,
  actions = {
    toggle_global = function(picker)
      picker.opts.global = not picker.opts.global
      picker:find()
    end,
    toggle_buffer = function(picker)
      picker.opts["local"] = not picker.opts["local"]
      picker:find()
    end,
  },
  win = {
    input = {
      keys = {
        ["<a-g>"] = { "toggle_global", mode = both, desc = "Toggle Global Keymaps" },
        ["<a-b>"] = { "toggle_buffer", mode = both, desc = "Toggle Buffer Keymaps" },
      },
    },
  },
}

M.commands = {
  finder = "vim_commands",
  format = "command",
  preview = "preview",
  confirm = "cmd",
}

M.command_history = {
  finder = "vim_history",
  name = "cmd",
  format = "text",
  preview = "none",
  main = { current = true },
  layout = { preset = "vscode" },
  confirm = "cmd",
  formatters = { text = { ft = "vim" } },
}

M.search_history = {
  finder = "vim_history",
  name = "search",
  format = "text",
  preview = "none",
  main = { current = true },
  layout = { preset = "vscode" },
  confirm = "search",
  formatters = { text = { ft = "regex" } },
}

M.registers = {
  finder = "vim_registers",
  format = "register",
  preview = "preview",
  main = { current = true },
  confirm = { "copy", "close" },
}

M.marks = {
  finder = "vim_marks",
  global = true,
  ["local"] = true,
  win = { input = { keys = { ["<c-x>"] = { "mark_delete", mode = both } } } },
}

M.jumps = {
  finder = "vim_jumps",
  main = { current = true },
}

M.autocmds = {
  finder = "vim_autocmds",
  format = "autocmd",
  preview = "preview",
}

M.highlights = {
  finder = "vim_highlights",
  format = "hl",
  preview = "preview",
  confirm = "close",
}

M.icons = {
  finder = "vim_icons",
  format = "icon",
  main = { current = true },
  layout = { preset = "vscode" },
  confirm = "put",
}

M.colorschemes = {
  finder = "vim_colorschemes",
  format = "text",
  preview = "colorscheme",
  confirm = function(picker, item)
    picker:close()
    if item then
      picker.preview.state.colorscheme = nil -- keep it
      vim.schedule(function()
        vim.cmd("colorscheme " .. item.text)
      end)
    end
  end,
}

M.undo = {
  finder = "vim_undo",
  format = "undo",
  preview = "diff",
  confirm = "item_action",
  icons = { tree = { last = "┌╴" } }, -- the tree is upside down
  diff = {
    ctxlen = 4,
    ignore_cr_at_eol = true,
    ignore_whitespace_change_at_eol = true,
    indent_heuristic = true,
  },
  actions = {
    yank_add = { action = "yank", field = "added_lines" },
    yank_del = { action = "yank", field = "removed_lines" },
  },
  win = {
    preview = { wo = { number = false, relativenumber = false, signcolumn = "no" } },
    input = {
      keys = {
        ["<c-y>"] = { "yank_add", mode = both },
        ["<c-s-y>"] = { "yank_del", mode = both },
      },
    },
  },
}

M.notifications = {
  finder = "vim_notifications",
  format = "notification",
  preview = "preview",
  formatters = { severity = { level = true } },
  confirm = "close",
}

M.select = {
  main = { current = true },
  layout = { preset = "select" },
}

return M
