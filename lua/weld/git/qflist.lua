-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- Hunks in the quickfix or location list.
local M = {}

local api = vim.api
local git = require("weld.git")
local Repo = require("weld.git.repo")

local KIND = { add = "Added", delete = "Removed", change = "Changed" }

local function add(items, where, hunks)
  for _, h in ipairs(hunks) do
    local function range(side)
      return side.start .. (side.count ~= 1 and "," .. side.count or "")
    end
    local line = (h.added.lines[1] or h.removed.lines[1] or ""):gsub("%z", "<NUL>")
    items[#items + 1] = vim.tbl_extend("error", where, {
      lnum = h.added.start,
      text = ("%-7s (-%s +%s): %s"):format(KIND[h.type], range(h.removed), range(h.added), line),
    })
  end
end

--- The unstaged hunks of every changed file, also those that are not open.
local function add_repo(items, repo)
  local out = repo:git({ "status", "--porcelain", "-z", "--ignore-submodules", "--untracked-files=no" })
  local fields, i = vim.split(out, "\0", { plain = true, trimempty = true }), 1
  while fields[i] do
    local status, path = fields[i]:sub(1, 2), fields[i]:sub(4)
    i = i + (status:find("[RC]") and 2 or 1) -- the origin follows
    local deleted = status:find("D") ~= nil
    local file = repo.toplevel .. "/" .. path
    local stat = vim.uv.fs_stat(file)
    if (deleted or (status:sub(2, 2) == "M" and stat and stat.type == "file")) and repo:check_attr("diff", path) ~= "unset" then
      local filter = repo:filter(path)
      local old = repo:blob(":0:" .. path, path, nil, filter) or deleted and repo:blob("HEAD:" .. path, path, nil, filter)
      local new = { "" }
      if not deleted then
        local f = assert(io.open(file, "rb"))
        new = vim.split(f:read("*a"), "\n", { plain = true })
        f:close()
      end
      add(items, { filename = file }, git.run_diff(old or { "" }, new))
    end
  end
end

--- See weld.git.setqflist. Must run in a task.
function M.set(target, opts)
  local items = {}
  if target == "all" then
    local repos = {}
    for _, buf in ipairs(api.nvim_list_bufs()) do
      local s = git.attached(buf)
      if s then
        repos[s.repo.gitdir] = s.repo
      end
    end
    local here = Repo.get(vim.fn.getcwd())
    if here then
      repos[here.gitdir] = here
    end
    for _, repo in pairs(repos) do
      add_repo(items, repo)
    end
    if here then
      here:unref()
    end
  else
    local bufs = target == "attached" and api.nvim_list_bufs()
      or { (target or 0) == 0 and api.nvim_get_current_buf() or target }
    for _, buf in ipairs(bufs) do
      local s = git.attached(buf)
      if s and s.hunks then
        add(items, { bufnr = buf }, s.hunks)
      end
    end
  end
  local list = { items = items, title = "Hunks" }
  if opts.use_location_list then
    vim.fn.setloclist(opts.nr or 0, {}, " ", list)
  else
    vim.fn.setqflist({}, " ", list)
  end
  if opts.open ~= false then
    require("weld.trouble").open(opts.use_location_list and "loclist" or "quickfix")
  end
end

return M
