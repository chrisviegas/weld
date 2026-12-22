-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

--- Run fn on the stash under the cursor, or on one the user picks.
local function use(fn, question)
  return function(p)
    local name = p.env.name
    if name and question and not ask.permit(question:format(name)) then
      return
    end
    name = name or (ask.pick(git.stashes()) or ""):match("^stash@{%d+}")
    if name then
      fn(name)
    end
  end
end

local function rename(name)
  local message = ask.input("rename", { default = git.message(name) })
  if message then
    local oid = git.oid(name)
    if git.try({ "stash", "drop", name }) then
      git.stash({ "store", "--message=" .. message, oid })
    end
  end
end

return function(env)
  popup.open({
    name = "NeogitStashPopup",
    args = {
      popup.switch("u", "include-untracked", "Also save untracked files", { incompatible = { "all" } }),
      popup.switch("a", "all", "Also save untracked and ignored files", { incompatible = { "include-untracked" } }),
    },
    actions = {
      {
        "Stash",
        { "z", "both", function(p)
          git.stash(git.merge({ "push" }, p:arguments(), { "--", "." }))
        end },
        { "i", "index", function()
          git.stash({ "--staged" })
        end },
        { "w", "worktree" },
        { "x", "keeping index", function()
          git.stash({ "--keep-index", "--", "." })
        end },
        { "P", "push", function(p)
          local all = git.query({ "ls-files", "--full-name", "--deleted", "--modified", "--exclude-standard", "--deduplicate" })
          local files = ask.pick(all, { multi = true })
          if files and files[1] then
            git.stash(git.merge({ "push" }, p:arguments(), { "--" }, files))
          end
        end },
      },
      {
        "Snapshot",
        { "Z", "both" },
        { "I", "index" },
        { "W", "worktree" },
        { "r", "to wip ref" },
      },
      {
        "Use",
        { "p", "pop", use(git.pop_stash) },
        { "a", "apply", use(git.apply_stash) },
        { "d", "drop", use(function(name)
          git.stash({ "drop", name })
        end, "Drop '%s'?") },
      },
      {
        "Inspect",
        { "l", "List", function()
          require("weld.neogit.views").stashes()
        end },
        { "v", "Show" },
      },
      {
        "Transform",
        { "b", "Branch" },
        { "B", "Branch here" },
        { "m", "Rename", use(rename) },
        { "f", "Format patch" },
      },
    },
    env = env,
  })
end
