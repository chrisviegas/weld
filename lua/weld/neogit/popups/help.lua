-- Derived from neogit (MIT, NeogitOrg)
local status = require("weld.neogit.status")
local views = require("weld.neogit.views")

--- The keys of the status buffer, listed only.
local function none() end

return function(env)
  local function to(key, description)
    local name = views.popup_keys[key]
    return { key, description, function()
      require("weld.neogit.popups." .. name)(env[name] or {})
    end }
  end
  require("weld.neogit.popup").open({
    name = "NeogitHelpPopup",
    actions = {
      {
        "Commands",
        { "$", "History", views.history },
        to("A", "Cherry Pick"),
        to("b", "Branch"),
        to("B", "Bisect"),
        to("c", "Commit"),
        to("d", "Diff"),
        to("f", "Fetch"),
        to("i", "Ignore"),
        { "I", "Init", status.init_repo },
        to("L", "Margin"),
        to("l", "Log"),
      },
      {
        "",
        to("M", "Remote"),
        to("m", "Merge"),
        to("p", "Pull"),
        to("P", "Push"),
        { "Q", "Command", status.command },
        to("r", "Rebase"),
        to("t", "Tag"),
        to("v", "Revert"),
        to("w", "Worktree"),
        to("X", "Reset"),
        to("Z", "Stash"),
      },
      { " " },
      {
        "Applying changes",
        { "<c-s>", "Stage all", none },
        { "K", "Untrack", none },
        { "s", "Stage", none },
        { "S", "Stage unstaged", none },
        { "u", "Unstage", none },
        { "U", "Unstage all", none },
        { "x", "Discard", none },
      },
      { " " },
      {
        "Essential commands",
        { "<c-r>", "Refresh", none },
        { "<cr>", "Go to file", none },
        { "<tab>", "Toggle", none },
      },
    },
  })
end
