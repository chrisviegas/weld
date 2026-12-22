-- Derived from neogit (MIT, NeogitOrg)
local actions = require("weld.neogit.popups.worktree_actions")

return function()
  require("weld.neogit.popup").open({
    name = "NeogitWorktreePopup",
    actions = {
      { "Worktree", { "w", "Checkout", actions.checkout }, { "W", "Create", actions.create } },
      { "Do", { "g", "Goto", actions.visit }, { "m", "Move", actions.move }, { "D", "Delete", actions.delete } },
    },
  })
end
