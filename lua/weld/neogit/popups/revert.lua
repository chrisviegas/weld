-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

--- Undo commits in the index and the worktree. Returns whether that worked.
local function revert(p, thing)
  local commits = p.env.commits or {}
  if #commits < 2 then
    commits = { ask.pick(common.revisions(commits), { prompt = "Revert " .. thing }) }
  end
  if #commits == 0 then
    return false
  end
  -- The newest first, or an older one conflicts with it.
  commits = vim.iter(commits):rev():totable()
  local r = git.run(git.merge({ "revert", "--no-commit" }, p:arguments(), commits), { pty = true })
  if not r.ok then
    git.error("Revert failed with " .. (r.stdout[1] or ""))
  end
  return r.ok
end

local function step(flag)
  return function()
    git.try(git.merge({ "revert", flag }, { flag == "--continue" and "--no-edit" or nil }), { pty = true })
  end
end

return function(env)
  local busy = git.state.sequencer ~= nil
  popup.open({
    name = "NeogitRevertPopup",
    args = not busy and {
      popup.option("m", "mainline", "", "Replay merge relative to parent"),
      popup.switch("e", "edit", "Edit commit messages", { on = true, incompatible = { "no-edit" } }),
      popup.switch("E", "no-edit", "Don't edit commit messages", { incompatible = { "edit" } }),
      popup.switch("s", "signoff", "Add Signed-off-by lines"),
      common.strategy("="),
      common.gpg_sign(),
    } or nil,
    actions = {
      busy and {
        "Revert",
        { "v", "continue", step("--continue") },
        { "s", "skip", step("--skip") },
        { "a", "abort", function()
          if ask.permit("Abort revert?") then
            step("--abort")()
          end
        end },
      } or {
        "Revert",
        { "v", "Commit(s)", function(p)
          if revert(p, "commits") then
            local edit = vim.tbl_contains(p:arguments(), "--edit")
            require("weld.neogit.editor").run(
              { "commit", "--no-verify", edit and "--edit" or "--no-edit" },
              { event = "RevertComplete", success = "Reverted", interactive = true, show_diff = true }
            )
          end
        end },
        { "V", "Changes", function(p)
          revert(p, "changes")
        end },
        env.hunk ~= nil and { "h", "Hunk", function()
          local r = git.apply(git.patch(env.hunk, { reverse = true }), { "--reverse" })
          if not r.ok then
            git.error(
              ("Failed to revert hunk in %s.\nThe patch may conflict with the current state.\n\n%s"):format(
                env.hunk.file,
                table.concat(r.stderr, "\n")
              )
            )
          end
        end },
      },
    },
    env = env,
  })
end
