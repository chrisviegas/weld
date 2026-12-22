local M = {}

local function setup_module(opts, key, mod_name)
  local cfg = opts[key]
  if cfg == false then
    return nil
  end
  local mod = require(mod_name)
  if type(mod.setup) == "function" then
    mod.setup(type(cfg) == "table" and cfg or nil)
  end
  return mod
end

function M.setup(opts)
  opts = opts or {}

  if vim.loader then
    vim.loader.enable()
  end

  -- 1. Core native Neovim options, autocmds, and muscle-memory keymaps
  setup_module(opts, "options", "weld.config.options")
  setup_module(opts, "autocmds", "weld.config.autocmds")
  setup_module(opts, "keymaps", "weld.config.keymaps")

  -- 2. Native Rust worker pool & eventfd bridge (loaded early so theme/git/lint/picker use Rust)
  local bridge = require("weld.bridge")
  local mod = bridge.start()

  -- 3. Unified Omarchy visual layer
  setup_module(opts, "theme", "weld.theme")
  setup_module(opts, "icons", "weld.icons")
  setup_module(opts, "ui", "weld.ui")
  setup_module(opts, "noice", "weld.noice")
  setup_module(opts, "statusline", "weld.statusline")
  setup_module(opts, "statuscolumn", "weld.statuscolumn")
  setup_module(opts, "visuals", "weld.visuals")
  setup_module(opts, "indent", "weld.indent")
  setup_module(opts, "dashboard", "weld.dashboard")

  -- 4. Core editor, LSP, Tree-sitter, Copilot, completion, format & lint
  setup_module(opts, "root", "weld.root")
  setup_module(opts, "bufs", "weld.bufs")
  setup_module(opts, "toggles", "weld.toggles")
  setup_module(opts, "treesitter", "weld.treesitter")
  setup_module(opts, "textobjects", "weld.textobjects")
  setup_module(opts, "scope", "weld.scope")
  setup_module(opts, "lsp", "weld.lsp")
  setup_module(opts, "copilot", "weld.copilot")
  setup_module(opts, "snippets", "weld.snippets")
  setup_module(opts, "editing", "weld.editing")
  setup_module(opts, "completion", "weld.completion")
  setup_module(opts, "autopair", "weld.autopair")
  setup_module(opts, "autotag", "weld.autotag")
  setup_module(opts, "comments", "weld.comments")
  setup_module(opts, "format", "weld.format")
  setup_module(opts, "lint", "weld.lint")

  -- 5. Rust-powered navigation, search & replace, explorer, git, tools & micro-UX
  setup_module(opts, "picker", "weld.picker")
  setup_module(opts, "replace", "weld.replace")
  setup_module(opts, "explorer", "weld.explorer")
  setup_module(opts, "git", "weld.git")
  setup_module(opts, "neogit", "weld.neogit")
  setup_module(opts, "diffview", "weld.diffview")
  setup_module(opts, "terminal", "weld.terminal")
  setup_module(opts, "scratch", "weld.scratch")
  setup_module(opts, "harpoon", "weld.harpoon")
  setup_module(opts, "sessions", "weld.sessions")
  setup_module(opts, "trouble", "weld.trouble")
  setup_module(opts, "todo", "weld.todo")
  setup_module(opts, "flash", "weld.flash")
  setup_module(opts, "venv", "weld.venv")
  setup_module(opts, "liveserver", "weld.liveserver")
  setup_module(opts, "mdpreview", "weld.mdpreview")
  setup_module(opts, "whichkey", "weld.whichkey")

  vim.api.nvim_create_user_command("WeldHealth", function()
    local copilot = require("weld.copilot")
    local theme = require("weld.theme")
    local lsp_clients = #vim.lsp.get_clients({ bufnr = 0 })
    local ts_active = vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()] ~= nil
    local ls_status = require("weld.liveserver").status()
    local p = theme.palette()
    vim.notify(
      table.concat({
        string.format("weld v%s | native=%s | event_fd=%d", mod.version(), mod.ping(), mod.event_fd()),
        string.format("theme=%s (%s, accent=%s)", vim.g.colors_name or "none", vim.o.background, p.accent or "?"),
        string.format(
          "lsp=%d | treesitter=%s | copilot=%s | live_server=%s",
          lsp_clients,
          ts_active and "on" or "off",
          copilot.is_enabled() and "on" or "off",
          ls_status and ls_status.running and ls_status.url or "off"
        ),
      }, "\n"),
      vim.log.levels.INFO,
      { title = "weld" }
    )
  end, { desc = "Check weld health across native Rust bridge, theme, LSP, Treesitter, Copilot & tools" })

  return M
end

return M
