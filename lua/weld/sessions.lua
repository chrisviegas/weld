-- One session file per directory and git branch, saved on exit.
-- Derived from persistence.nvim (Apache-2.0, Folke Lemaitre); reads and writes the same files.
local M = {}

local api = vim.api
local dir = vim.fn.stdpath("state") .. "/sessions/"
local need = 1 -- file buffers that must be open for the session to be saved

local function fire(event)
  api.nvim_exec_autocmds("User", { pattern = "Persistence" .. event })
end

local function escape(path)
  return (path:gsub("[\\/:]+", "%%"))
end

--- The session files of a directory, the one of its branch first.
local function files_of(cwd)
  local name = dir .. escape(cwd)
  local branch = vim.uv.fs_stat(cwd .. "/.git") and require("weld.bridge").git_branch(cwd)
  -- Eight hex digits stand for a detached HEAD, which has no branch.
  local named = branch and not branch:find("^%x%x%x%x%x%x%x%x$")
  if named and branch ~= "main" and branch ~= "master" then
    return { name .. "%%" .. escape(branch) .. ".vim", name .. ".vim" }
  end
  return { name .. ".vim" }
end

function M.save()
  vim.fn.mkdir(dir, "p")
  vim.cmd("mksession! " .. vim.fn.fnameescape(files_of(vim.fn.getcwd())[1]))
end

--- Save when Neovim exits.
function M.start()
  api.nvim_create_autocmd("VimLeavePre", {
    group = api.nvim_create_augroup("weld_sessions", { clear = true }),
    callback = function()
      fire("SavePre")
      local bufs = vim.tbl_filter(function(buf)
        return vim.bo[buf].buftype == ""
          and not vim.list_contains({ "gitcommit", "gitrebase", "jj" }, vim.bo[buf].filetype)
          and api.nvim_buf_get_name(buf) ~= ""
      end, api.nvim_list_bufs())
      if #bufs >= need then
        M.save()
        fire("SavePost")
      end
    end,
  })
end

function M.stop()
  api.nvim_create_augroup("weld_sessions", { clear = true })
end

--- Session files, the last saved one first.
function M.list()
  local files, saved = vim.fn.glob(vim.fn.fnameescape(dir) .. "*.vim", true, true), {}
  for _, file in ipairs(files) do
    local stat = vim.uv.fs_stat(file)
    saved[file] = stat and stat.mtime.sec or 0
  end
  table.sort(files, function(a, b)
    return saved[a] > saved[b]
  end)
  return files
end

--- Restore the session of `cwd` (default: the current directory) or the last one. Returns whether there was one.
function M.load(opts)
  opts = opts or {}
  local files = opts.last and { M.list()[1] } or files_of(opts.cwd or vim.fn.getcwd())
  for _, file in ipairs(files) do
    if vim.fn.filereadable(file) == 1 then
      fire("LoadPre")
      vim.cmd("silent! source " .. vim.fn.fnameescape(file))
      fire("LoadPost")
      return true
    end
  end
  return false
end

function M.select()
  local items, seen = {}, {}
  for _, file in ipairs(M.list()) do
    local cwd, branch = unpack(vim.split(file:sub(#dir + 1, -5), "%%", { plain = true }))
    cwd = cwd:gsub("%%", "/")
    if not seen[cwd] then
      seen[cwd] = true
      items[#items + 1] = { session = file, dir = cwd, branch = branch }
    end
  end
  vim.ui.select(items, {
    prompt = "Select a session: ",
    format_item = function(item)
      return vim.fn.fnamemodify(item.dir, ":p:~")
    end,
  }, function(item)
    if item then
      vim.fn.chdir(item.dir)
      M.load()
    end
  end)
end

function M.setup(opts)
  opts = opts or {}
  dir = opts.dir and vim.fs.normalize(opts.dir) .. "/" or dir
  need = opts.need or need
  -- Only once a file was read or one of the keys was used, so that a bare start does not save anything.
  api.nvim_create_autocmd("BufReadPre", {
    group = api.nvim_create_augroup("weld_sessions", { clear = true }),
    callback = M.start,
  })
  local function map(lhs, desc, run)
    vim.keymap.set("n", lhs, function()
      if #api.nvim_get_autocmds({ group = "weld_sessions", event = "BufReadPre" }) > 0 then
        M.start()
      end
      run()
    end, { desc = desc })
  end

  map("<leader>qs", "Restore Session", M.load)
  map("<leader>qS", "Select Session", M.select)
  map("<leader>ql", "Restore Last Session", function()
    M.load({ last = true })
  end)
  map("<leader>qd", "Don't Save Current Session", M.stop)
end

return M
