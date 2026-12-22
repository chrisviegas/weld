-- Crisp native 'statuscolumn': signs + right-aligned hybrid line numbers + subtle fold indicators.
local M = {}

local api = vim.api
local fn = vim.fn

local STATUSCOLUMN_EXPR = "%!v:lua.require('weld.statuscolumn').render()"
local AUGROUP = api.nvim_create_augroup("WeldStatuscolumn", { clear = true })

local DISABLED_FILETYPES = {
  weld_dashboard = true,
  weld_explorer = true,
  weld_trouble = true,
  weld_harpoon = true,
  help = true,
  qf = true,
  terminal = true,
  man = true,
  checkhealth = true,
  netrw = true,
  lazy = true,
  mason = true,
}

local function is_disabled_buf(buf)
  if not buf or not api.nvim_buf_is_valid(buf) then
    return true
  end
  if vim.bo[buf].buftype ~= "" then
    return true
  end
  local ft = vim.bo[buf].filetype
  if DISABLED_FILETYPES[ft] then
    return true
  end
  if vim.startswith(ft, "weld_picker_") or vim.startswith(ft, "weld_replace_") then
    return true
  end
  return false
end

local function apply_to_win(win)
  if not win or not api.nvim_win_is_valid(win) then
    return
  end
  local buf = api.nvim_win_get_buf(win)
  local target = is_disabled_buf(buf) and "" or STATUSCOLUMN_EXPR
  if vim.wo[win].statuscolumn ~= target then
    vim.wo[win].statuscolumn = target
  end
end

function M.toggle_fold()
  local pos = fn.getmousepos()
  if not pos or not pos.line or pos.line <= 0 then
    return
  end
  if pos.winid and api.nvim_win_is_valid(pos.winid) then
    api.nvim_win_call(pos.winid, function()
      if fn.foldlevel(pos.line) > 0 then
        vim.cmd(pos.line .. "fold" .. (fn.foldclosed(pos.line) == pos.line and "open" or "close"))
      end
    end)
  end
end

function M.render()
  local win = vim.g.statusline_winid
  if not win or not api.nvim_win_is_valid(win) then
    return ""
  end

  local wo = vim.wo[win]
  local show_num = wo.number
  local show_rel = wo.relativenumber
  local show_fold = wo.foldenable and wo.foldmethod ~= "manual"
  local virtnum = vim.v.virtnum

  if virtnum ~= 0 then
    if not (show_num or show_rel) and not show_fold then
      return "%s"
    end
    return "%s%=" .. (show_fold and "   " or " ")
  end

  local lnum = vim.v.lnum
  local relnum = vim.v.relnum

  local num_str = ""
  if show_num or show_rel then
    if relnum == 0 then
      num_str = "%#CursorLineNr#" .. (show_num and lnum or 0) .. " "
    else
      num_str = "%#LineNr#" .. (show_rel and relnum or lnum) .. " "
    end
  end

  local fold_str = ""
  if show_fold then
    fold_str = "  "
    -- Evaluate foldlevel/foldclosed inside `win` (capture via upvalues since nvim_win_call returns 1 value).
    local closed, fl, prev_fl = -1, 0, 0
    api.nvim_win_call(win, function()
      fl = fn.foldlevel(lnum)
      if fl > 0 then
        closed = fn.foldclosed(lnum)
        prev_fl = lnum > 1 and fn.foldlevel(lnum - 1) or 0
      end
    end)
    if fl > 0 then
      if closed == lnum then
        fold_str = "%@v:lua.require'weld.statuscolumn'.toggle_fold@%#FoldColumn# %T"
      elseif fl > prev_fl then
        fold_str = "%@v:lua.require'weld.statuscolumn'.toggle_fold@%#FoldColumn# %T"
      end
    end
  end

  if num_str == "" and fold_str == "" then
    return "%s"
  end
  return "%s%=" .. num_str .. fold_str
end

function M.setup()
  vim.o.statuscolumn = STATUSCOLUMN_EXPR

  api.nvim_create_autocmd({ "BufWinEnter", "FileType", "BufEnter" }, {
    group = AUGROUP,
    callback = function()
      apply_to_win(api.nvim_get_current_win())
    end,
  })

  for _, win in ipairs(api.nvim_list_wins()) do
    apply_to_win(win)
  end

  return M
end

return M
