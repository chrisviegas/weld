local M = {}
local api = vim.api
local sessions = {}

local function close(session)
  if session.win and api.nvim_win_is_valid(session.win) and api.nvim_win_get_buf(session.win) == session.buf then
    api.nvim_win_close(session.win, true)
  end
  session.win = nil
end

local function dispose(session)
  sessions[session.key] = nil
  close(session)
  if api.nvim_buf_is_valid(session.buf) then
    api.nvim_buf_delete(session.buf, { force = true })
  end
end

local function show(session)
  local tool = session.tool
  local width = math.max(1, math.floor(vim.o.columns * (tool and 0.92 or 0.85)))
  local height = math.max(1, math.floor(vim.o.lines * (tool and 0.90 or 0.82)))
  session.win = api.nvim_open_win(session.buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2) - 1),
    border = "rounded",
    style = "minimal",
    title = { { (" %s · %s "):format(tool and "Lazygit" or "Terminal", vim.fs.basename(session.cwd)), "FloatTitle" } },
    title_pos = "center",
  })
  vim.wo[session.win].winhighlight = "Normal:NormalFloat,FloatBorder:FloatBorder"
end

local function toggle(opts, tool)
  opts = opts or {}
  local cwd = opts.cwd
  if not cwd then
    for _, session in pairs(sessions) do
      if session.win == api.nvim_get_current_win() then
        cwd = session.cwd
        if session.tool == tool then
          close(session)
          return
        end
        break
      end
    end
  end
  cwd = vim.fs.normalize(cwd or require("weld.root").get())
  local key = (tool and "lazygit:" or "shell:") .. cwd
  local session = sessions[key]
  if session and api.nvim_buf_is_valid(session.buf) then
    if session.win and api.nvim_win_is_valid(session.win) and api.nvim_win_get_buf(session.win) == session.buf then
      close(session)
      return
    end
    show(session)
  else
    local buf = api.nvim_create_buf(false, true)
    session = { buf = buf, cwd = cwd, key = key, tool = tool }
    sessions[key] = session
    vim.bo[buf].bufhidden = "hide"
    vim.keymap.set("t", "<Esc><Esc>", [[<C-\><C-n>]], { buffer = buf, desc = "Terminal normal mode" })
    api.nvim_create_autocmd("BufWipeout", {
      buffer = buf,
      once = true,
      callback = function()
        if sessions[key] == session then sessions[key] = nil end
      end,
    })
    api.nvim_create_autocmd("TermClose", {
      buffer = buf,
      once = true,
      callback = vim.schedule_wrap(function()
        if sessions[key] ~= session or not api.nvim_buf_is_valid(buf) then return end
        dispose(session)
        if tool then
          vim.cmd("silent! checktime")
          pcall(function() require("weld.git").refresh(0) end)
          vim.cmd.redrawstatus()
        end
      end),
    })
    show(session)
    local ok, job = pcall(vim.fn.jobstart, { tool and "lazygit" or vim.o.shell }, { term = true, cwd = cwd })
    if not ok or job <= 0 then
      dispose(session)
      vim.notify("Cannot start terminal in " .. cwd .. " (" .. tostring(job) .. ")", vim.log.levels.ERROR)
      return
    end
  end
  vim.cmd.startinsert()
  return session.buf
end

function M.toggle(opts)
  return toggle(opts, false)
end

function M.lazygit(opts)
  if vim.fn.executable("lazygit") == 0 then
    vim.notify("lazygit is not installed", vim.log.levels.WARN)
    return
  end
  return toggle(opts, true)
end

function M.close_all()
  for _, session in ipairs(vim.tbl_values(sessions)) do
    dispose(session)
  end
end

function M.setup()
  local function shell() M.toggle() end
  local function lazygit() M.lazygit() end
  for _, lhs in ipairs({ "<C-/>", "<C-_>" }) do
    vim.keymap.set({ "n", "t" }, lhs, shell, { desc = "Toggle terminal (root)" })
  end
  vim.keymap.set("n", "<leader>ft", shell, { desc = "Terminal (root)" })
  vim.keymap.set("n", "<leader>fT", function() M.toggle({ cwd = vim.fn.getcwd() }) end, { desc = "Terminal (cwd)" })
  vim.keymap.set("n", "<leader>gg", lazygit, { desc = "Lazygit (root)" })
  vim.keymap.set("n", "<leader>gG", function() M.lazygit({ cwd = vim.fn.getcwd() }) end, { desc = "Lazygit (cwd)" })
  api.nvim_create_user_command("WeldTerminal", shell, {})
  api.nvim_create_user_command("WeldLazygit", lazygit, {})
  api.nvim_create_autocmd("VimLeavePre", {
    group = api.nvim_create_augroup("WeldTerminal", { clear = true }),
    callback = M.close_all,
  })
end

return M
