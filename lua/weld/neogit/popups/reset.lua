-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

--- Keep what a hard reset destroys in a commit under refs/backups.
local function backup()
  if not git.state.oid or not common.is_dirty() then
    return
  end
  -- A tree of its own, so neither the branch nor the user's index moves.
  local index = vim.fn.tempname()
  local env = { GIT_INDEX_FILE = index }
  vim.uv.fs_copyfile(git.state.gitdir .. "/index", index)
  git.query({ "add", "--update" }, { env = env })
  local tree = git.query1({ "write-tree" }, { env = env })
  local commit = tree and git.query1({ "commit-tree", "-p", "HEAD", "-m", "Hard reset backup", tree })
  if commit then
    git.query({ "update-ref", "refs/backups/" .. os.date("%Y-%m-%dT%H-%M-%S"), commit })
  end
  vim.fn.delete(index)
end

local function worktree(target)
  local index = vim.fn.tempname()
  local env = { GIT_INDEX_FILE = index }
  local ok = select(2, git.query({ "read-tree", target }, { env = env })).ok
    and git.run({ "checkout-index", "--all", "--force" }, { env = env }).ok
  vim.fn.delete(index)
  return ok
end

local function pick_target(p, prompt)
  return ask.pick(common.revisions({ p.env.commit }), { prompt = prompt })
end

--- args: a function, or git reset arguments before and after the target.
local function reset(mode, prompt, args)
  return function(p)
    local target = pick_target(p, prompt:format(git.state.head))
    if not target then
      return
    end
    if mode == "hard" then
      backup()
    end
    local ok
    if mode == "worktree" then
      ok = worktree(target)
    else
      ok = git.try(git.merge({ "reset" }, args, { target }, mode == "index" and { "--", "." } or nil))
    end
    if ok then
      git.info("Reset to " .. target)
      git.event("Reset", { commit = target, mode = mode })
    else
      git.error("Reset Failed")
    end
  end
end

local function a_file(p)
  local target = pick_target(p, "Checkout from revision")
  if not target then
    return
  end
  local files = git.unique(git.merge(
    (git.query({ "ls-files", "--full-name", "--deleted", "--modified", "--exclude-standard", "--deduplicate" })),
    (git.query({ "diff", "--name-only", target .. "..." }))
  ))
  if #files == 0 then
    git.info(("No files differ between HEAD and %s"):format(target))
    return
  end
  files = ask.pick(files, { multi = true })
  if not files or #files == 0 then
    return
  end
  local paths = git.merge({ target, "--" }, files)
  if git.run(git.merge({ "checkout" }, paths)).ok or git.run(git.merge({ "reset" }, paths)).ok then
    git.info("Reset " .. (#files > 1 and #files .. " files" or files[1]))
    git.event("Reset", { commit = target, mode = "files", files = files })
  else
    git.error("Reset Failed")
  end
end

return function(env)
  popup.open({
    name = "NeogitResetPopup",
    actions = {
      {
        "Reset",
        { "f", "file", a_file },
        { "b", "branch", function(p)
          require("weld.neogit.popups.branch").reset({ p.env.commit })
        end },
      },
      {
        "Reset this",
        { "m", "mixed    (HEAD and index)", reset("mixed", "Reset %s to", { "--mixed" }) },
        { "s", "soft     (HEAD only)", reset("soft", "Soft reset %s to", { "--soft" }) },
        { "h", "hard     (HEAD, index and files)", reset("hard", "Hard reset %s to", { "--hard" }) },
        { "k", "keep     (HEAD and index, keeping uncommitted)", reset("keep", "Reset %s to", { "--keep" }) },
        { "i", "index    (only)", reset("index", "Reset index to") },
        { "w", "worktree (only)", reset("worktree", "Reset worktree to") },
      },
    },
    env = env,
  })
end
