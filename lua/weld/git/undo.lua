-- Undo and redo of what moved HEAD, read from the reflog: an idea of lazygit's, so it also knows what was done outside.
-- Runs in a task.
local M = {}

local ask = require("weld.neogit.ask")
local git = require("weld.neogit.git")

local UNDO, REDO = "weld undo", "weld redo"

--- What an entry of the reflog did, and how many entries it took. Entries are {oid, text}, the newest first.
local function action_at(log, i)
  local text = log[i].text
  local from, to = text:match("^checkout: moving from (.+) to (.+)$")
  if from then
    return { kind = "checkout", from = from, to = to, label = "switch to " .. to }, 1
  end
  local command = text:match("^(.-): ") or text
  if command:find("(finish)", 1, true) or command:find("(abort)", 1, true) then
    local last = i
    while log[last] and not log[last].text:find("(start)", 1, true) do
      last = last + 1
    end
    if not log[last + 1] then
      return nil, 1
    elseif command:find("(abort)", 1, true) then
      return nil, last - i + 1
    end
    return { kind = "move", from = log[last + 1].oid, to = log[i].oid, label = command:match("^%S+") }, last - i + 1
  end
  if not log[i + 1] then
    return nil, 1 -- the first commit
  end
  local ret = { kind = "move", from = log[i + 1].oid, to = log[i].oid }
  local word = command:match("^%S+")
  if word == "commit" and not command:find("(merge)", 1, true) then
    ret.kind, ret.label = "commit", (command:find("(amend)", 1, true) and "amend" or "commit") .. ' "' .. (text:match(": (.*)") or "") .. '"'
  elseif vim.tbl_contains({ "commit", "merge", "pull", "reset", "cherry-pick", "revert" }, word) then
    ret.label = word == "commit" and "merge" or word
  else
    return nil, 1
  end
  return ret, 1
end

--- The action to undo, or with `redo` the one to do again.
function M.find(log, redo)
  local undone, i = 0, 1
  while log[i] do
    if vim.startswith(log[i].text, UNDO) then
      undone, i = undone + 1, i + 1
    elseif vim.startswith(log[i].text, REDO) then
      undone, i = undone - 1, i + 1
    else
      local action, size = action_at(log, i)
      if action then
        if redo and undone == 1 or not redo and undone == 0 then
          return action
        elseif redo and undone == 0 then
          return
        end
        undone = undone - 1
      end
      i = i + size
    end
  end
end

--- Undo the last action, or do the last undone one again. Returns whether it asked git for something.
function M.run(redo)
  local s = git.state
  if s.rebase or s.merge or s.sequencer or s.bisect then
    git.warn("Finish or abort what is in progress first")
    return false
  end
  local log = vim.tbl_map(function(line)
    local oid, text = line:match("^(%x+) (.*)$")
    return { oid = oid, text = text }
  end, (git.query({ "reflog", "show", "--max-count=400", "--format=%H %gs", "HEAD" })))
  local action = M.find(log, redo)
  if not action then
    git.info(redo and "Nothing to redo" or "Nothing to undo")
    return false
  end
  local target = redo and action.to or action.from
  local after = action.kind == "commit" and (redo and "" or " Its changes stay staged.") or ""
  if not ask.confirm(("%s %s?%s"):format(redo and "Redo" or "Undo", action.label, after)) then
    return false
  end
  local args = action.kind == "checkout" and { "checkout", target }
    or { "reset", action.kind == "commit" and "--soft" or "--keep", target }
  local ok, r = git.try(args, { env = { GIT_REFLOG_ACTION = redo and REDO or UNDO } })
  if not ok then
    git.error(table.concat(r.stderr, "\n"))
  end
  return true
end

return M
