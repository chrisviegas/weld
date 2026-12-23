-- Derived from neogit (MIT, NeogitOrg)
local M = {}

local ask = require("weld.neogit.ask")
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")

--- A path to put a worktree at. A directory that exists gets one named after the branch inside.
local function ask_path(prompt, branch)
  local path = ask.input(prompt, { completion = "dir", default = vim.fs.normalize(vim.uv.cwd() .. "/..") .. "/" })
  if path and branch and vim.uv.fs_stat(path) then
    path = vim.fs.joinpath(path, branch)
  end
  return path and vim.fn.fnamemodify(path, ":p"):gsub("/$", "")
end

local function ask_ref(prompt)
  return ask.pick(common.revisions(), { prompt = prompt })
end

local function go_to(path)
  require("weld.git.home").go_to(path)
end

local function add(ref, path)
  local ok, r = git.try({ "worktree", "add", path, ref })
  if not ok then
    git.error(r.stderr[#r.stderr])
    return
  end
  local cwd = vim.uv.cwd()
  git.info("Added worktree")
  go_to(path)
  git.event("WorktreeCreate", {
    old_cwd = cwd,
    new_cwd = path,
    copy_if_present = function(name, callback)
      local from, to = vim.fs.joinpath(cwd, name), vim.fs.joinpath(path, name)
      if vim.uv.fs_stat(from) and not vim.uv.fs_stat(to) and vim.uv.fs_copyfile(from, to) and callback then
        callback()
      end
    end,
  })
end

--- Paths of the worktrees with a branch; the main one first.
function M.list()
  local out, path = {}, nil
  for _, l in ipairs((git.query({ "worktree", "list", "--porcelain" }))) do
    path = l:match("^worktree (.*)$") or path
    if l:match("^branch ") then
      out[#out + 1] = path
    end
  end
  return out
end

local function is_main(path)
  return vim.fn.isdirectory(path .. "/.git") == 1
end

local function choose(prompt, wanted)
  local paths = vim.tbl_filter(wanted, M.list())
  if #paths == 0 then
    git.info("No worktrees present")
    return
  end
  return ask.pick(paths, { prompt = prompt })
end

local function linked(path)
  return not is_main(path)
end

function M.checkout()
  local ref = ask_ref("checkout")
  local path = ref and ask_path(("Checkout '%s' in new worktree"):format(ref), ref)
  if path then
    add(ref, path)
  end
end

function M.create()
  local path = ask_path("Create worktree")
  local ref = path and ask_ref("Create and checkout branch starting at")
  local name = ref and ask.input("Create branch", { dashes = true })
  if name and git.try({ "branch", name, ref }) then
    add(name, path)
  end
end

function M.move()
  local from = choose("move worktree", linked)
  local to = from and ask_path("Move worktree to")
  if to and git.try({ "worktree", "move", from, to }) then
    git.info(("Moved worktree to %s"):format(to))
    if from == git.state.root then
      go_to(to)
    end
  end
end

function M.delete()
  local path = choose("delete worktree", linked)
  if path then
    M.remove(path)
  end
end

--- Remove a worktree and, when asked to, the branch it had. Returns false when nothing changed.
function M.remove(path, branch)
  if is_main(path) then
    git.warn("This is the repository itself")
    return false
  elseif not ask.permit(("Remove the worktree %s?"):format(vim.fn.fnamemodify(path, ":~"))) then
    return false
  end
  -- Run from the main worktree: this one may be the one that goes away.
  local main = vim.iter(M.list()):find(is_main)
  local cwd = main or git.state.commondir
  if path == git.state.root and main then
    go_to(main)
  end
  local ok = git.run({ "worktree", "remove", path }, { cwd = cwd }).ok
  if not ok and ask.permit("Worktree has untracked or modified files. Remove anyways?") then
    ok = git.try({ "worktree", "remove", path, "--force" }, { cwd = cwd })
  end
  if ok then
    git.info("Worktree removed")
    if branch and git.branch_exists(branch) and ask.permit(("Delete the branch %s too?"):format(branch)) then
      require("weld.neogit.views").delete_branch(branch)
    end
  end
end

function M.visit()
  local path = choose("visit worktree", function(path)
    return path ~= git.state.root
  end)
  if path then
    go_to(path)
  end
end

return M
