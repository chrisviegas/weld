-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

local function select_remote()
  return ask.pick(git.state.remotes, { prompt = "remote" })
end

--- ref: a branch or refspec, or nil for all of the remote. name: how to call the source.
local function fetch(p, remote, ref, name, args)
  name = name or remote
  git.info("Fetching from " .. name)
  if git.try(git.merge({ "fetch" }, p:arguments(), args, { remote }, { ref }), { pty = true }) then
    git.info("Fetched from " .. name)
    git.event("FetchComplete", { remote = remote or "", branch = ref or "" })
  end
end

return function()
  popup.open({
    name = "NeogitFetchPopup",
    args = {
      popup.switch("p", "prune", "Prune deleted branches"),
      popup.switch("t", "tags", "Fetch all tags"),
      popup.switch("F", "force", "force", { forget = true }),
    },
    actions = {
      {
        "Fetch from",
        { "p", git.push_remote() or "pushRemote, setting that", function(p)
          local remote = common.need_push_remote()
          if remote then
            fetch(p, remote)
          end
        end },
        { "u", git.upstream_remote() or "@{upstream}, setting it", function(p)
          local remote = git.upstream_remote()
          local chosen = not remote and select_remote()
          if remote or chosen then
            fetch(p, remote or chosen, nil, nil, chosen and { "--set-upstream" })
          end
        end },
        { "e", "elsewhere", function(p)
          local remote = select_remote()
          if remote then
            fetch(p, remote)
          end
        end },
        { "a", "all remotes", function(p)
          fetch(p, nil, nil, "all remotes", { "--all" })
        end },
      },
      {
        "Fetch",
        { "o", "another branch", function(p)
          local remote = select_remote()
          if not remote then
            return
          end
          local branches = {}
          for _, b in ipairs(git.remote_branches()) do
            if vim.startswith(b, remote .. "/") then
              branches[#branches + 1] = b:sub(#remote + 2)
            end
          end
          local branch = ask.pick(branches, { prompt = remote .. "/{branch}" })
          if branch then
            fetch(p, remote, branch, remote .. "/" .. branch)
          end
        end },
        { "r", "explicit refspec", function(p)
          local remote = select_remote()
          if not remote then
            return
          end
          git.info("Determining refspecs...")
          local refs = vim.tbl_map(function(l)
            return vim.split(l, "\t")[2]
          end, (git.query({ "ls-remote", remote })))
          local ref = ask.pick(refs, { prompt = "refspec" })
          if ref then
            fetch(p, remote, ref, remote .. " " .. ref)
          end
        end },
        { "m", "submodules", function()
          git.info("Fetching submodules")
          git.try({ "fetch", "--recurse-submodules", "--verbose", "--jobs=4" }, { pty = true, silent = true })
        end },
      },
      { "Configure", { "C", "Set variables...", common.configure } },
    },
    highlight = git.unique({ git.push_remote(), git.upstream_remote() }, 2),
    bold = { "@{upstream}", "pushRemote" },
  })
end
