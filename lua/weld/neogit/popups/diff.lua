-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

--- Show a diff. only: {section, name} limits the view to those files.
local function open(args, only)
  require("weld.diffview").open(args, git.state.root, only and { only = only })
end

local function this(p)
  local section, item = p.env.section, p.env.item
  if not item and section ~= "staged" and section ~= "unstaged" then
    open({})
  elseif section == "recent" or section == "log" or section and section:match("unmerged$") then
    if type(item) == "table" then
      open({ item[1] .. ".." .. item[#item] })
    else
      open({ item .. "^!" })
    end
  elseif section == "branch" then
    open({ "HEAD..." .. item })
  elseif section == "stashes" then
    open({ item .. "^!" })
  elseif section == "staged" or section == "unstaged" then
    open({}, { section, item })
  elseif section == "untracked" then
    open({})
  else
    open({ item .. "^!" })
  end
end

local function range(p)
  local section, item = p.env.section, p.env.item
  local commit = (section == "log" or section == "recent") and type(item) == "string" and item or nil
  local options = git.unique(git.merge(
    { commit },
    { git.state.branch or "HEAD" },
    git.other_branches(),
    git.tags(),
    git.heads()
  ))
  local from = ask.pick(options, { prompt = "Diff for range from", refocus = false })
  local to = from and ask.pick(options, { prompt = "Diff from " .. from .. " to", refocus = false })
  if not to then
    return
  end
  local choice = ask.choice("Select type", { "&1. Range (a..b)", "&2. Symmetric Difference (a...b)", "&3. Cancel" }, 3)
  if choice ~= "3" then
    open({ from .. (choice == "1" and ".." or "...") .. to })
  end
end

return function(env)
  popup.open({
    name = "NeogitDiffPopup",
    actions = {
      {
        "Diff",
        (env.item or env.section) ~= nil and { "d", "this", this },
        env.section == "log" and type(env.item) == "string" and { "h", "this..HEAD", function()
          open({ env.item .. "..HEAD" })
        end },
        { "r", "range", range },
        { "p", "paths" },
      },
      {
        "",
        { "u", "unstaged", function()
          open({}, { "unstaged" })
        end },
        { "s", "staged", function()
          open({}, { "staged" })
        end },
        { "w", "worktree", function()
          open({})
        end },
      },
      {
        "Show",
        { "c", "Commit", function()
          local rev = ask.pick(git.merge(git.branches(), git.tags(), git.heads()), { refocus = false })
          if rev then
            open({ rev .. "^!" })
          end
        end },
        { "t", "Stash", function()
          local stash = ask.pick(git.stashes(), { refocus = false })
          if stash then
            open({ stash:match("^stash@{%d+}") .. "^!" })
          end
        end },
      },
    },
    env = env,
  })
end
