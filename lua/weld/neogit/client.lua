-- Derived from neogit (MIT, NeogitOrg)
-- git runs this as its editor: nvim -l client.lua <show diff> <file>. It opens the file in the
-- Neovim that started git and waits until that buffer is closed.
local chan = vim.fn.sockconnect("pipe", vim.env.NVIM, { rpc = true })
local id = vim.rpcrequest(chan, "nvim_get_api_info")[1]
vim.rpcrequest(
  chan,
  "nvim_exec_lua",
  "require('weld.neogit.editor').open(...)",
  { vim.fn.fnamemodify(arg[2], ":p"), id, arg[1] == "1" }
)
while not vim.g.weld_neogit_exit do
  vim.wait(100, function()
    return vim.g.weld_neogit_exit
  end, 10)
  if vim.tbl_isempty(vim.api.nvim_get_chan_info(chan)) then
    os.exit(1) -- that Neovim is gone
  end
end
os.exit(vim.g.weld_neogit_exit)
