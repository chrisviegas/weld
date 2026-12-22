-- Automatic project session management (persistence.nvim parity).
local M = {}

local config = {
  dir = nil,
  branch = true,
  need = 1,
}

local enabled = true

local SPECIAL_FILETYPES = {
  weld_trouble = true,
  weld_harpoon = true,
  weld_explorer = true,
  weld_dashboard = true,
  weld_picker_prompt = true,
  weld_picker_results = true,
  weld_picker_preview = true,
  weld_replace_form = true,
  weld_replace_preview = true,
  ["neo-tree"] = true,
  NvimTree = true,
  oil = true,
  qf = true,
  help = true,
  Trouble = true,
  lazy = true,
  mason = true,
}

local function get_dir()
  if config.dir and config.dir ~= "" then
    return vim.fs.normalize(config.dir)
  end
  return vim.fs.normalize(vim.fn.stdpath("state") .. "/weld/sessions")
end

local function sanitize(str)
  return (str:gsub("[%%/\\:@]", function(ch)
    return string.format("%%%02X", string.byte(ch))
  end))
end

local function unsanitize(str)
  return (str:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

local function detect_git_branch(cwd)
  local ok, b = pcall(require("weld.bridge").git_branch, cwd)
  return ok and b or nil
end

local function session_file(opts)
  opts = opts or {}
  local cwd = vim.fs.normalize(opts.cwd or vim.uv.cwd() or vim.fn.getcwd())
  local base = sanitize(cwd)
  local use_branch = opts.branch ~= nil and opts.branch or config.branch
  if use_branch then
    local branch = detect_git_branch(cwd)
    if branch then
      base = base .. "@@" .. sanitize(branch)
    end
  end
  return get_dir() .. "/" .. base .. ".vim"
end

local function count_normal_buffers()
  local count = 0
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf)
      and vim.bo[buf].buflisted
      and vim.bo[buf].buftype == ""
      and vim.api.nvim_buf_get_name(buf) ~= ""
    then
      count = count + 1
    end
  end
  return count
end

local function close_ephemeral_windows()
  local wins = vim.api.nvim_list_wins()
  local normal_wins = 0
  local to_close = {}

  for _, win in ipairs(wins) do
    if vim.api.nvim_win_is_valid(win) then
      local cfg = vim.api.nvim_win_get_config(win)
      local is_float = cfg and cfg.relative ~= nil and cfg.relative ~= ""
      local buf = vim.api.nvim_win_get_buf(win)
      local bt = vim.bo[buf].buftype
      local ft = vim.bo[buf].filetype

      if is_float or bt ~= "" or SPECIAL_FILETYPES[ft] then
        to_close[#to_close + 1] = win
      else
        normal_wins = normal_wins + 1
      end
    end
  end

  if normal_wins == 0 then
    return
  end

  for _, win in ipairs(to_close) do
    if vim.api.nvim_win_is_valid(win) and #vim.api.nvim_list_wins() > 1 then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
end

local function parse_session_name(filename)
  local stem = filename:gsub("%.vim$", "")
  local sep = stem:find("@@", 1, true)
  if sep then
    local cwd_part = stem:sub(1, sep - 1)
    local branch_part = stem:sub(sep + 2)
    return unsanitize(cwd_part), unsanitize(branch_part)
  end
  if stem:find("%%%x%x") then
    return unsanitize(stem), nil
  end
  local cwd_part, branch_part = stem:match("^(.*)__(.+)$")
  if not cwd_part then
    cwd_part = stem
  end
  local cwd = cwd_part:gsub("%%", "/")
  local branch = branch_part and branch_part:gsub("%%", "/") or nil
  return cwd, branch
end

function M.list()
  local dir = get_dir()
  local handle = vim.uv.fs_scandir(dir)
  if not handle then
    return {}
  end

  local entries = {}
  while true do
    local name, typ = vim.uv.fs_scandir_next(handle)
    if not name then
      break
    end
    if (typ == "file" or typ == nil) and vim.endswith(name, ".vim") then
      local full = dir .. "/" .. name
      local stat = vim.uv.fs_stat(full)
      if stat and stat.type == "file" then
        local cwd, branch = parse_session_name(name)
        entries[#entries + 1] = {
          file = full,
          name = name,
          cwd = cwd,
          branch = branch,
          mtime = (stat.mtime and stat.mtime.sec) or 0,
        }
      end
    end
  end

  table.sort(entries, function(a, b)
    if a.mtime ~= b.mtime then
      return a.mtime > b.mtime
    end
    return a.name < b.name
  end)

  return entries
end

function M.save(opts)
  opts = opts or {}
  if not opts.force and count_normal_buffers() < (config.need or 1) then
    return false
  end

  local dir = get_dir()
  vim.fn.mkdir(dir, "p")

  close_ephemeral_windows()

  local file = opts.file or session_file(opts)
  local ok, err = pcall(vim.cmd, "mksession! " .. vim.fn.fnameescape(file))
  if not ok then
    vim.notify("Sessions: failed to save session: " .. tostring(err), vim.log.levels.ERROR, { title = "Sessions" })
    return false
  end
  return true, file
end

function M.load(opts)
  opts = opts or {}
  local file = opts.file

  if not file and opts.last then
    local sessions = M.list()
    file = sessions[1] and sessions[1].file or nil
  end

  if not file then
    local primary = session_file(opts)
    if vim.uv.fs_stat(primary) then
      file = primary
    elseif config.branch then
      local fallback = session_file({ cwd = opts.cwd, branch = false })
      if vim.uv.fs_stat(fallback) then
        file = fallback
      end
    end
  end

  if not file or not vim.uv.fs_stat(file) then
    vim.notify("No saved session found", vim.log.levels.INFO, { title = "Sessions" })
    return false
  end

  local ok, err = pcall(vim.cmd, "silent! source " .. vim.fn.fnameescape(file))
  if not ok then
    vim.notify("Sessions: failed to restore session: " .. tostring(err), vim.log.levels.ERROR, { title = "Sessions" })
    return false
  end

  return true, file
end

function M.select()
  local sessions = M.list()
  if #sessions == 0 then
    vim.notify("No saved sessions", vim.log.levels.INFO, { title = "Sessions" })
    return
  end

  vim.ui.select(sessions, {
    prompt = "Select Session",
    format_item = function(item)
      local label = vim.fn.fnamemodify(item.cwd, ":~")
      if item.branch then
        label = string.format("%s  (%s)", label, item.branch)
      end
      return label
    end,
  }, function(choice)
    if choice and choice.file then
      M.load({ file = choice.file })
    end
  end)
end

function M.stop()
  enabled = false
  vim.notify("Session auto-save disabled for this instance", vim.log.levels.INFO, { title = "Sessions" })
end

function M.setup(opts)
  opts = opts or {}
  if opts.dir ~= nil then
    config.dir = opts.dir
  end
  if opts.branch ~= nil then
    config.branch = opts.branch
  end
  if opts.need ~= nil then
    config.need = opts.need
  end

  enabled = true

  local group = vim.api.nvim_create_augroup("WeldSessions", { clear = true })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      if not enabled then
        return
      end
      M.save()
    end,
  })

  vim.keymap.set("n", "<leader>qs", function()
    M.load()
  end, { desc = "Restore Session" })

  vim.keymap.set("n", "<leader>qS", function()
    M.select()
  end, { desc = "Select Session" })

  vim.keymap.set("n", "<leader>ql", function()
    M.load({ last = true })
  end, { desc = "Restore Last Session" })

  vim.keymap.set("n", "<leader>qd", function()
    M.stop()
  end, { desc = "Don't Save Current Session" })

  return M
end

return M
