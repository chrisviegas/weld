-- Derived from neogit (MIT, NeogitOrg)
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

local function options(values, default)
  local out = vim.tbl_map(function(v)
    return { display = v, value = v }
  end, values)
  table.insert(out, { display = "default:" .. default, value = "" })
  return out
end

return function(env)
  local branch = env.branch or git.state.branch
  if not branch then
    git.error("Cannot infer branch.")
    return
  end
  local global_rebase = git.config("pull.rebase", "global")
  popup.open({
    name = "NeogitBranchConfigPopup",
    config = {
      "Configure branch",
      common.description_variable(branch),
      common.merge_variable(branch),
      popup.variable("m", "branch." .. branch .. ".remote", { passive = true }),
      common.rebase_variable("r", branch, "local"),
      popup.variable("p", "branch." .. branch .. ".pushRemote", { options = common.remote_options() }),
      "",
      "Configure repository defaults",
      popup.variable("R", "pull.rebase", {
        options = {
          { display = "true", value = "true" },
          { display = "false", value = "false" },
          { display = "global:" .. (global_rebase or ""), value = "", condition = function()
            return global_rebase ~= nil
          end },
        },
      }),
      popup.variable("P", "remote.pushDefault", { options = common.remote_options() }),
      popup.variable("b", "neogit.baseBranch"),
      popup.variable("A", "neogit.askSetPushDefault", {
        options = {
          { display = "ask", value = "ask" },
          { display = "ask-if-unset", value = "" },
          { display = "never", value = "never" },
        },
      }),
      "",
      "Configure branch creation",
      popup.variable("as", "branch.autoSetupMerge", {
        options = options({ "always", "true", "false", "inherit", "simple" }, "true"),
      }),
      popup.variable("ar", "branch.autoSetupRebase", {
        options = options({ "always", "local", "remote", "never" }, "never"),
      }),
    },
    highlight = { branch },
  })
end
