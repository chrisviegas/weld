-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

local function pull(p, remote, branch, set_upstream)
  if not (remote and branch) then
    return
  end
  local name = remote .. "/" .. branch
  git.info("Pulling from " .. name)
  local r = git.run(
    git.merge({ "pull" }, p:arguments(), { set_upstream and "--set-upstream" or nil }, { remote, branch }),
    { env = require("weld.neogit.editor").env(), pty = true }
  )
  if r.ok then
    git.info("Pulled from " .. name)
    git.event("PullComplete")
  else
    git.error("Failed to pull from " .. name)
    if r.code == 128 then
      git.info(table.concat(r.stdout, "\n"))
    end
  end
end

return function()
  local current = git.state.branch
  popup.open({
    name = "NeogitPullPopup",
    config = { current and common.rebase_variable("r", current) or nil },
    args = {
      popup.switch("f", "ff-only", "Fast-forward only"),
      popup.switch("r", "rebase", "Rebase local commits", { forget = true }),
      popup.switch("a", "autostash", "Autostash"),
      popup.switch("t", "tags", "Fetch tags"),
      popup.switch("F", "force", "Force", { forget = true }),
    },
    actions = {
      {
        current and "Pull into " .. current .. " from" or "Pull from",
        current ~= nil and { "p", common.push_remote_label(), function(p)
          pull(p, common.need_push_remote(), current)
        end },
        current ~= nil and { "u", common.upstream_label(), function(p)
          local up = git.state.upstream
          if up then
            pull(p, up.remote, up.branch)
            return
          end
          local target = ask.pick(git.remote_branches(), { prompt = "set upstream" })
          if target then
            local remote, branch = git.parse_remote_branch(target)
            pull(p, remote, branch, true)
          end
        end },
        { "e", "elsewhere", function(p)
          local target = ask.pick(git.remote_branches(), { prompt = "pull" })
          if target then
            pull(p, git.parse_remote_branch(target))
          end
        end },
      },
      { "Configure", { "C", "Set variables...", common.configure } },
    },
    highlight = git.unique({ current, common.upstream_ref(), common.push_remote_ref() }, 3),
    bold = { "pushRemote", "@{upstream}" },
  })
end
