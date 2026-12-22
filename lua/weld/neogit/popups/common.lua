-- Derived from neogit (MIT, NeogitOrg)
-- What several popups share.
local M = {}

local ask = require("weld.neogit.ask")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

function M.gpg_sign()
  return popup.option("S", "gpg-sign", "", "Sign using gpg", { key_prefix = "-" })
end

function M.strategy(key_prefix)
  return popup.option("s", "strategy", "", "Strategy", {
    key_prefix = key_prefix,
    choices = { "octopus", "ours", "resolve", "subtree", "recursive" },
  })
end

--- The names a revision can be picked from, after first (a list, holes allowed).
function M.revisions(first, heads)
  return git.unique(git.merge(git.unique(first or {}, 9), git.branches(), git.tags(), heads ~= false and git.heads() or nil))
end

function M.without(list, value)
  return vim.tbl_filter(function(v)
    return v ~= value
  end, list)
end

function M.push_remote_ref()
  local remote = git.push_remote()
  return remote and remote .. "/" .. git.state.branch
end

function M.push_remote_label()
  return M.push_remote_ref() or "pushRemote, setting that"
end

function M.upstream_ref()
  return git.state.upstream and git.state.upstream.ref
end

function M.upstream_label()
  return M.upstream_ref() or "@{upstream}, creating it"
end

--- The push remote of the current branch, chosen now when it has none.
function M.need_push_remote()
  local remote = git.push_remote()
  if not remote then
    local remotes = git.state.remotes
    remote = #remotes == 1 and remotes[1]
      or git.config("remote.pushDefault")
      or ask.pick(remotes, { prompt = "set pushRemote" })
    if remote then
      git.set_config(("branch.%s.pushRemote"):format(git.state.branch), remote)
    end
  end
  return remote
end

function M.configure()
  require("weld.neogit.popups.branch_config")({})
end

function M.remote_options()
  local options = vim.tbl_map(function(name)
    return { display = name, value = name }
  end, git.state.remotes)
  local default = git.config("remote.pushDefault")
  table.insert(options, { display = default and "remote.pushDefault:" .. default or "", value = "" })
  return options
end

function M.rebase_variable(key, branch, scope)
  return popup.variable(key, "branch." .. branch .. ".rebase", {
    options = {
      { display = "true", value = "true" },
      { display = "false", value = "false" },
      { display = "pull.rebase:" .. (git.config("pull.rebase", scope) or "false"), value = "" },
    },
  })
end

function M.description_variable(branch)
  local name = "branch." .. branch .. ".description"
  return popup.variable("d", name, {
    fn = function()
      require("weld.neogit.editor").run(
        { "branch", "--edit-description", branch },
        { event = "DescriptionComplete", success = "Description Updated" }
      )
      return git.config(name, "local")
    end,
  })
end

function M.merge_variable(branch)
  local merge, remote = "branch." .. branch .. ".merge", "branch." .. branch .. ".remote"
  return popup.variable("u", merge, {
    fn = function()
      if git.config(merge, "local") then
        git.set_config(merge)
        git.set_config(remote)
        return
      end
      local target = ask.pick(git.branches(), { prompt = "upstream", refocus = false })
      if not target then
        return
      end
      local from, name = git.parse_remote_branch(target)
      if not from then
        from, name = ".", target
      end
      git.set_config(merge, "refs/heads/" .. name)
      git.set_config(remote, from)
      return "refs/heads/" .. name
    end,
  })
end

function M.is_dirty()
  return git.anything_unstaged() or git.anything_staged()
end

--- git merge into the current branch, with messages edited here.
function M.merge(ref, args)
  local r = git.run(git.merge({ "merge" }, args, { ref }), { env = require("weld.neogit.editor").env(), pty = true })
  if r.ok then
    git.info(("Merged '%s' into '%s'"):format(ref, git.state.head))
  else
    git.error("Merging failed. Resolve conflicts before continuing")
  end
  git.event("Merge", { branch = ref, args = args, status = r.ok and "ok" or "conflict" })
end

--- Rebase and tell how it went.
function M.rebase(args, data, success)
  local r = git.run(git.merge({ "rebase" }, args), { env = require("weld.neogit.editor").env(), pty = true })
  local aborted = table.concat(r.stdout, "\n"):find("problem with the editor", 1, true)
  if r.ok then
    git.info(success)
  elseif aborted then
    git.info("Rebase aborted")
  else
    git.error("Rebasing failed. Resolve conflicts before continuing")
  end
  git.event("Rebase", vim.tbl_extend("force", data, { status = r.ok and "ok" or aborted and "aborted" or "conflict" }))
end

--- The argument that makes a rebase start with commit.
function M.from(commit)
  return git.has_parent(commit) and commit .. "^" or "--root"
end

--- An interactive rebase that nobody edits, of commit and those above it. todo: a sed script for
--- the list of commits.
function M.rebase_instantly(commit, args, todo)
  local base = M.from(commit)
  local r = git.run(git.merge({ "rebase", "--interactive", "--autostash", "--autosquash" }, args, { base }), {
    env = { GIT_SEQUENCE_EDITOR = todo and "sed -i -E " .. vim.fn.shellescape(todo) or ":", GIT_EDITOR = ":" },
    pty = true,
  })
  if not r.ok then
    git.error("Rebasing failed. Resolve conflicts before continuing")
  end
  git.event("Rebase", { commit = commit, status = r.ok and "ok" or "failed" })
  return r.ok
end

--- The commit under the cursor, or one the user picks.
function M.commit(env, header, args)
  return env.commit or require("weld.neogit.views").select_commits(args, header)[1]
end

return M
