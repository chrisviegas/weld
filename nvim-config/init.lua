-- weld as the whole configuration. `install.sh` points a profile here; by hand: nvim -u <clone>/nvim-config/init.lua
local file = vim.uv.fs_realpath(debug.getinfo(1, "S").source:sub(2))
vim.opt.rtp:prepend(vim.fn.fnamemodify(file, ":h:h"))

require("weld").setup()
