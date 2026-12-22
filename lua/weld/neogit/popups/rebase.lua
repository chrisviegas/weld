-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

local function onto(p, ref)
  if ref then
    common.rebase(git.merge(p:arguments(), { ref }), { commit = ref }, "Rebased onto '" .. ref .. "'")
  end
end

local function interactively(p, commit)
  commit = commit
    or common.commit({}, "Select a commit with <cr> to rebase it and all commits above it, or <esc> to abort")
  if not commit then
    return
  elseif not git.is_ancestor(commit, "HEAD") then
    git.warn("Commit isn't an ancestor of HEAD")
    return
  end
  if git.query1({ "rev-list", "--merges", commit .. "..HEAD" }) then
    local choice = ask.choice("Proceed despite merge in rebase range?", { "&continue", "&select other", "&abort" }, 1)
    if choice == "s" then
      return interactively(p)
    elseif choice == "a" then
      return
    end
  end
  common.rebase(
    git.merge({ "--interactive" }, common.without(p:arguments(), "--interactive"), { common.from(commit) }),
    { commit = commit },
    "Rebased successfully"
  )
end

local function subset(p)
  local base = ask.pick(git.branches(), { prompt = "rebase subset onto" })
  if not base then
    return
  end
  local start = p.env.commit
  if not start or not git.is_ancestor(start, "HEAD") then
    start = common.commit(
      {},
      "Select a commit with <cr> to rebase it and commits above it onto " .. base .. ", or <esc> to abort",
      { "HEAD" }
    )
  end
  if start then
    common.rebase(
      git.merge(p:arguments(), { "--onto", base, common.from(start) }),
      { commit = base },
      "Rebased onto '" .. base .. "'"
    )
  end
end

local function autosquash(p)
  local commit = p.env.commit
  local base
  if commit and git.is_ancestor(commit, "HEAD") then
    base = common.from(commit)
  else
    base = git.query1({ "merge-base", "HEAD", "HEAD@{upstream}" })
  end
  if base then
    common.rebase(
      git.unique(git.merge({ "--interactive" }, p:arguments(), { "--autosquash", "--keep-empty", base })),
      { commit = base },
      "Rebased successfully"
    )
  end
end

local function reword(p)
  local commit = common.commit(p.env, "Select a commit to with <cr> to reword its message, or <esc> to abort")
  if not commit then
    return
  end
  local message = git.query({ "log", "-1", "--format=%B", commit })
  if message[#message] == "" then
    table.remove(message)
  end
  local ok = require("weld.neogit.editor").run(
    { "commit", "--only", "--allow-empty", "--edit", ("--message=amend! %s\n\n%s"):format(commit, table.concat(message, "\n")) },
    { event = "CommitComplete", success = "Commit Updated" }
  )
  if ok then
    common.rebase_instantly(commit)
  end
end

--- Change what the rebase does with one commit.
local function with_action(action, header)
  return function(p)
    local commit = common.commit(p.env, header)
    if commit then
      local short = git.query1({ "rev-parse", "--short", commit })
      common.rebase_instantly(commit, nil, ("s/^pick (%s)/%s \\1/"):format(short, action))
    end
  end
end

local function step(flag)
  return function()
    local r = git.run({ "rebase", flag }, { env = require("weld.neogit.editor").env(), pty = true })
    if not r.ok then
      git.error(git.output(r))
    end
  end
end

return function(env)
  local branch, base = git.state.branch, git.base_branch()
  if git.state.rebase then
    popup.open({
      name = "NeogitRebasePopup",
      actions = {
        {
          "Actions",
          { "r", "Continue", step("--continue") },
          { "s", "Skip", step("--skip") },
          { "e", "Edit", step("--edit-todo") },
          { "a", "Abort", function()
            if ask.permit("Abort rebase?") then
              step("--abort")()
            end
          end },
        },
      },
    })
    return
  end
  popup.open({
    name = "NeogitRebasePopup",
    args = {
      popup.switch("k", "keep-empty", "Keep empty commits"),
      popup.option("r", "rebase-merges", "", "Rebase merges", {
        choices = { "no-rebase-cousins", "rebase-cousins" },
        key_prefix = "-",
      }),
      popup.switch("u", "update-refs", "Update branches"),
      popup.switch("d", "committer-date-is-author-date", "Use author date as committer date"),
      popup.switch("t", "ignore-date", "Use current time as author date"),
      popup.switch("a", "autosquash", "Autosquash"),
      popup.switch("A", "autostash", "Autostash", { on = true }),
      popup.switch("i", "interactive", "Interactive"),
      popup.switch("h", "no-verify", "Disable hooks"),
      common.gpg_sign(),
    },
    actions = {
      {
        "Rebase " .. (branch and branch .. " " or "") .. "onto",
        { "p", common.push_remote_label(), function(p)
          local remote = branch and common.need_push_remote()
          onto(p, remote and ("refs/remotes/%s/%s"):format(remote, branch))
        end },
        { "u", common.upstream_label(), function(p)
          onto(p, common.upstream_ref() or ask.pick(git.branches()))
        end },
        { "e", "elsewhere", function(p)
          onto(p, ask.pick(git.branches()))
        end },
        base ~= nil and base ~= branch and { "b", base, function(p)
          onto(p, base)
        end },
      },
      {
        "Rebase",
        { "i", "interactively", function(p)
          interactively(p, p.env.commit)
        end },
        { "s", "a subset", subset },
      },
      {
        "",
        { "m", "to modify a commit", with_action("edit", "Select a commit to edit with <cr>, or <esc> to abort") },
        { "w", "to reword a commit", reword },
        { "d", "to remove a commit", with_action("drop", "Select a commit to remove with <cr>, or <esc> to abort") },
        { "f", "to autosquash", autosquash },
      },
    },
    highlight = git.unique({ branch, common.upstream_ref(), base }, 3),
    bold = { "@{upstream}", "pushRemote" },
    env = { commit = env.commit },
  })
end
