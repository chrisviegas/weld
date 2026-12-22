-- Standalone pure Neovim entry point for testing `weld` without LazyVim / lazy.nvim:
--   nvim -u /home/viegas/Work/weld/nvim-config/init.lua
-- Or via isolated profile:
--   NVIM_APPNAME=weld nvim (after symlinking ~/.config/weld -> /home/viegas/Work/weld/nvim-config)

local this_file = debug.getinfo(1, "S").source:sub(2)
local weld_root = vim.fs.normalize(vim.fn.fnamemodify(this_file, ":p:h:h"))

vim.opt.rtp:prepend(weld_root)

require("weld").setup()
