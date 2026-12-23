-- Changes to commits that are already there: join, move, drop and reword, each a rebase that nobody has to edit.
-- Runs in a task. Every function returns whether it rewrote something.
local M = {}

local ask = require("weld.neogit.ask")
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")

--- Whether everything from a commit up can be rewritten; asks when someone else may have it.
local function allowed(oldest)
  local s = git.state
  local base = common.from(oldest)
  if s.rebase or s.merge or s.sequencer or s.bisect then
    git.warn("Finish or abort what is in progress first")
  elseif not git.is_ancestor(oldest, "HEAD") then
    git.warn("That commit is not in this branch")
  elseif git.query1({ "rev-list", "--merges", "--max-count=1", base == "--root" and "HEAD" or base .. "..HEAD" }) then
    git.warn("There is a merge above that commit. Rebase by hand: r i")
  else
    local remote = git.query1({ "for-each-ref", "--count=1", "--format=%(refname:short)", "--contains=" .. oldest, "refs/remotes" })
    return not remote or ask.permit(("It is in %s already. Rewrite it anyway?"):format(remote))
  end
  return false
end

local function rebase(oldest, todo)
  if not common.rebase_instantly(oldest, { "--no-autosquash", "--no-update-refs" }, todo) then
    git.warn("Stopped at a conflict. Resolve it, then r r goes on and r a brings everything back")
  end
  return true
end

--- Give commits another command in the todo list.
local function mark(oids, action)
  local short = vim.tbl_map(function(oid)
    return git.query1({ "rev-parse", "--short", oid })
  end, oids)
  return ("s/^(pick|p) (%s)/%s \\2/"):format(table.concat(short, "|"), action)
end

local function parent(oid)
  return git.oid(oid .. "^")
end

--- Join commits (oldest first), or a single one with the commit below it. The messages are joined too.
function M.join(oids)
  oids = vim.list_slice(oids)
  local oldest = #oids > 1 and table.remove(oids, 1) or parent(oids[1])
  if not oldest then
    git.warn("There is no commit below")
    return false
  end
  local below = oldest
  for _, oid in ipairs(oids) do
    if parent(oid) ~= below then
      git.warn("Only commits that follow each other can be joined")
      return false
    end
    below = oid
  end
  return allowed(oldest) and rebase(oldest, mark(oids, "squash"))
end

--- Move a commit below (step 1) or above (-1) its neighbour.
function M.move(oid, step)
  local older = oid
  if step > 0 then
    older = parent(oid)
  else
    local above = git.query({ "rev-list", "--ancestry-path", "--reverse", oid .. "..HEAD" })
    older = above[1] and oid
  end
  if not older then
    git.info(step > 0 and "It is the first commit" or "It is the last commit")
    return false
  end
  return allowed(older) and rebase(older, "1{h;d};2{G}")
end

--- Take commits (oldest first) out of the branch. It asks first.
function M.drop(oids)
  local what = #oids == 1 and ('"%s"'):format(git.message(oids[1])) or #oids .. " commits"
  return ask.permit(("Drop %s?"):format(what)) and allowed(oids[1]) and rebase(oids[1], mark(oids, "drop"))
end

--- Write another message for a commit.
function M.reword(oid)
  local run = require("weld.neogit.editor").run
  local told = { event = "CommitComplete", success = "Commit Updated" }
  if not allowed(oid) then
    return false
  elseif oid == git.state.oid then
    return run({ "commit", "--amend", "--only", "--allow-empty" }, told)
  end
  local message = git.query({ "log", "-1", "--format=%B", oid })
  if message[#message] == "" then
    table.remove(message)
  end
  local ok = run(
    { "commit", "--only", "--allow-empty", "--edit", ("--message=amend! %s\n\n%s"):format(oid, table.concat(message, "\n")) },
    told
  )
  return ok and common.rebase_instantly(oid)
end

return M
