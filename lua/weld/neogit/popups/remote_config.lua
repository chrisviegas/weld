-- Derived from neogit (MIT, NeogitOrg)
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

local M = {}

function M.variables(remote)
  local name = "remote." .. remote .. "."
  return {
    popup.variable("u", name .. "url"),
    popup.variable("U", name .. "fetch"),
    popup.variable("s", name .. "pushurl"),
    popup.variable("S", name .. "push"),
    popup.variable("O", name .. "tagOpt", {
      options = {
        { display = "", value = "" },
        { display = "--no-tags", value = "--no-tags" },
        { display = "--tags", value = "--tags" },
      },
    }),
  }
end

return setmetatable(M, { __call = function(_, env)
  local remotes = git.state.remotes
  if #remotes == 0 then
    git.warn("Repo has no configured remotes.")
    return
  end
  local remote = env.remote or vim.tbl_contains(remotes, "origin") and "origin" or #remotes == 1 and remotes[1]
  if not remote then
    git.error("Cannot infer remote.")
    return
  end
  popup.open({
    name = "NeogitRemoteConfigPopup",
    config = git.merge({ "Configure remote" }, M.variables(remote)),
    highlight = { remote },
  })
end })
