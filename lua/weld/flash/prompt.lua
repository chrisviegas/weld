-- Derived from flash.nvim (Apache-2.0, Folke Lemaitre)
local Config = require("weld.flash.config")

local M = {}

local ns = vim.api.nvim_create_namespace("weld_flash_prompt")

function M.visible()
  return M.win and vim.api.nvim_win_is_valid(M.win) and M.buf and vim.api.nvim_buf_is_valid(M.buf)
end

--- Open the prompt over the bar at the bottom.
function M.show()
  local config = vim.tbl_extend("force", Config.prompt.win_config, { width = vim.go.columns, col = 0 })
  if config.row < 0 then
    config.row = vim.go.lines + config.row
  end
  if M.visible() then
    return vim.api.nvim_win_set_config(M.win, config)
  end

  M.buf = vim.api.nvim_create_buf(false, true)
  vim.bo[M.buf].buftype = "nofile"
  vim.bo[M.buf].bufhidden = "wipe"
  vim.bo[M.buf].filetype = "flash_prompt"
  config.style, config.focusable, config.noautocmd = "minimal", false, true
  M.win = vim.api.nvim_open_win(M.buf, false, config)
  vim.wo[M.win].winhighlight = "NormalFloat:WeldPanel"
end

function M.hide()
  M.prompt = ""

  if M.win and vim.api.nvim_win_is_valid(M.win) then
    vim.api.nvim_win_close(M.win, true)
    M.win = nil
  end
  if M.buf and vim.api.nvim_buf_is_valid(M.buf) then
    vim.api.nvim_buf_delete(M.buf, { force = true })
    M.buf = nil
  end
end

function M.set(pattern, show)
  local text = vim.deepcopy(Config.prompt.prefix)
  text[#text + 1] = { pattern }

  local str = ""
  for _, item in ipairs(text) do
    str = str .. item[1]
  end

  M.prompt = str

  if not show then
    return
  end

  table.insert(text, 1, { "   " })
  M.show()
  vim.api.nvim_buf_set_extmark(M.buf, ns, 0, 0, { id = 1, virt_text = text, virt_text_pos = "overlay" })
end

return M
