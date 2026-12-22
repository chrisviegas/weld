-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

local function step(cmd, permission)
  return function()
    if (not permission or ask.permit(permission)) and git.try({ "bisect", cmd }, { long = true }) then
      git.event("Bisect", { type = cmd })
    end
  end
end

--- The bad and the good revision, or nil.
local function revisions(p)
  local commits = p.env.commits or {}
  if #commits > 1 then
    local a, b = commits[1], commits[#commits]
    if git.is_ancestor(b, a) then
      return a, b
    elseif git.is_ancestor(a, b) then
      return b, a
    end
    git.warn(("The first revision selected (%s) has to be an ancestor of the last one (%s)"):format(a, b))
    return
  end
  local refs = common.revisions(commits)
  local bad = ask.pick(refs, { prompt = "Start bisect with bad revision" })
  local good = bad and ask.pick(common.without(refs, bad), { prompt = "Good revision" })
  if not good then
    return
  elseif not git.is_ancestor(good, bad) then
    git.warn(("The good revision (%s) has to be an ancestor of the bad one (%s)"):format(good, bad))
    return
  end
  return bad, good
end

local function run()
  local command = ask.input("Bisect shell command")
  if command then
    -- git wants a program: let the shell read what was typed.
    git.try({ "bisect", "run", "sh", "-c", command }, { long = true })
  end
end

local function start(scripted)
  return function(p)
    if common.is_dirty() then
      git.warn("Cannot bisect with uncommitted changes")
      return
    end
    local bad, good = revisions(p)
    if not bad then
      return
    end
    git.info("Bisecting...")
    if git.try(git.merge({ "bisect", "start" }, p:arguments(), { bad, good }), { long = true }) then
      git.event("Bisect", { type = "start" })
      if scripted then
        run()
      end
    end
  end
end

return function(env)
  local state = git.state.bisect
  popup.open({
    name = "NeogitBisectPopup",
    args = not state and {
      popup.switch("r", "no-checkout", "Don't checkout commits"),
      popup.switch("p", "first-parent", "Follow only first parent of a merge"),
    } or nil,
    actions = {
      not state and {
        "Bisect",
        { "B", "Start", start(false) },
        { "S", "Scripted", start(true) },
      } or state.finished and {
        "Actions",
        { "r", "Reset", step("reset") },
      } or {
        "Actions",
        { "b", "Bad", step("bad") },
        { "g", "Good", step("good") },
        { "s", "Skip", step("skip") },
        { "r", "Reset", step("reset", "End bisection?") },
        { "S", "Run script", run },
      },
    },
    env = env,
  })
end
