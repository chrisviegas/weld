-- Faithful parity with LazyVim's native autocmds + user's personal overrides.
local M = {}

local function augroup(name)
  return vim.api.nvim_create_augroup("weld_" .. name, { clear = true })
end

--- Neovim's own windows and marks in the tones of weld, whatever the colorscheme does with them.
function M.apply_visual_overrides()
  local round = require("weld.round")
  local tones = round.colors()
  local muted, faint = { fg = tones.muted }, { fg = tones.faint }
  local strong = { fg = tones.text, bold = true }
  for name, spec in pairs({
    ColorColumn = { bg = round.mix(tones.bg, tones.text, 0.04) },
    FoldColumn = faint,
    Folded = muted,
    -- the popup menu of the command line, of <C-x> and of the mouse
    Pmenu = { fg = tones.text, bg = tones.panel },
    PmenuSel = { bg = tones.pill, bold = true },
    PmenuKind = { fg = tones.muted, bg = tones.panel },
    PmenuKindSel = { fg = tones.muted, bg = tones.pill },
    PmenuExtra = { fg = tones.muted, bg = tones.panel },
    PmenuExtraSel = { fg = tones.muted, bg = tones.pill },
    PmenuMatch = { fg = tones.accent, bold = true },
    PmenuMatchSel = { fg = tones.accent, bold = true },
    PmenuSbar = { bg = tones.panel },
    PmenuThumb = { bg = round.mix(tones.panel, tones.text, 0.15) },
    PmenuBorder = { fg = tones.faint },
    -- quickfix and location lists
    QuickFixLine = { fg = tones.accent },
    qfFileName = strong,
    qfLineNr = muted,
    qfSeparator1 = faint,
    qfSeparator2 = faint,
    -- help, man and :checkhealth
    ["@markup.heading.1.vimdoc"] = { fg = tones.accent, bold = true },
    ["@markup.heading.2.vimdoc"] = strong,
    ["@markup.heading.3.vimdoc"] = strong,
    ["@markup.heading.4.vimdoc"] = strong,
    ["@markup.heading.1.delimiter.vimdoc"] = faint,
    ["@markup.heading.2.delimiter.vimdoc"] = faint,
    ["@label.vimdoc"] = faint,
    manHeader = faint,
    manFooter = faint,
    manSectionHeading = strong,
    manSubHeading = strong,
    healthHeader = strong,
    healthSectionDelim = faint,
  }) do
    vim.api.nvim_set_hl(0, name, spec)
  end
end

function M.setup()
  -- Docker Compose (so its language server attaches) and the filetypes LazyVim's util.dot/markdown extras add.
  vim.filetype.add({
    extension = { mdx = "markdown.mdx", rasi = "rasi", rofi = "rasi", wofi = "rasi" },
    filename = {
      ["vifmrc"] = "vim",
      ["docker-compose.yml"] = "yaml.docker-compose",
      ["docker-compose.yaml"] = "yaml.docker-compose",
      ["compose.yml"] = "yaml.docker-compose",
      ["compose.yaml"] = "yaml.docker-compose",
    },
    pattern = {
      ["docker%-compose%..*%.ya?ml"] = "yaml.docker-compose",
      ["compose%..*%.ya?ml"] = "yaml.docker-compose",
      [".*/waybar/config"] = "jsonc",
      [".*/mako/config"] = "dosini",
      [".*/kitty/.+%.conf"] = "kitty",
      [".*/hypr/.+%.conf"] = "hyprlang",
      ["%.env%.[%w_.-]+"] = "sh",
    },
  })

  vim.treesitter.language.register("bash", "kitty")

  -- Reload files changed externally
  vim.api.nvim_create_autocmd({ "FocusGained", "TermClose", "TermLeave" }, {
    group = augroup("checktime"),
    callback = function()
      if vim.o.buftype ~= "nofile" then
        vim.cmd("checktime")
      end
    end,
  })

  -- Highlight on yank
  vim.api.nvim_create_autocmd("TextYankPost", {
    group = augroup("highlight_yank"),
    callback = function()
      (vim.hl or vim.highlight).on_yank()
    end,
  })

  -- Equalize splits on terminal resize
  vim.api.nvim_create_autocmd("VimResized", {
    group = augroup("resize_splits"),
    callback = function()
      local current_tab = vim.fn.tabpagenr()
      vim.cmd("tabdo wincmd =")
      vim.cmd("tabnext " .. current_tab)
    end,
  })

  -- Restore last cursor location
  vim.api.nvim_create_autocmd("BufReadPost", {
    group = augroup("last_loc"),
    callback = function(event)
      local buf = event.buf
      if vim.bo[buf].filetype == "gitcommit" or vim.b[buf].weld_last_loc then
        return
      end
      vim.b[buf].weld_last_loc = true
      local mark = vim.api.nvim_buf_get_mark(buf, '"')
      local lcount = vim.api.nvim_buf_line_count(buf)
      if mark[1] > 0 and mark[1] <= lcount then
        pcall(vim.api.nvim_win_set_cursor, 0, mark)
      end
    end,
  })

  -- Close utility buffers with q
  vim.api.nvim_create_autocmd("FileType", {
    group = augroup("close_with_q"),
    pattern = { "checkhealth", "dbout", "gitsigns-blame", "grug-far", "help", "lspinfo", "notify", "qf", "startuptime" },
    callback = function(event)
      vim.bo[event.buf].buflisted = false
      vim.schedule(function()
        if not vim.api.nvim_buf_is_valid(event.buf) then
          return
        end
        vim.keymap.set("n", "q", function()
          vim.cmd("close")
          pcall(vim.api.nvim_buf_delete, event.buf, { force = true })
        end, { buffer = event.buf, silent = true, desc = "Quit buffer" })
      end)
    end,
  })

  vim.api.nvim_create_autocmd("FileType", {
    group = augroup("man_unlisted"),
    pattern = { "man" },
    callback = function(event)
      vim.bo[event.buf].buflisted = false
    end,
  })

  vim.api.nvim_create_autocmd("FileType", {
    group = augroup("wrap_spell"),
    pattern = { "text", "plaintex", "typst", "gitcommit", "markdown" },
    callback = function()
      vim.opt_local.wrap = true
      vim.opt_local.spell = true
    end,
  })

  vim.api.nvim_create_autocmd("FileType", {
    group = augroup("json_conceal"),
    pattern = { "json", "jsonc", "json5" },
    callback = function()
      vim.opt_local.conceallevel = 0
    end,
  })

  -- User ftplugin overrides (Go / Python)
  vim.api.nvim_create_autocmd("FileType", {
    group = augroup("ft_go"),
    pattern = { "go" },
    callback = function()
      vim.opt_local.tabstop = 4
      vim.opt_local.shiftwidth = 4
      vim.opt_local.softtabstop = 4
      vim.opt_local.expandtab = false
      vim.opt_local.textwidth = 79
    end,
  })

  vim.api.nvim_create_autocmd("FileType", {
    group = augroup("ft_python"),
    pattern = { "python" },
    callback = function()
      vim.opt_local.tabstop = 4
      vim.opt_local.shiftwidth = 4
      vim.opt_local.softtabstop = 4
      vim.opt_local.expandtab = true
      vim.opt_local.textwidth = 79
    end,
  })

  -- Auto-create missing parent directories on save
  vim.api.nvim_create_autocmd("BufWritePre", {
    group = augroup("auto_create_dir"),
    callback = function(event)
      if event.match:match("^%w%w+:[\\/][\\/]") then
        return
      end
      local file = vim.uv.fs_realpath(event.match) or event.match
      vim.fn.mkdir(vim.fn.fnamemodify(file, ":p:h"), "p")
    end,
  })

  vim.api.nvim_create_autocmd("FileType", {
    group = augroup("lists"),
    pattern = "qf",
    callback = vim.schedule_wrap(function(event)
      if not vim.api.nvim_buf_is_valid(event.buf) then
        return
      end
      for _, win in ipairs(vim.fn.win_findbuf(event.buf)) do
        if vim.api.nvim_win_get_config(win).relative == "" then
          local whole = vim.api.nvim_win_get_height(win) > vim.o.lines / 2
          require("weld.panel").attach(win, not whole and "bottom" or nil)
        end
      end
    end),
  })
  vim.api.nvim_create_autocmd("FileType", {
    group = augroup("pages"),
    pattern = { "help", "man", "checkhealth" },
    callback = function()
      vim.opt_local.statuscolumn = "    " -- air
      vim.opt_local.colorcolumn = ""
      vim.opt_local.cursorline = false
    end,
  })

  -- Neovim's own groups follow the colorscheme
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = augroup("visual_overrides"),
    callback = M.apply_visual_overrides,
  })
  M.apply_visual_overrides()

  -- Disable LSP documentHighlight per user preference
  vim.api.nvim_create_autocmd("LspAttach", {
    group = augroup("disable_doc_hl"),
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if client then
        client.server_capabilities.documentHighlightProvider = false
      end
    end,
  })
end

return M
