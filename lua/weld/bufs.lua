-- Smart buffer deletion with LazyVim / Snacks parity (preserves window splits).
local M = {}

local function pick_replacement(win, target_buf)
  local replacement

  vim.api.nvim_win_call(win, function()
    local alt = vim.fn.bufnr("#")
    if alt > 0 and alt ~= target_buf and vim.api.nvim_buf_is_valid(alt) and vim.bo[alt].buflisted then
      replacement = alt
      return
    end

    local best_buf, best_used = nil, -1
    for _, info in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do
      if info.bufnr ~= target_buf and vim.api.nvim_buf_is_valid(info.bufnr) then
        local used = info.lastused or 0
        if used > best_used then
          best_used = used
          best_buf = info.bufnr
        end
      end
    end
    replacement = best_buf
  end)

  return replacement
end

function M.delete(opts)
  if type(opts) == "number" then
    opts = { buf = opts }
  else
    opts = opts or {}
  end

  local buf = opts.buf or 0
  if buf == 0 then
    buf = vim.api.nvim_get_current_buf()
  end
  if not vim.api.nvim_buf_is_valid(buf) then
    return false
  end

  local force = opts.force == true
  local wipe = opts.wipe == true

  if vim.bo[buf].modified and not force then
    local name = vim.api.nvim_buf_get_name(buf)
    name = name ~= "" and vim.fn.fnamemodify(name, ":~:.") or "[No Name]"
    local choice = vim.fn.confirm(("Save changes to %q?"):format(name), "&Save & close\n&Discard\n&Cancel", 1)
    if choice == 1 then
      local ok = pcall(vim.api.nvim_buf_call, buf, function()
        vim.cmd.write()
      end)
      if not ok or vim.bo[buf].modified then
        return false
      end
    elseif choice == 2 then
      force = true
    else
      return false
    end
  end

  local wins = vim.fn.win_findbuf(buf)
  local fallback_buf = nil

  for _, win in ipairs(wins) do
    if vim.api.nvim_win_is_valid(win) then
      local next_buf = pick_replacement(win, buf)
      if not next_buf then
        if not fallback_buf or not vim.api.nvim_buf_is_valid(fallback_buf) then
          fallback_buf = vim.api.nvim_create_buf(true, false)
        end
        next_buf = fallback_buf
      end
      pcall(vim.api.nvim_win_set_buf, win, next_buf)
    end
  end

  if vim.api.nvim_buf_is_valid(buf) then
    if wipe then
      pcall(vim.cmd, (force and "bwipeout! " or "bwipeout ") .. buf)
    else
      pcall(vim.api.nvim_buf_delete, buf, { force = force })
    end
  end

  return not vim.api.nvim_buf_is_valid(buf) or not vim.bo[buf].buflisted
end

function M.delete_other(opts)
  opts = opts or {}
  local current = vim.api.nvim_get_current_buf()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if buf ~= current and vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buflisted then
      M.delete(vim.tbl_extend("force", opts, { buf = buf }))
    end
  end
end

function M.delete_invisible(opts)
  opts = opts or {}
  local visible = {}
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(win) then
      visible[vim.api.nvim_win_get_buf(win)] = true
    end
  end

  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if not visible[buf] and vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buflisted then
      M.delete(vim.tbl_extend("force", opts, { buf = buf }))
    end
  end
end

function M.setup()
  local map = vim.keymap.set
  map("n", "<leader>bd", function()
    M.delete()
  end, { desc = "Delete buffer" })
  map("n", "<leader>bo", function()
    M.delete_other()
  end, { desc = "Delete other buffers" })
  map("n", "<leader>bi", function()
    M.delete_invisible()
  end, { desc = "Delete non-visible buffers" })
  map("n", "<leader>bD", "<cmd>bd<cr>", { desc = "Delete buffer and window" })

  return M
end

return M
