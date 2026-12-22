-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local common = require("weld.neogit.popups.common")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

local function allows_empty(p)
  local args = p:arguments()
  return vim.tbl_contains(args, "--allow-empty") or vim.tbl_contains(args, "--all")
end

--- Whether a commit of the user's may change although its upstream has it already.
local function may_modify()
  local up = git.state.upstream
  return not up
    or #(up.unmerged or {}) > 0
    or ask.permit(("This commit has already been published to %s, do you really want to modify it?"):format(up.ref))
end

--- "staged", "all" when the user wants every change, or nil. message: what to say when there is none.
local function changes(p, question, message)
  if git.anything_staged() or allows_empty(p) then
    return "staged"
  elseif not git.anything_unstaged() then
    git.warn(message or "No changes to commit.")
  elseif question and ask.permit(question) then
    return "all"
  end
end

local function commit(p, args)
  return require("weld.neogit.editor").run(git.merge({ "commit" }, p:arguments(), args), {
    event = "CommitComplete",
    success = "Committed",
    fail = "Commit failed",
    interactive = true,
    show_diff = true,
  })
end

--- A commit that will be squashed into another. o: edit, rebase (do it now)
local function special(method, o)
  return function(p)
    if o.rebase and not may_modify() then
      return
    end
    local what = changes(p, "Nothing is staged. Commit all uncommitted changed?")
    local target = what and common.commit(p.env)
    if not target then
      return
    end
    local rebase = o.rebase
    if rebase and not git.is_ancestor(target, "HEAD") then
      local choice = ask.choice(
        ("'%s' isn't an ancestor of HEAD."):format(target:sub(1, 7)),
        { "&create without rebasing", "&select other", "&abort" },
        3
      )
      if choice == "c" then
        rebase = false
      elseif choice == "s" then
        target = common.commit({})
      end
      if choice == "a" or not target then
        return
      end
    end
    local ok = commit(p, git.merge(
      { o.edit and "--edit" or "--no-edit" },
      { what == "all" and "--all" or nil },
      { method:format(target) }
    ))
    if ok and rebase then
      common.rebase_instantly(target, { "--keep-empty" })
    end
  end
end

local function amend(args)
  return function(p)
    if may_modify() then
      commit(p, args)
    end
  end
end

local function extend(p)
  local what = changes(p, "Nothing is staged. Commit all uncommitted changes?")
  if what == "all" then
    git.try({ "add", "--update" })
  end
  if what and may_modify() then
    commit(p, { "--no-edit", "--amend" })
  end
end

local function absorb(p)
  if vim.fn.executable("git-absorb") == 0 then
    git.info("Absorb requires `https://github.com/tummychow/git-absorb` to be installed.")
    return
  end
  local what = changes(p, "Nothing is staged. Absorb all unstaged changes?", "There are no changes that could be absorbed")
  if not what then
    return
  elseif what == "all" then
    git.try({ "add", "--update" })
  end
  local first = git.state.branch and git.query({ "reflog", "show", "--no-abbrev", git.state.branch })
  local base = p.env.commit
    or first and first[#first] and first[#first]:match("^%x+")
    or common.commit({}, "Select a base commit for the absorb stack with <cr>, or <esc> to abort", { "HEAD" })
  if base then
    git.try({ "absorb", "--verbose", "--base", base .. "^", "--and-rebase" }, { env = { GIT_SEQUENCE_EDITOR = ":" } })
  end
end

return function(env)
  popup.open({
    name = "NeogitCommitPopup",
    args = {
      popup.switch("a", "all", "Stage all modified and deleted files"),
      popup.switch("e", "allow-empty", "Allow empty commit", { forget = true }),
      popup.switch("v", "verbose", "Show diff of changes to be committed"),
      popup.switch("h", "no-verify", "Disable hooks"),
      popup.switch("R", "reset-author", "Claim authorship and reset author date"),
      popup.option("A", "author", "", "Override the author", { key_prefix = "-" }),
      popup.switch("s", "signoff", "Add Signed-off-by line"),
      common.gpg_sign(),
      popup.option("C", "reuse-message", "", "Reuse commit message", { key_prefix = "-" }),
    },
    actions = {
      {
        "Create",
        { "c", "Commit", function(p)
          if changes(p) then
            commit(p, {})
          end
        end },
      },
      {
        "Edit HEAD",
        { "e", "Extend", extend },
        {},
        { "a", "Amend", amend({ "--amend" }) },
        {},
        { "w", "Reword", amend({ "--amend", "--only" }) },
      },
      {
        "Edit",
        { "f", "Fixup", special("--fixup=%s", {}) },
        { "s", "Squash", special("--squash=%s", {}) },
        { "A", "Alter", special("--fixup=amend:%s", { edit = true }) },
        { "n", "Augment", special("--squash=%s", { edit = true }) },
        { "W", "Revise", special("--fixup=reword:%s", { edit = true }) },
      },
      {
        "Edit and rebase",
        { "F", "Instant Fixup", special("--fixup=%s", { rebase = true }) },
        { "S", "Instant Squash", special("--squash=%s", { rebase = true }) },
      },
      { "Spread across commits", { "x", "Absorb", absorb } },
    },
    highlight = { "HEAD" },
    env = { commit = env.commit },
  })
end
