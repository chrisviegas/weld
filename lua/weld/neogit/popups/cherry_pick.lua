-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

--- Commits to work on, oldest first.
local function chosen(p)
  if #(p.env.commits or {}) > 0 then
    return p.env.commits
  end
  local header = "Select one or more commits to cherry pick with <cr>, or <esc> to abort"
  return vim.iter(require("weld.neogit.views").select_commits({ "--max-count=256" }, header)):rev():totable()
end

local function pick(commits, args)
  local edit = vim.tbl_contains(args, "--edit")
  local r = git.run(git.merge({ "cherry-pick" }, args, commits), {
    env = edit and require("weld.neogit.editor").env() or nil,
    pty = edit,
  })
  if r.ok then
    git.event("CherryPick", { commits = commits })
  else
    git.error("Cherry Pick failed. Resolve conflicts before continuing")
  end
  return r.ok
end

--- Move commits (oldest first) from branch src to dst, made at start when it doesn't exist.
--- stay: end up on dst.
local function move(commits, src, dst, args, start, stay)
  if not git.branch_exists(dst) then
    if not git.try({ "branch", dst, start }) then
      return
    end
  end
  if dst ~= git.state.branch and not git.try({ "checkout", dst }) then
    return
  end
  local tip, keep = commits[#commits], commits[1] .. "^"
  if not pick(commits, args) then
    return
  end
  local full = git.query1({ "rev-parse", "--symbolic-full-name", src })
  if git.is_ancestor(src, tip) then
    git.try({ "update-ref", "-m", "reset: moving to " .. keep, full, keep, tip })
    if not stay then
      git.try({ "checkout", src })
    end
    return
  end
  local short = vim.tbl_map(function(oid)
    return git.query1({ "rev-parse", "--short", oid })
  end, commits)
  if not git.try({ "checkout", src })
    or not common.rebase_instantly(commits[1], nil, ("/^pick (%s)/d"):format(table.concat(short, "|")))
  then
    git.error("Picking failed - Fix things manually before continuing.")
  elseif stay then
    git.try({ "checkout", dst })
  end
end

--- The selected commits, or those of a branch the user picks that HEAD lacks.
local function cherries(p, verb)
  local commits = p.env.commits or {}
  if #commits > 1 then
    return commits
  end
  local ref = ask.pick(git.unique(git.merge(commits, git.branches())), { prompt = verb .. " cherry" })
  if not ref then
    return {}
  elseif ref == commits[1] then
    return commits
  end
  commits = vim.iter(git.cherries("HEAD", ref)):rev():map(function(c)
    return c.oid
  end):totable()
  return #commits > 0 and commits or { git.oid(ref) }
end

local function count(commits)
  return ("%d cherr%s"):format(#commits, #commits > 1 and "ies" or "y")
end

local function donate(p)
  local commits = cherries(p, "Donate")
  if #commits == 0 then
    return
  end
  local src = git.state.branch
  if not git.is_ancestor(commits[1], "HEAD") then
    git.error("Cannot donate cherries that are not reachable from HEAD")
    return
  elseif not src then
    git.error("Cannot donate cherries: not on a branch")
    return
  end
  local dst = ask.pick(common.without(git.branches(), src), { prompt = ("Move %s to branch"):format(count(commits)) })
  if dst then
    git.info(("Moved %s from %q to %q"):format(count(commits), src, dst))
    move(commits, src, dst, p:arguments())
  end
end

local function harvest(p)
  local current = git.state.branch
  local commits = current and cherries(p, "Harvest") or {}
  if #commits == 0 then
    return
  elseif git.is_ancestor(commits[1], "HEAD") then
    git.error("Cannot harvest cherries that are reachable from HEAD")
    return
  end
  local branches = git.query({ "branch", "--format=%(refname:short)", "--contains", commits[1] })
  local branch = branches[1]
  if #branches > 1 then
    branch = ask.pick(branches, { prompt = ("Remove %s from branch"):format(count(commits)) })
  end
  if branch then
    git.info(("Harvested %s"):format(count(commits)))
    move(commits, branch, current, p:arguments(), nil, true)
  end
end

local function spin(off)
  return function(p)
    local commits = chosen(p)
    if #commits == 0 then
      return
    end
    local src = git.state.branch
    if not src then
      git.error("Cannot spin out/off: not on a branch")
      return
    end
    local name = ask.input(off and "Spin-off to branch" or "Spin-out to branch", { dashes = true })
    if not name then
      return
    elseif git.branch_exists(name) then
      git.error("Branch '" .. name .. "' already exists")
      return
    end
    move(commits, src, name, p:arguments(), commits[1] .. "^", off)
  end
end

local function step(flag)
  return function()
    git.try({ "cherry-pick", flag }, { env = { GIT_EDITOR = ":" } })
  end
end

return function(env)
  local busy = git.state.sequencer ~= nil
  popup.open({
    name = "NeogitCherryPickPopup",
    args = not busy and {
      popup.option("m", "mainline", "", "Replay merge relative to parent", { key_prefix = "-" }),
      common.strategy("="),
      popup.switch("F", "ff", "Attempt fast-forward", { on = true, incompatible = { "edit" } }),
      popup.switch("x", "x", "Reference cherry in commit message", { prefix = "-" }),
      popup.switch("e", "edit", "Edit commit messages", { incompatible = { "ff" } }),
      popup.switch("s", "signoff", "Add Signed-off-by lines"),
      common.gpg_sign(),
    } or nil,
    actions = busy and {
      {
        "Cherry Pick",
        { "A", "continue", step("--continue") },
        { "s", "skip", step("--skip") },
        { "a", "abort", step("--abort") },
      },
    } or {
      {
        "Apply here",
        { "A", "Pick", function(p)
          local commits = chosen(p)
          if #commits > 0 then
            pick(commits, p:arguments())
          end
        end },
        { "a", "Apply", function(p)
          local commits = chosen(p)
          if #commits > 0 then
            pick(commits, git.merge({ "--no-commit" }, common.without(p:arguments(), "--ff")))
          end
        end },
        { "h", "Harvest", harvest },
        { "m", "Squash", function(p)
          local ref = ask.pick(common.revisions(p.env.commits, false), { prompt = "Squash" })
          if ref then
            common.merge(ref, { "--squash" })
          end
        end },
      },
      {
        "Apply elsewhere",
        { "d", "Donate", donate },
        { "n", "Spinout", spin(false) },
        { "s", "Spinoff", spin(true) },
      },
    },
    env = env,
  })
end
