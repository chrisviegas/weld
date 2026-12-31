-- What every float of the language server gets on top of Neovim's: Markdown that stays rendered under the cursor, no hole
-- where the Baseline icon was, and no empty rows below the last line.
local api, fn = vim.api, vim.fn
local baseline = require("weld.lsp.baseline")
local M = {}

local settling = false

--- Keep the last line of an LSP float at the bottom, with no empty rows below it.
function M.settle(win)
  if settling or not (api.nvim_win_is_valid(win) and vim.w[win].weld_lsp_float) then
    return
  end
  settling = true
  pcall(api.nvim_win_call, win, function()
    local view = fn.winsaveview()
    if view.topline <= 1 and view.skipcol == 0 then
      return
    end
    local height = api.nvim_win_get_height(win)
    local start_row, last_row = view.topline - 1, api.nvim_buf_line_count(0) - 1
    while
      start_row < last_row
      and api.nvim_win_text_height(win, { start_row = start_row, end_row = start_row }).all == 0
    do
      start_row = start_row + 1
    end
    local below = api.nvim_win_text_height(win, { start_row = start_row, start_vcol = view.skipcol }).all
    if below < height then
      vim.cmd("normal! " .. (height - below) .. "\25")
      api.nvim__redraw({ win = win, valid = false })
    end
  end)
  settling = false
end

function M.setup()
  local open = vim.lsp.util.open_floating_preview
  ---@diagnostic disable-next-line: duplicate-set-field
  vim.lsp.util.open_floating_preview = function(contents, syntax, opts)
    if syntax == "markdown" then
      contents = baseline.replace(contents)
    end
    local buf, win = open(contents, syntax, opts)
    if vim.w[win].weld_lsp_float then
      return buf, win -- it was already open and now has the focus
    end
    vim.w[win].weld_lsp_float = true
    vim.wo[win].scrolloff = 0
    if vim.bo[buf].filetype == "markdown" then
      vim.wo[win].concealcursor = "nvic"
      baseline.paint(buf)
    end
    return buf, win
  end

  local group = api.nvim_create_augroup("weld_lsp_float", { clear = true })
  api.nvim_create_autocmd("WinScrolled", {
    group = group,
    callback = function()
      for key in pairs(vim.v.event) do
        local win = tonumber(key)
        if win then
          M.settle(win)
        end
      end
    end,
  })
  api.nvim_create_autocmd("CursorMoved", {
    group = group,
    callback = function()
      M.settle(api.nvim_get_current_win())
    end,
  })
end

return M
