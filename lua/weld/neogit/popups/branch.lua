-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")
local views = require("weld.neogit.views")
local worktree = require("weld.neogit.popups.worktree_actions")

local function switch_to(args, name)
  git.event("PreBranchCheckout", { branch_name = name })
  local ok, r = git.try(git.merge({ "checkout" }, args, { name }))
  if ok then
    git.event("BranchCheckout", { branch_name = name })
  end
  return ok, r
end

local function checkout(p, name)
  if not name then
    return
  end
  local ok, r = switch_to(p:arguments(), name)
  if ok then
    git.info("Checked out branch " .. name)
  else
    git.error(table.concat(r.stderr, "\n"))
  end
end

--- Create a branch. Returns false when git refuses.
local function create(name, base)
  if not git.run(git.merge({ "branch", name }, { base })).ok then
    git.warn("Branch " .. name .. " already exists.")
    return false
  end
  git.event("BranchCreate", { branch_name = name, base = base })
  return true
end

local function create_from(p, prompt, then_checkout, name)
  local commits = p.env.commits or {}
  local base = ask.pick(
    common.revisions({ p.env.ref, commits[1], git.state.branch or "HEAD" }),
    { prompt = prompt, refocus = false }
  )
  if not base then
    return
  end
  local suggested = p.env.suggested
  for _, remote in ipairs(git.state.remotes) do
    if not suggested and vim.startswith(base, remote .. "/") then
      suggested = base:sub(#remote + 2)
    end
  end
  name = name or ask.input("Create branch", { dashes = true, default = suggested })
  if name and create(name, base) then
    if then_checkout then
      checkout(p, name)
    else
      git.info("Created branch " .. name)
    end
  end
end

--- Move the commits that upstream lacks to a new branch.
local function spin(off)
  return function()
    if not off and common.is_dirty() then
      git.info("Staying on HEAD due to uncommitted changes")
      off = true
    end
    local name = ask.input(off and "Spin-off branch" or "Spin-out branch", { dashes = true })
    if not name or not create(name) then
      return
    end
    local current, upstream = git.state.branch, common.upstream_ref()
    if off then
      switch_to({}, name)
    end
    if upstream and off then
      git.try({ "update-ref", "-m", "reset: moving to " .. upstream, "refs/heads/" .. current, upstream })
    elseif upstream and git.try({ "reset", "--hard", upstream }) then
      git.event("Reset", { commit = name, mode = "hard" })
    end
  end
end

local function checkout_local(p)
  local locals = common.without(git.locals(), git.state.branch)
  local remotes = vim.tbl_filter(function(name)
    local branch = name:match("/(.*)$")
    return branch ~= nil and not vim.tbl_contains(locals, branch)
  end, git.remote_branches())
  local target = ask.pick(git.merge(locals, remotes), { prompt = "branch", refocus = false })
  if not target then
    return
  elseif vim.tbl_contains(remotes, target) then
    git.event("PreBranchCheckout", { branch_name = target })
    local ok, r = git.try(git.merge({ "checkout", "--track" }, p:arguments(), { target }))
    if not ok then
      git.error(table.concat(r.stderr, "\n"))
    else
      git.info("Created local branch " .. target .. " tracking remote")
      git.event("BranchCheckout", { branch_name = target })
    end
  elseif vim.tbl_contains(locals, target) then
    checkout(p, target)
  else
    target = target:gsub("%s", "-")
    create_from(p, "Create " .. target .. " starting at", true, target)
  end
end

local function rename()
  local old = ask.pick(git.locals(), { refocus = false })
  local new = old and ask.input(("Rename '%s' to"):format(old), { dashes = true, default = old })
  if not new then
    return
  end
  if git.run({ "branch", "--move", old, new }).ok then
    git.info(("Renamed '%s' to '%s'"):format(old, new))
    git.event("BranchRename", { branch_name = old, new_name = new })
  else
    git.warn(("Couldn't rename '%s' to '%s'"):format(old, new))
  end
end

local M = {}

--- commits: offered first.
function M.reset(commits)
  local current = git.state.branch
  if not current then
    git.warn("Cannot reset with detached HEAD")
    return
  end
  if common.is_dirty() and not ask.permit("Uncommitted changes will be lost. Proceed?") then
    return
  end
  local options = git.unique(git.merge(
    commits,
    { common.push_remote_ref() },
    { common.upstream_ref() },
    git.branches(),
    git.tags(),
    (git.query({ "reflog", "show", "--format=%h", "stash" }, { visible = true })),
    git.heads()
  ))
  local to = ask.pick(options, { prompt = ("reset %s to"):format(current) })
  if not to then
    return
  end
  -- git moves the branch and writes its reflog itself.
  if git.try({ "reset", "--hard", to }) then
    git.info(("Reset '%s' to '%s'"):format(current, to))
    git.event("BranchReset", { branch_name = current, resetting_to = to })
  else
    git.error("Couldn't reset branch.")
  end
end

local function delete(p)
  local target = ask.pick(
    git.unique(git.merge({ p.env.ref }, git.branches())),
    { prompt = "Delete branch", refocus = false }
  )
  if not target then
    return
  end
  local remote, name = git.parse_remote_branch(target)
  local done, shown = false, target
  if not name then
    git.warn(("No branch %q"):format(target))
    return
  elseif remote ~= "." then
    if not ask.permit(("Delete remote branch '%s'?"):format(target)) then
      return
    end
    done = git.try({ "push", "--delete", remote, name }, { pty = true, silent = true })
    shown = "remote branch '" .. target
  elseif name == git.state.branch then
    local upstream = common.upstream_ref()
    local choices = git.merge(
      { "&detach HEAD and delete" },
      { upstream and ("&checkout %s and delete"):format(upstream) or nil },
      { "&abort" }
    )
    local choice = ask.choice(("Branch '%s' is currently checked out."):format(name), choices, #choices)
    if choice == "a" or not git.try({ "checkout", choice == "d" and "--detach" or upstream }) then
      return
    end
    done = views.delete_branch(name)
    if not done then
      git.try({ "checkout", name })
    end
    shown = "branch '" .. name
  else
    done = views.delete_branch(name)
    shown = "branch '" .. name
  end
  if done then
    git.info("Deleted " .. shown .. "'")
    git.event("BranchDelete", { branch_name = name })
  end
end

local function pull_request()
  local url = git.web_url("pull_request", { branch_name = git.state.branch }, function()
    local targets = {}
    for _, b in ipairs(git.remote_branches()) do
      targets[#targets + 1] = b:match("^origin/(.*)")
    end
    return ask.pick(targets, { prompt = "Select target branch" })
  end)
  if url then
    git.info(("Opening %q in your browser."):format(url))
    vim.ui.open(url)
  else
    git.warn("Pull request URL template not found for this branch's upstream")
  end
end

function M.open(env)
  local branch = git.state.branch
  popup.open({
    name = "NeogitBranchPopup",
    config = branch and {
      "Configure branch",
      common.description_variable(branch),
      common.merge_variable(branch),
      popup.variable("m", "branch." .. branch .. ".remote", { passive = true }),
      common.rebase_variable("R", branch),
      popup.variable("p", "branch." .. branch .. ".pushRemote", { options = common.remote_options() }),
    },
    args = {
      popup.switch("r", "recurse-submodules", "Recurse submodules when checking out an existing branch"),
    },
    actions = {
      {
        "Checkout",
        { "b", "branch/revision", function(p)
          local options = common.without(common.revisions(git.merge({ p.env.ref }, p.env.commits)), git.state.branch)
          checkout(p, ask.pick(options, { refocus = false }))
        end },
        { "l", "local branch", checkout_local },
        { "r", "recent branch", function(p)
          checkout(p, ask.pick(git.recent_branches()))
        end },
      },
      {
        "",
        { "c", "new branch", function(p)
          create_from(p, "Create and checkout branch starting at", true)
        end },
        { "s", "new spin-off", spin(true) },
        { "w", "new worktree", worktree.checkout },
      },
      {
        "Create",
        { "n", "new branch", function(p)
          create_from(p, "Create branch starting at", false)
        end },
        { "S", "new spin-out", spin(false) },
        { "W", "new worktree", worktree.create },
      },
      {
        "Do",
        { "C", "Configure...", function()
          local name = ask.pick(git.locals(), { refocus = false })
          if name then
            require("weld.neogit.popups.branch_config")({ branch = name })
          end
        end },
        { "m", "rename", rename },
        { "X", "reset", function(p)
          M.reset(p.env.commits)
        end },
        { "D", "delete", delete },
        common.upstream_ref() ~= nil and { "o", "pull request", pull_request },
      },
    },
    env = env,
  })
end

return setmetatable(M, { __call = function(_, env)
  M.open(env)
end })
