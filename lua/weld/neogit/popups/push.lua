-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

--- git creates the upstream itself when it is told to.
local function sets_upstream(branch)
  local mode = git.config("push.default")
  return git.config("push.autoSetupRemote") == "true"
    and (mode == "current" or mode == "simple" or mode == "upstream")
    and not git.config("branch." .. branch .. ".remote", "local")
end

local function push(args, remote, branch, set_upstream)
  if set_upstream or branch and sets_upstream(branch) then
    table.insert(args, "--set-upstream")
  end
  if vim.tbl_contains(args, "--force-with-lease") then
    table.insert(args, "--force-if-includes")
  end
  local name = branch and remote .. "/" .. branch or remote
  git.info("Pushing to " .. name)
  local function run()
    return git.run(git.merge({ "push" }, args, { remote }, { branch }), { pty = true })
  end
  local r = run()
  if r.code == 128 then
    git.info(table.concat(r.stdout, "\n"))
    return
  end
  local forced = vim.tbl_contains(args, "--force") or vim.tbl_contains(args, "--force-with-lease")
  if not r.ok and not forced and table.concat(r.stdout):find("Updates were rejected", 1, true) then
    if ask.permit("Your branch has diverged from the remote branch. Do you want to force push with lease?") then
      table.insert(args, "--force-with-lease")
      r = run()
    end
  end
  if r.ok then
    git.info("Pushed to " .. name)
    git.event("PushComplete")
  else
    git.error("Failed to push to " .. name)
  end
end

local function choose_remote(prompt)
  local remotes = git.state.remotes
  return #remotes == 1 and remotes[1] or ask.pick(remotes, { prompt = prompt })
end

--- Push refs to a remote the user chooses. refs(remote) may return nil to give up.
local function push_to_remote(prompt, args, refs)
  return function(p)
    local remote = choose_remote(prompt)
    local ref = remote and refs and refs()
    if remote and (ref or not refs) then
      push(git.merge(args, p:arguments()), remote, ref)
    end
  end
end

local function to_upstream(p)
  local remote, branch = nil, git.state.branch
  local up = git.state.upstream
  if up then
    push(p:arguments(), up.remote, up.branch)
    return
  end
  remote = git.upstream_remote() or ask.pick(git.state.remotes, { prompt = "remote" })
  if remote then
    push(p:arguments(), remote, branch, true)
  end
end

local function other(p)
  local source = ask.pick(git.unique(git.merge({ p.env.commit }, git.locals(), git.heads())), { prompt = "push" })
  if not source then
    return
  end
  local targets = git.remote_branches()
  for _, remote in ipairs(git.state.remotes) do
    table.insert(targets, 1, remote .. "/" .. source)
  end
  local target = ask.pick(git.unique(targets), { prompt = "push " .. source .. " to" })
  local remote, branch = git.parse_remote_branch(target or "")
  if remote and branch then
    push(p:arguments(), remote, source .. ":" .. branch)
  end
end

local function a_tag(p)
  local tag = ask.pick(git.tags(), { prompt = "Push tag" })
  local remote = tag and choose_remote(("Push %s to remote"):format(tag))
  if remote then
    push(p:arguments(), remote, "refs/tags/" .. tag)
  end
end

return function(env)
  local current = git.state.branch
  local default = git.config("remote.pushDefault")
  local default_ref = current and default and default .. "/" .. current
  local ref = common.push_remote_ref()
  popup.open({
    name = "NeogitPushPopup",
    args = {
      popup.switch("f", "force-with-lease", "Force with lease", { forget = true, incompatible = { "force" } }),
      popup.switch("F", "force", "Force", { forget = true, incompatible = { "force-with-lease" } }),
      popup.switch("h", "no-verify", "Disable hooks"),
      popup.switch("d", "dry-run", "Dry run"),
      popup.switch("u", "set-upstream", "Set the upstream before pushing"),
      popup.switch("T", "tags", "Include all tags"),
      popup.switch("t", "follow-tags", "Include related annotated tags"),
    },
    actions = {
      current and {
        "Push " .. current .. " to",
        { "p", ref or default_ref and default_ref .. ", creating it" or "pushRemote, setting that", function(p)
          local remote = common.need_push_remote()
          if remote then
            push(p:arguments(), remote, current)
          end
        end },
        { "u", common.upstream_label(), to_upstream },
        { "e", "elsewhere", function(p)
          local target = ask.pick(git.remote_branches(), { prompt = "push" })
          local remote, branch = git.parse_remote_branch(target or "")
          if remote and branch then
            push(p:arguments(), remote, current .. ":" .. branch)
          end
        end },
      },
      {
        "Push",
        { "o", "another branch", other },
        { "r", "explicit refspec", push_to_remote("Push to remote", { "-v" }, function()
          return ask.pick(git.merge({ "HEAD" }, git.locals()), { prompt = "Push refspec" })
        end) },
        { "m", "matching branches", push_to_remote("Push matching branches to", { "-v" }, function()
          return ":"
        end) },
        { "T", "a tag", a_tag },
        { "t", "all tags", push_to_remote("Push tags to remote", { "--tags" }) },
      },
      { "Configure", { "C", "Set variables...", common.configure } },
    },
    highlight = git.unique({ current, common.upstream_ref(), ref, default_ref }, 4),
    bold = { "pushRemote", "@{upstream}" },
    env = { commit = env.commit },
  })
end
