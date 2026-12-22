-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

--- flag: what kind of merge. no_ff: it needs a merge commit.
local function merge(flag, no_ff, prompt)
  return function(p)
    local refs = common.without(common.revisions({ p.env.commit }, false), git.state.branch)
    local ref = ask.pick(refs, { prompt = prompt or "Merge" })
    if ref then
      local args = p:arguments()
      table.insert(args, flag)
      if no_ff then
        args = git.unique(git.merge(common.without(args, "--ff-only"), { "--no-ff" }))
      end
      common.merge(ref, args)
    end
  end
end

local function step(flag)
  return function()
    git.try({ "merge", flag }, { env = require("weld.neogit.editor").env(), pty = true })
  end
end

return function(env)
  if git.state.merge then
    popup.open({
      name = "NeogitMergePopup",
      actions = {
        {
          "Actions",
          { "m", "Commit merge", step("--continue") },
          { "a", "Abort merge", function()
            if ask.permit("Abort merge?") then
              step("--abort")()
            end
          end },
        },
      },
    })
    return
  end
  popup.open({
    name = "NeogitMergePopup",
    args = {
      popup.switch("f", "ff-only", "Fast-forward only", { incompatible = { "no-ff" } }),
      popup.switch("n", "no-ff", "No fast-forward", { incompatible = { "ff-only" } }),
      common.strategy("-"),
      popup.option("X", "strategy-option", "", "Strategy Option", {
        choices = { "ours", "theirs", "patience" },
        key_prefix = "-",
      }),
      popup.switch("b", "Xignore-space-change", "Ignore changes in amount of whitespace", { prefix = "-" }),
      popup.switch("w", "Xignore-all-space", "Ignore whitespace when comparing lines", { prefix = "-" }),
      popup.option("A", "Xdiff-algorithm", "", "Diff algorithm", {
        choices = { "default", "minimal", "patience", "histogram" },
        prefix = "-",
        key_prefix = "-",
      }),
      common.gpg_sign(),
    },
    actions = {
      {
        "Actions",
        { "m", "Merge", merge("--no-edit") },
        { "e", "Merge and edit message", merge("--edit", true) },
        { "n", "Merge but don't commit", merge("--no-commit", true) },
        { "a", "Absorb" },
      },
      {
        "",
        { "p", "Preview merge" },
        "",
        { "s", "Squash merge", merge("--squash", false, "Squash") },
        { "i", "Dissolve" },
      },
    },
    env = env,
  })
end
