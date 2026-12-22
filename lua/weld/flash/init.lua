-- Derived from flash.nvim (Apache-2.0, Folke Lemaitre)
-- Every submodule loads on first use so startup only pays for the keymaps.
local M = {}

function M.jump(opts)
  local state = require("weld.flash.repeat").get_state("jump", opts)
  state:loop()
  return state
end

function M.treesitter(opts)
  return require("weld.flash.treesitter").jump(opts)
end

function M.treesitter_search(opts)
  return require("weld.flash.treesitter").search(opts)
end

function M.remote(opts)
  return M.jump(require("weld.flash.config").get({ mode = "remote" }, opts))
end

function M.toggle(enabled)
  return require("weld.flash.cmdline").toggle(enabled)
end

function M.setup()
  local map = vim.keymap.set
  map({ "n", "x", "o" }, "s", function() M.jump() end, { desc = "Flash" })
  map({ "n", "o", "x" }, "S", function() M.treesitter() end, { desc = "Flash Treesitter" })
  map("o", "r", function() M.remote() end, { desc = "Remote Flash" })
  map({ "o", "x" }, "R", function() M.treesitter_search() end, { desc = "Treesitter Search" })
  map("c", "<c-s>", function() M.toggle() end, { desc = "Toggle Flash Search" })
  map({ "n", "o", "x" }, "<c-space>", function()
    M.treesitter({ actions = { ["<c-space>"] = "next", ["<BS>"] = "prev" } })
  end, { desc = "Treesitter Incremental Selection" })

  for _, key in ipairs({ "f", "F", "t", "T", ";", "," }) do
    map({ "n", "x", "o" }, key, function() require("weld.flash.char").press(key) end, { silent = true })
  end

  -- <c-s> needs to know whether the search started from operator-pending mode
  vim.api.nvim_create_autocmd("ModeChanged", {
    group = vim.api.nvim_create_augroup("weld_flash", { clear = true }),
    pattern = "*:c",
    once = true,
    callback = function()
      local cmdline = require("weld.flash.cmdline")
      cmdline.setup()
      cmdline.set_op(vim.v.event.old_mode:sub(1, 2) == "no" or vim.fn.mode() == "v")
    end,
  })
end

return M
