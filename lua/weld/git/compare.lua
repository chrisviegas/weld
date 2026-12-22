-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- Reads the files that differ between two revisions, or a revision and the working tree.
--
-- A comparison is {base, target, commit, sections}: `target` is nil for the working tree, `commit`
-- holds the message lines, and sections are {kind, entries} with kind "unstaged", "staged" or nil.
-- Entries are {path, oldpath, status, added, removed, before, after}: counts are nil for binary files,
-- and both sides are {kind = "missing"|"blob"|"worktree", path, mode, oid, revision}.
local M = {}

local uv = vim.uv

local MISSING, REGULAR, SYMLINK, GITLINK = "000000", "100644", "120000", "160000"

local function norm(revision)
  if revision == "" then
    return "HEAD"
  end
  return (revision:gsub("^([~^])", "HEAD%1"))
end

local function run(repo, ...)
  local out, err = repo:git(vim.iter({ ... }):flatten(4):totable())
  if err then
    error(err, 0)
  end
  return out
end

local function run_line(repo, ...)
  return vim.trim(run(repo, ...))
end

--- NUL separated fields; empty ones in the middle stay.
local function fields_of(out)
  return vim.split(out, "\0", { plain = true, trimempty = true })
end

local function resolve(repo, revision)
  return run_line(repo, "rev-parse", "--verify", norm(revision or "HEAD") .. "^0")
end

--- The message of a commit and its first parent.
local function read_message(repo, sha)
  local out = run(
    repo, "show", "--no-patch", "--no-show-signature", "--encoding=UTF-8",
    "--format=format:%P%n%h %s%nAuthor: %an <%ae>%nDate:   %aI%n%n%B", sha, "--"
  )
  local lines = vim.split(out, "\n", { plain = true })
  local parent = table.remove(lines, 1):match("^(%x+)")
  while lines[#lines] == "" do
    table.remove(lines)
  end
  return lines, parent
end

local function source(path, mode, oid, revision)
  return {
    kind = mode == MISSING and "missing" or (revision and "blob" or "worktree"),
    path = path,
    mode = mode,
    oid = oid,
    revision = revision,
  }
end

local function read_diff(repo, args, paths, base, target)
  local fields = fields_of(run(
    repo, args, "--raw", "--numstat", "-z", "--no-abbrev", "--find-renames", "--no-relative", "--", paths
  ))
  local entries, by_path = {}, {}
  -- Raw records come first; a rename has both paths.
  local i = 1
  while fields[i] and vim.startswith(fields[i], ":") do
    local old_mode, mode, old_oid, oid, status = fields[i]:match("^:(%d+) (%d+) (%x+) (%x+) (%w+)$")
    local path, oldpath = fields[i + 1], nil
    i = i + 2
    if status:find("^[RC]") then
      oldpath, path = path, fields[i]
      i = i + 1
    end
    local entry = {
      path = path,
      oldpath = oldpath,
      status = status:sub(1, 1),
      before = source(oldpath or path, old_mode, old_oid, base),
      after = source(path, mode, oid, target),
    }
    entries[#entries + 1] = entry
    by_path[path] = entry
  end
  -- Then the counts; a rename has an empty path followed by both.
  while fields[i] do
    local added, removed, path = fields[i]:match("^([%d-]+)\t([%d-]+)\t(.*)$")
    if path == "" then
      path = fields[i + 2]
      i = i + 2
    end
    by_path[path].added, by_path[path].removed = tonumber(added), tonumber(removed)
    i = i + 1
  end
  return entries, by_path
end

--- {path, status, mode, oldpath, ours_mode, ours_oid} of every changed path; blanks in status are " ".
local function read_status(repo, git_opts, paths)
  local records = fields_of(run(
    repo, git_opts, "status", "--porcelain=v2", "-z", "--untracked-files=all", "--renames", "--", paths
  ))
  local entries, i = {}, 1
  while records[i] do
    local record = records[i]
    local kind = record:sub(1, 1)
    if kind == "?" then
      -- Nested repositories end with a slash.
      entries[#entries + 1] = { path = record:sub(3):gsub("/$", ""), status = "??" }
    elseif kind == "u" then
      -- Stage 2, our side, is what a conflicted file compares with.
      local status, ours_mode, mode, ours_oid, path =
        record:match("^u (..) %S+ %d+ (%d+) %d+ (%d+) %x+ (%x+) %x+ (.*)$")
      entries[#entries + 1] =
        { path = path, status = status:gsub("%.", " "), mode = mode, ours_mode = ours_mode, ours_oid = ours_oid }
    elseif kind == "1" or kind == "2" then
      local status, mode, path = record:match("^[12] (..) %S+ %d+ %d+ (%d+) %x+ %x+ (.*)$")
      local oldpath
      if kind == "2" then
        path = path:match("^%S+ (.*)$") -- after the score
        i = i + 1
        oldpath = records[i]
      end
      entries[#entries + 1] = { path = path, status = status:gsub("%.", " "), mode = mode, oldpath = oldpath }
    end
    i = i + 1
  end
  return entries
end

local function worktree_mode(file, index_mode)
  local stat = uv.fs_lstat(file)
  if not stat then
    return
  elseif stat.type == "file" then
    return REGULAR
  elseif stat.type == "link" then
    return SYMLINK
  elseif stat.type == "directory" and (index_mode == GITLINK or uv.fs_lstat(file .. "/.git")) then
    return GITLINK
  end
end

local function add_untracked(repo, path, entries, by_path)
  local mode = worktree_mode(repo.toplevel .. "/" .. path)
  if not mode then
    return
  end
  local entry = by_path[path]
  if entry then
    -- A file that was deleted from the index and exists again.
    entry.after = source(path, mode, "")
    entry.status = entry.status:sub(1, 1) .. "?"
  else
    entry = { path = path, status = "??", before = source(path, MISSING, ""), after = source(path, mode, "") }
    entries[#entries + 1] = entry
    by_path[path] = entry
  end
  if mode == GITLINK then
    entry.added, entry.removed = 1, entry.removed or 0
    return entry
  end
  local sides = entry.before.mode ~= MISSING and { entry.before.oid, "--", "./" .. path }
    or { "--no-index", "--", "/dev/null", "./" .. path }
  local out, err, code = repo:git(vim.list_extend({ "diff", "--numstat", "-z" }, sides))
  if code > 1 then -- 1 means that they differ
    error(err, 0)
  end
  local added, removed = (out ~= "" and out or "0\t0\t"):match("^([%d-]+)\t([%d-]+)\t")
  entry.added, entry.removed = tonumber(added), tonumber(removed)
  return entry
end

local function read_worktree(repo, base, git_opts, paths)
  -- Conflicts also give a record of the difference with our side; leave out the "U" one.
  local args = { git_opts, "diff", "--diff-filter=u", "--ita-invisible-in-index" }
  local unstaged, by_path = read_diff(repo, { args, "--ours" }, paths, ":0")
  local staged = read_diff(repo, { args, "--cached", base }, paths, base, ":0")
  for _, change in ipairs(read_status(repo, git_opts, paths)) do
    if change.status == "??" then
      local entry = add_untracked(repo, change.path, unstaged, by_path)
      if entry then
        entry.status = "?"
      end
    elseif change.ours_mode then
      local entry = by_path[change.path]
      if entry then
        entry.status = "U"
        entry.before.revision = ":2"
      else
        -- Unresolved, even if it is the same as our side.
        unstaged[#unstaged + 1] = {
          path = change.path,
          status = "U",
          before = source(change.path, change.ours_mode, change.ours_oid, ":2"),
          after = source(change.path, change.mode, ""),
          added = 0,
          removed = 0,
        }
      end
    end
  end
  -- Staged rows describe the index and display the file on disk.
  for _, entry in ipairs(staged) do
    entry.worktree_mode = worktree_mode(repo.toplevel .. "/" .. entry.path, entry.after.mode) or MISSING
  end
  return { { kind = "unstaged", entries = unstaged }, { kind = "staged", entries = staged } }
end

--- Give the entries of a comparison with a revision their staging status.
local function add_status(repo, base, git_opts, paths, entries, by_path)
  for _, entry in ipairs(entries) do
    entry.status = "  "
  end
  for _, change in ipairs(read_status(repo, git_opts, paths)) do
    local path = change.path
    if change.status == "??" then
      add_untracked(repo, path, entries, by_path)
    else
      local entry = by_path[path]
      if not entry then
        -- Changes can cancel out; the file can still be staged.
        local mode, oid = run(repo, "--literal-pathspecs", "ls-tree", "-z", base, "--", path):match("^(%d+) %w+ (%x+)\t")
        entry = {
          path = path,
          before = source(path, mode or MISSING, oid or "", base),
          after = source(path, change.mode, ""),
          added = 0,
          removed = 0,
        }
        entries[#entries + 1] = entry
        by_path[path] = entry
      end
      entry.status = change.status
      -- Staging a rename includes its origin, on the side that has the rename.
      if change.oldpath then
        if change.status:find("^[RC]") then
          entry.index_paths = { path, change.oldpath }
        end
        if change.status:find("^.[RC]") then
          entry.worktree_paths = { path, change.oldpath }
        end
      end
    end
  end
end

--- Directories first, then by name.
function M.compare_entries(a, b)
  local ap, bp = vim.split(a.path, "/", { plain = true }), vim.split(b.path, "/", { plain = true })
  for i = 1, math.min(#ap, #bp) do
    if (i < #ap) ~= (i < #bp) then
      return i < #ap
    elseif ap[i] ~= bp[i] then
      return ap[i] < bp[i]
    end
  end
  return a.path < b.path
end

--- Read a comparison; raises git's message. Must run in a task.
--- `revision` is "REV", "A..B", "A...B" or nil for the staged and unstaged changes; `paths` are
--- pathspecs relative to cwd; `show_commit` compares the revision with its parent.
function M.read(repo, revision, paths, cwd, show_commit)
  -- Pathspecs only take the prefix of cwd when git runs there.
  local git_opts = #paths > 0 and { "--no-literal-pathspecs", "--work-tree", repo.toplevel, "-C", cwd } or {}
  local base, target, commit
  local from, dots, to = (revision or ""):match("^(.-)(%.%.%.?)(.-)$")
  if show_commit then
    target = resolve(repo, revision)
    -- Merges compare with their first parent; a root commit has none.
    commit, base = read_message(repo, target)
  elseif not revision then
    local head, err = repo:git({ "rev-parse", "--verify", "HEAD" })
    -- The empty tree, in a repository without commits.
    base = vim.trim(err and repo:git({ "hash-object", "-t", "tree", "--stdin" }, "") or head)
  elseif from then
    base, target = resolve(repo, from), resolve(repo, to)
    if dots == "..." then
      base = run_line(repo, "merge-base", base, target)
    end
  else
    base = resolve(repo, revision)
  end

  local sections
  if not revision and not show_commit then
    sections = read_worktree(repo, base, git_opts, paths)
  else
    local args = target and { "diff-tree", "--root", "--no-commit-id", "-r", base or {}, target } or { "diff", base }
    local entries, by_path = read_diff(repo, { git_opts, args }, paths, base, target)
    if not target then
      add_status(repo, base, git_opts, paths, entries, by_path)
    end
    sections = { { entries = entries } }
  end
  for _, section in ipairs(sections) do
    table.sort(section.entries, M.compare_entries)
  end
  return { base = base, target = target, commit = commit, sections = sections }
end

return M
