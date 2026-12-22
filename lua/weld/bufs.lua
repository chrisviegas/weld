-- Buffer deletion that keeps the window layout. Derived from snacks.nvim bufdelete (Apache-2.0, Folke Lemaitre).
local M = {}
local api = vim.api

function M.delete(opts)
  opts = type(opts) == "number" and { buf = opts } or opts or {}
  local buf = opts.buf or 0
  buf = buf == 0 and api.nvim_get_current_buf() or buf
  if not api.nvim_buf_is_valid(buf) then
    return
  end

  if vim.bo[buf].modified and not opts.force then
    local ok, choice =
      pcall(vim.fn.confirm, ("Save changes to %q?"):format(vim.fn.bufname(buf)), "&Yes\n&No\n&Cancel")
    if not ok or choice == 0 or choice == 3 then
      return
    elseif choice == 1 then
      -- A failed write raises here, so the unsaved buffer is never deleted.
      api.nvim_buf_call(buf, vim.cmd.write)
    end
  end

  local info = vim.tbl_filter(function(b)
    return b.bufnr ~= buf
  end, vim.fn.getbufinfo({ buflisted = 1 }))
  table.sort(info, function(a, b)
    return a.lastused > b.lastused
  end)
  local fallback = info[1] and info[1].bufnr or api.nvim_create_buf(true, false)

  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    local alt = api.nvim_win_call(win, function()
      return vim.fn.bufnr("#")
    end)
    api.nvim_win_set_buf(win, alt >= 0 and alt ~= buf and vim.bo[alt].buflisted and alt or fallback)
  end

  if api.nvim_buf_is_valid(buf) then
    local ei = vim.o.eventignore
    vim.o.eventignore = "DiagnosticChanged"
    pcall(vim.cmd, (opts.wipe and "bwipeout! " or "bdelete! ") .. buf)
    vim.o.eventignore = ei
  end
end

local function delete_where(filter)
  for _, buf in ipairs(vim.tbl_filter(filter, api.nvim_list_bufs())) do
    if api.nvim_buf_is_valid(buf) and vim.bo[buf].buflisted then
      M.delete(buf)
    end
  end
end

function M.delete_other()
  local current = api.nvim_get_current_buf()
  delete_where(function(b)
    return b ~= current
  end)
end

function M.delete_invisible()
  delete_where(function(b)
    return vim.fn.bufwinnr(b) == -1
  end)
end

function M.setup()
  local map = vim.keymap.set
  map("n", "<leader>bd", function() M.delete() end, { desc = "Delete Buffer" })
  map("n", "<leader>bo", M.delete_other, { desc = "Delete Other Buffers" })
  map("n", "<leader>bi", M.delete_invisible, { desc = "Delete Invisible Buffers" })
  map("n", "<leader>bD", "<cmd>:bd<cr>", { desc = "Delete Buffer and Window" })
end

return M
