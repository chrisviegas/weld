-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local config = require("weld.neogit.popups.remote_config")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

--- A remote the user picks, or nil.
local function choose(prompt)
  if #git.state.remotes == 0 then
    git.info("No remotes found")
    return
  end
  return ask.pick(git.state.remotes, { prompt = prompt })
end

--- Point what pushed to a remote that is gone to its new name, or nowhere.
local function clean_up(old, new)
  if git.config("remote.pushDefault") == old then
    git.set_config("remote.pushDefault", new)
  end
  for _, l in ipairs((git.query({ "config", "--local", "--get-regexp", [[^branch\..*\.pushremote$]] }))) do
    local key, value = l:match("^(%S+) (.*)$")
    if value == old then
      git.set_config(key, new)
    end
  end
end

local function add(p)
  local name = ask.input("Add remote")
  if not name then
    return
  end
  local suggested
  local host, _, path = (git.config("remote.origin.url") or ""):match("([^:/]+)[:/]([^/]+)/(.+)")
  if host then
    suggested = ("%s:%s/%s.git"):format(host, name, (path:gsub("%.git$", "")))
  end
  local url = ask.input("URL for " .. name, { default = suggested })
  if not url or not git.try(git.merge({ "remote", "add" }, p:arguments(), { name, url }), { pty = true, silent = true }) then
    return
  end
  local mode = git.config("neogit.askSetPushDefault") or "ask-if-unset"
  local offer = mode == "ask" or mode == "ask-if-unset" and not git.config("remote.pushDefault")
  if offer and ask.permit(("Set 'remote.pushDefault' to \"%s\"?"):format(name)) then
    git.set_config("remote.pushDefault", name)
    git.info("Added remote " .. name .. " and set as remote.pushDefault")
  else
    git.info("Added remote " .. name)
  end
  if ask.permit("Fetch refs from " .. name .. "?") then
    git.try({ "fetch", "--tags", name }, { pty = true })
  end
end

local function unshallow()
  local remote = git.upstream_remote() or choose("Unshallow remote")
  if not remote then
    return
  end
  local key = ("remote.%s.fetch"):format(remote)
  local specs = git.query({ "config", "--get-all", key })
  if #specs == 1 and not specs[1]:find("*", 1, true) then
    local standard = ("+refs/heads/*:refs/remotes/%s/*"):format(remote)
    if ask.permit(("Replace refspec %s with %s?"):format(specs[1], standard)) then
      git.set_config(key, standard)
    end
  end
  git.try({ "fetch", "--unshallow", remote }, { pty = true })
end

return function()
  popup.open({
    name = "NeogitRemotePopup",
    args = { popup.switch("f", "f", "Fetch after add", { on = true, prefix = "-" }) },
    config = config.variables("origin"),
    actions = {
      {
        "Actions",
        { "a", "Add", add },
        { "r", "Rename", function()
          local old = choose("Rename remote")
          local new = old and ask.input("Rename '" .. old .. "' to")
          if new and git.try({ "remote", "rename", old, new }) then
            clean_up(old, new)
            git.info("Renamed '" .. old .. "' -> '" .. new .. "'")
          end
        end },
        { "x", "Remove", function()
          local name = choose("Remove remote")
          if name and git.try({ "remote", "rm", name }) then
            clean_up(name)
            git.info("Removed remote '" .. name .. "'")
          end
        end },
      },
      {
        "",
        { "C", "Configure...", function()
          local name = choose()
          if name then
            config({ remote = name })
          end
        end },
        { "p", "Prune stale branches", function()
          local name = choose()
          if name and git.try({ "remote", "prune", name }, { pty = true, silent = true }) then
            git.info("Pruned remote " .. name)
          end
        end },
        { "P", "Prune stale refspecs" },
        { "b", "Update default branch" },
        { "z", "Unshallow remote", unshallow },
      },
    },
    highlight = { git.push_remote() },
  })
end
