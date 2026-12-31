-- Derived from neogit (MIT, NeogitOrg)
-- Staging, unstaging and discarding. Everything here runs in a task, on targets:
--   {section, item}                      a file; section: "unstaged", "untracked" or "staged"
--   {section, item, hunk, from, to}      a hunk of it, or only its lines from..to
local M = {}

local api = vim.api
local ask = require("weld.neogit.ask")
local git = require("weld.neogit.git")

local function files(cmd, list)
  if #list > 0 then
    return git.try(git.merge(cmd, { "--" }, list))
  end
end

local function apply(patch, flags)
  local r = git.apply(patch, flags)
  if not r.ok then
    git.error(table.concat(r.stderr, "\n"))
  end
  return r.ok
end

--- All the lines of a file that comes or goes are the file itself: without them it would stay, empty.
local function is_file(t)
  local whole = not t.hunk or (t.from or 1) == 1 and (t.to or math.huge) >= #t.hunk.lines
  return whole and (not t.hunk or t.section == "untracked" or vim.tbl_contains({ "N", "A", "D" }, t.item.mode))
end

--- Files and patches of targets. reverse: the patches will be applied backwards
local function split(targets, reverse)
  local items, patches = {}, {}
  for _, t in ipairs(targets) do
    if not is_file(t) then
      patches[#patches + 1] = { git.patch(t.hunk, { from = t.from, to = t.to, reverse = reverse }), t.item.name, t.section }
    else
      items[#items + 1] = t.item
    end
  end
  return items, patches
end

local function names(items)
  return vim.tbl_map(function(item)
    return item.name
  end, items)
end

local function only(targets, ...)
  local wanted = { ... }
  return vim.tbl_filter(function(t)
    return vim.tbl_contains(wanted, t.section)
  end, targets)
end

--- Whether files still have the marks of a conflict.
function M.conflicted(...)
  return not select(2, git.query(git.merge({ "diff", "--check", "--" }, { ... }))).ok
end

--- Returns false when there is nothing to stage, and the name of a file whose conflicts come first.
function M.stage(targets)
  targets = only(targets, "unstaged", "untracked")
  for _, t in ipairs(targets) do
    if git.is_unmerged(t.item.mode) and M.conflicted(t.item.name) then
      return false, t.item.name
    end
  end
  local items, patches = split(targets)
  files({ "add" }, names(items))
  for _, p in ipairs(patches) do
    if p[3] == "untracked" then
      files({ "add", "--intent-to-add" }, { p[2] }) -- a patch needs the file in the index
    end
    apply(p[1], { "--cached" })
  end
  return #targets > 0
end

--- Returns whether there was something to unstage.
function M.unstage(targets)
  targets = only(targets, "staged")
  local items, patches = split(targets, true)
  local list = {}
  for _, item in ipairs(items) do
    vim.list_extend(list, git.unique({ item.name, item.original_name }, 2))
  end
  files({ "reset" }, list)
  for _, p in ipairs(patches) do
    apply(p[1], { "--reverse", "--cached" })
  end
  return #targets > 0
end

function M.stage_all()
  if git.any_unmerged() and M.conflicted() then
    git.warn("Resolve the conflicts first")
    return
  end
  git.try({ "add", "--all" })
end

function M.unstage_all()
  git.try({ "reset" })
end

-- Discarding ---------------------------------------------------------------------------------

local function inside(dir, path)
  return path == dir or vim.startswith(path, dir .. "/")
end

--- Delete files or directories of the worktree with their buffers, and directories left empty.
local function delete_paths(list)
  local root = vim.fs.normalize(git.state.root)
  for _, name in ipairs(list) do
    local path = vim.fs.normalize(root .. "/" .. name)
    if path ~= root and inside(root, path) then
      if vim.fn.isdirectory(path) == 1 then
        for _, win in ipairs(api.nvim_list_wins()) do
          api.nvim_win_call(win, function()
            if inside(path, vim.fs.normalize(vim.fn.getcwd())) then
              vim.cmd.lcd(vim.fn.fnameescape(root))
            end
          end)
        end
      end
      for _, buf in ipairs(api.nvim_list_bufs()) do
        if inside(path, vim.fs.normalize(api.nvim_buf_get_name(buf))) then
          pcall(api.nvim_buf_delete, buf, { force = false })
        end
      end
      local stat = vim.uv.fs_lstat(path)
      vim.fn.delete(path, stat and stat.type == "directory" and "rf" or "")
      local dir = vim.fs.dirname(path)
      while dir ~= root and inside(root, dir) and vim.fn.delete(dir, "d") == 0 do
        dir = vim.fs.dirname(dir)
      end
    end
  end
end

local function has_unstaged(name)
  return not select(2, git.query({ "diff", "--quiet", "--", name })).ok
end

--- Undo a hunk both in the index and in the worktree, whose copy may differ.
local function discard_staged_patch(patch, name)
  if has_unstaged(name) then
    if apply(patch, { "--reverse", "--cached" }) then
      apply(patch, { "--reverse" })
    end
  else
    apply(patch, { "--reverse", "--index" })
  end
end

local function discard_staged_files(list)
  local clean = {}
  for _, name in ipairs(list) do
    if has_unstaged(name) then
      -- git writes the patch itself, so its bytes are exact.
      local patch = vim.fn.tempname()
      git.query({ "diff", "--no-ext-diff", "--no-textconv", "--cached", "--binary", "--output=" .. patch, "--", name })
      if git.try({ "apply", "--reverse", "--cached", "--whitespace=nowarn", patch }) then
        git.try({ "apply", "--reverse", "--whitespace=nowarn", patch })
      end
      vim.fn.delete(patch)
    else
      clean[#clean + 1] = name
    end
  end
  files({ "reset" }, clean)
  files({ "checkout" }, clean)
end

local function discard_new(list)
  if #list > 0 and files({ "reset" }, list) then
    delete_paths(list)
  end
end

local function discard_staged(items)
  local new, modified, deleted = {}, {}, {}
  for _, item in ipairs(items) do
    if item.mode == "N" or item.mode == "A" then
      new[#new + 1] = item.name
    elseif item.mode == "R" then
      if git.try({ "reset", "HEAD", "--", item.name, item.original_name }) then
        files({ "checkout" }, { item.original_name })
        delete_paths({ item.name })
      end
    elseif item.mode == "D" then
      deleted[#deleted + 1] = item.name
    else
      modified[#modified + 1] = item.name
    end
  end
  discard_new(new)
  discard_staged_files(modified)
  if #deleted > 0 and files({ "reset", "HEAD" }, deleted) then
    files({ "checkout" }, deleted)
  end
end

local function discard_unstaged(items)
  local new, other = {}, {}
  for _, item in ipairs(items) do
    table.insert(item.mode == "A" and new or other, item.name)
  end
  discard_new(new)
  files({ "checkout" }, other)
end

local function take_side(item)
  local choice = ask.choice(("Take a side of %s?"):format(item.name), { "&ours", "&theirs", "&both, with marks", "&cancel" }, 4)
  local side = ({ o = "--ours", t = "--theirs", b = "--merge" })[choice]
  if not side then
    return
  end
  local gone = choice == "o" and item.mode:sub(1, 1) == "D" or choice == "t" and item.mode:sub(2, 2) == "D"
  if gone then
    files({ "rm" }, { item.name })
  elseif files({ "checkout", side }, { item.name }) and choice ~= "b" then
    files({ "add" }, { item.name })
  end
end

local function question(targets, items, patches)
  if #items == 1 and #patches == 0 then
    return ("Discard %s? This cannot be undone."):format(items[1].name)
  elseif #items == 0 then
    local part = targets[1].from and "the selected lines" or #patches == 1 and "this hunk" or #patches .. " hunks"
    return ("Discard %s? This cannot be undone."):format(part)
  end
  return ("Discard %d changes? This cannot be undone."):format(#targets)
end

--- Returns whether something was discarded. It asks first.
function M.discard(targets)
  if #targets == 0 then
    return false
  end
  git.query({ "update-index", "-q", "--refresh" })
  for _, t in ipairs(targets) do
    if git.is_unmerged(t.item.mode) then
      if #targets > 1 or t.hunk then
        git.warn("Resolve the conflicts first")
        return false
      end
      take_side(t.item)
      return true
    end
  end
  local items, patches = split(targets, true)
  if not ask.permit(question(targets, items, patches)) then
    return false
  end
  local by = { untracked = {}, unstaged = {}, staged = {} }
  for _, item in ipairs(items) do
    table.insert(by[item.section], item)
  end
  for _, p in ipairs(patches) do
    if p[3] == "staged" then
      discard_staged_patch(p[1], p[2])
    else
      apply(p[1], { "--reverse" })
    end
  end
  delete_paths(names(by.untracked))
  discard_unstaged(by.unstaged)
  discard_staged(by.staged)
  return true
end

return M
