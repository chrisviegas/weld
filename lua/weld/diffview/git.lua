-- What the diff views ask git, and conflict markers.
local M = {}

local git = require("weld.neogit.git")
local merge = git.merge

local HEADS = { "MERGE_HEAD", "REBASE_HEAD", "REVERT_HEAD", "CHERRY_PICK_HEAD" }

--- The file of :DiffviewLog: the commands given and everything the user was told.
M.log_file = vim.fn.stdpath("cache") .. "/diffview.log"

function M.record(msg, level)
  local names = { [vim.log.levels.WARN] = "WARN", [vim.log.levels.ERROR] = "ERROR" }
  vim.fn.mkdir(vim.fs.dirname(M.log_file), "p")
  vim.fn.writefile(vim.split(("[%-5s %s] %s"):format(names[level] or "INFO", os.date("%Y-%m-%d %H:%M:%S %z"), msg), "\n"), M.log_file, "a")
end

function M.notify(msg, level)
  vim.schedule(function()
    M.record(msg, level)
    vim.notify(msg, level or vim.log.levels.INFO, { title = "diffview.nvim" })
  end)
end

function M.error(msg)
  M.notify(msg, vim.log.levels.ERROR)
end

local function first_line(repo, args)
  local out, err = repo:git(args)
  return not err and out:match("^[^\n]+") or nil
end

local function empty_tree(repo)
  return first_line(repo, { "hash-object", "-t", "tree", "/dev/null" })
end

--- The two ends of a revision argument. Each is a commit, ":0" (the index) or "LOCAL" (the files).
--- opts: cached (index in place of the files), imply_local (files in place of HEAD)
function M.revisions(repo, arg, opts)
  if not arg then
    if opts.cached then
      return repo.head_oid or empty_tree(repo), ":0"
    end
    return ":0", "LOCAL"
  end
  local out, err = repo:git({ "rev-parse", "--revs-only", arg })
  local oids, excluded = {}, nil
  for oid in out:gmatch("[^\n]+") do
    if oid:sub(1, 1) == "^" then
      excluded = excluded or oid:sub(2)
    else
      oids[#oids + 1] = oid
    end
  end
  if err or not oids[1] then
    M.error(("Failed to parse rev %q!%s"):format(arg, err and "\nGit output: " .. err or ""))
    return
  end
  if not (excluded or arg:find("..", 1, true) or arg:find("^", 1, true) and arg:find("%^[!@%-]%d*$")) then
    return oids[1], opts.cached and ":0" or "LOCAL"
  end
  local left, right = excluded or oids[2] or empty_tree(repo), oids[1]
  if opts.imply_local then
    if right == repo.head_oid then
      right = "LOCAL"
    elseif left == repo.head_oid then
      left = "LOCAL"
    end
  end
  return left, right
end

--- Files out of the output of --raw --numstat -z: {path, old_path, status, old, new, adds, dels, binary}
local function parse_changes(text)
  local files, by_path = {}, {}
  local tokens, i = vim.split(text, "\0", { plain = true }), 1
  while i <= #tokens do
    local token = tokens[i]:gsub("^\n", "")
    local colons, meta = token:match("^(:+)(.+)$")
    local adds, dels, path = token:match("^([%d-]+)\t([%d-]+)\t(.*)$")
    if colons then
      local words, parents = vim.split(meta, " "), #colons
      local file = { status = words[#words]:sub(1, 1), old = words[parents + 2], new = words[2 * parents + 2] }
      i = i + 1
      if parents == 1 and (file.status == "R" or file.status == "C") then
        file.old_path = tokens[i]
        i = i + 1
      end
      file.path = tokens[i]
      if file.path and not by_path[file.path] then -- git may have been stopped halfway
        by_path[file.path] = file
        files[#files + 1] = file
      end
    elseif adds then
      if path == "" then
        path = tokens[i + 2]
        i = i + 2
      end
      local file = by_path[path]
      if file then
        file.adds, file.dels, file.binary = tonumber(adds), tonumber(dels), adds == "-"
      end
    end
    i = i + 1
  end
  return files
end

--- Set what each window of a file's diff shows.
local function set_sides(file, left, right)
  file.sides = {
    a = file.status ~= "A" and file.status ~= "?" and { rev = left, path = file.old_path or file.path, oid = file.old } or nil,
    b = file.status ~= "D" and { rev = right, path = file.path, oid = file.new } or nil,
  }
  if file.binary then
    file.sides = {}
  end
  return file
end

local function changes(repo, args, paths, kind, left, right)
  local cmd = { "diff", "--raw", "--numstat", "--no-abbrev", "--no-ext-diff", "--ignore-submodules", "-z" }
  local out, err = repo:git(merge(cmd, args, { "--" }, paths))
  if err then
    M.error("Failed to list the changed files!\n" .. err)
  end
  return vim.tbl_map(function(file)
    file.kind = kind
    return set_sides(file, left, right)
  end, parse_changes(out))
end

--- Conflicted files, by path.
local function conflicts(repo, paths)
  local by_path, list = {}, {}
  for entry in (repo:git(merge({ "ls-files", "--unmerged", "-z", "--" }, paths))):gmatch("%Z+") do
    local oid, stage, path = entry:match("^%d+ (%x+) (%d)\t(.*)$")
    local file = by_path[path]
    if not file then
      file = { path = path, status = "U", kind = "conflicting", sides = { b = { rev = "LOCAL", path = path } } }
      by_path[path], list[#list + 1] = file, file
    end
    file.sides[({ "d", "a", "c" })[tonumber(stage)]] = { rev = ":" .. stage, path = path, oid = oid }
  end
  return by_path, list
end

--- The changed files in sections. v: repo, left, right, paths, untracked, only
function M.files(v)
  local repo, left, right = v.repo, v.left, v.right
  local by_index = left == ":0" and right == "LOCAL"
  local conflicted, list = {}, {}
  if right == "LOCAL" then
    conflicted, list = conflicts(repo, v.paths)
  end
  local args = by_index and {}
    or left == "LOCAL" and { "-R", right }
    or right == "LOCAL" and { left }
    or right == ":0" and { "--cached", left }
    or { left, right }
  local working = vim.tbl_filter(function(file)
    return not conflicted[file.path]
  end, changes(repo, args, v.paths, "working", left, right))
  local staged = {}
  if by_index then
    local head = repo.head_oid or empty_tree(repo)
    staged = vim.tbl_filter(function(file)
      return not conflicted[file.path]
    end, changes(repo, { "--cached", head }, v.paths, "staged", head, ":0"))
    local untracked = v.untracked
    if untracked == nil then
      untracked = first_line(repo, { "config", "status.showUntrackedFiles" }) ~= "no"
    end
    if untracked then
      local out = repo:git(merge({ "ls-files", "--others", "--exclude-standard", "-z", "--" }, v.paths))
      for path in out:gmatch("%Z+") do
        working[#working + 1] = set_sides({ path = path, status = "?", kind = "working" }, left, right)
      end
      table.sort(working, function(x, y)
        return x.path < y.path
      end)
    end
  end
  if v.only then
    local section, name = unpack(v.only)
    local function keep(kind, files)
      return vim.tbl_filter(function(file)
        return (section == "staged") == (kind == "staged") and file.status ~= "?" and (not name or file.path == name)
      end, files)
    end
    list, working, staged = keep("conflicting", list), keep("working", working), keep("staged", staged)
  end
  return { conflicting = list, working = working, staged = staged }
end

--- Titles of the windows of a conflict, by side.
function M.merge_titles(repo)
  local theirs
  for _, name in ipairs(HEADS) do
    theirs = theirs or vim.uv.fs_stat(repo.gitdir .. "/" .. name) and name
  end
  if not theirs then
    return {}
  end
  local function describe(rev)
    local oid, refs = (first_line(repo, { "show", "-s", "--format=%H%x1f%D", rev, "--" }) or ""):match("^(%x+)\31(.*)$")
    return oid and oid:sub(1, 10) .. " " .. (refs ~= "" and "(" .. refs .. ")" or "") or ""
  end
  local base = first_line(repo, { "merge-base", "HEAD", theirs })
  return {
    a = " OURS (Current changes) " .. describe("HEAD"),
    b = " LOCAL (Working tree)",
    c = " THEIRS (Incoming changes) " .. describe(theirs):sub(1, 11),
    d = " BASE (Common ancestor) " .. (base and describe(base) or ""),
  }
end

function M.add(repo, paths)
  return select(2, repo:git(merge({ "add", "--" }, paths)))
end

function M.unstage(repo, paths)
  return select(2, repo:git(merge({ "reset", "--quiet" }, #paths > 0 and merge({ "--" }, paths) or nil)))
end

--- Put a file back to what it is in a commit, HEAD (staged) or the index.
function M.restore(repo, path, kind, commit)
  local full = repo.toplevel .. "/" .. path
  local buf = vim.fn.bufnr("^" .. vim.fn.escape(full, "*?,{}\\[]") .. "$")
  if buf ~= -1 and vim.bo[buf].modified then
    M.error("The file is open with unsaved changes! Aborting file restoration.")
    return
  end
  local from = commit or kind == "staged" and "HEAD" or nil
  local _, missing = repo:git({ "cat-file", "-e", (from or "") .. ":" .. path })
  local undo, err = ":!git rm " .. vim.fn.fnameescape(path), nil
  if vim.uv.fs_stat(full) then
    local oid = first_line(repo, { "hash-object", "-w", "--", path })
    if not oid then
      M.error("Failed to write file blob into the object database. Aborting file restoration.")
      return
    end
    undo = (":sp %s | %%!git show %s"):format(vim.fn.fnameescape(vim.fn.fnamemodify(full, ":~")), oid:sub(1, 11))
  end
  if not missing then
    err = select(2, repo:git(merge({ "checkout" }, { from }, { "--", path })))
    if buf ~= -1 then
      vim.cmd.checktime(buf)
    end
  else
    if buf ~= -1 then
      vim.api.nvim_buf_delete(buf, {})
    end
    if kind == "staged" then
      err = select(2, repo:git({ "rm", "-f", "--", path }))
    else
      err = select(2, vim.uv.fs_unlink(full))
    end
  end
  if err then
    M.error("Failed to revert file!\n" .. err)
  else
    M.notify(("File restored from %s. Undo with %s"):format(commit and commit:sub(1, 11) or from or "index", undo))
  end
end

-- History ------------------------------------------------------------------------------------

--- Files and folds of a commit out of the patch that git log -L prints.
local function parse_patch(text)
  local files, file = {}, nil
  for line in text:gmatch("[^\n]*") do
    local a, an, b, bn = line:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@")
    if line:match("^diff ") then
      file = { status = "M", hunks = {} }
      files[#files + 1] = file
    elseif not file then -- before the patch
    elseif a then
      table.insert(file.hunks, { a = { tonumber(a), tonumber(an) or 1 }, b = { tonumber(b), tonumber(bn) or 1 } })
    elseif #file.hunks == 0 then
      local side, path = line:match("^([-+])[-+][-+] (.*)$")
      if side == "-" then
        file.old_path = path:match("^a/(.*)$")
        file.status = file.old_path and "M" or "A"
      elseif side == "+" then
        file.path = path:match("^b/(.*)$")
        if not file.path then
          file.status, file.path = "D", file.old_path
        elseif file.old_path and file.old_path ~= file.path then
          file.status = "R"
        end
      end
    end
  end
  return vim.tbl_filter(function(f)
    return f.path ~= nil
  end, files)
end

--- Commits, each with its files. o: args, range, paths, lines (-L), base. Also an error message.
--- stream.on_commits gets the list of commits every time it grew.
function M.log(repo, o, stream)
  local format = "--format=%x1e%H%x1f%P%x1f%an%x1f%at%x1f%ar%x1f%ai%x1f%D%x1f%gd%x1f%s"
  local traced = #o.lines > 0
  local commits, pending = {}, {}
  local function add(record)
    local header, rest = record:match(traced and "^([^\n]*)(.*)$" or "^(%Z*)%z?(.*)$")
    local oid, parents, author, time, rel, iso, refs, selector, subject = unpack(vim.split(header, "\31", { plain = true }))
    local c = {
      oid = oid, author = author, refs = refs, selector = selector, subject = subject, folded = true,
      date = os.time() - tonumber(time) > 90 * 24 * 60 * 60 and iso or rel,
    }
    local parent = parents:match("^%x+")
    c.files = traced and parse_patch(rest) or parse_changes(rest)
    for _, file in ipairs(c.files) do
      file.commit = c
      set_sides(file, parent, o.base or oid)
      if file.adds then
        c.adds, c.dels = (c.adds or 0) + file.adds, (c.dels or 0) + file.dels
      end
      c.status = not traced and ((c.status or file.status) == file.status and file.status or "M") or nil
    end
    if #c.files == 0 and not traced and #o.paths == 0 then
      c.files = { { commit = c, sides = {}, empty = true } }
    end
    if #c.files > 0 then
      commits[#commits + 1] = c
    end
  end
  local function parse()
    for record in table.concat(pending):gmatch("[^\30]+") do
      add(record)
    end
  end
  function stream.on_data(data)
    local last = data:match(".*()\30") -- only the next commit tells that one is complete
    pending[#pending + 1] = data:sub(1, last and last - 1)
    if last then
      local known = #commits
      parse()
      pending = { data:sub(last) }
      if #commits > known then
        stream.on_commits(commits)
      end
    end
  end
  local _, err = repo:git(merge(
    { "log", format, "--no-color", "--no-ext-diff" },
    not traced and { "--raw", "--numstat", "--no-abbrev", "-z" } or nil,
    o.args,
    { o.range },
    traced and vim.tbl_map(function(l)
      return "-L" .. l
    end, o.lines) or merge({ "--" }, o.paths)
  ), nil, stream)
  parse()
  return commits, err
end

function M.valid_rev(repo, rev)
  local out, err = repo:git({ "rev-parse", "--revs-only", rev })
  return not err and out ~= "" and out:match("^%^?(%x+)") or nil
end

-- Completion ---------------------------------------------------------------------------------

--- Names of revisions, for an argument that may be a range.
function M.complete_revs(root, gitdir, lead)
  local function lines(...)
    return vim.fn.systemlist({ "git", "-C", root, ... })
  end
  local revs = vim.tbl_filter(function(name)
    return vim.uv.fs_stat(gitdir .. "/" .. name) ~= nil
  end, merge({ "HEAD", "FETCH_HEAD", "ORIG_HEAD" }, HEADS))
  revs = merge(
    revs,
    lines("rev-parse", "--symbolic", "--branches", "--tags", "--remotes"),
    lines("stash", "list", "--format=%gd")
  )
  local range = lead:match("^.*%.%.%.?")
  return range and vim.tbl_map(function(rev)
    return range .. rev
  end, revs) or revs
end

-- Conflicts ----------------------------------------------------------------------------------

--- Conflicts of a text: {first, last, ours, base, theirs} with line numbers and lines.
function M.conflicts(lines)
  local found, cur, part = {}, nil, nil
  for i, line in ipairs(lines) do
    local marker = line:match("^([<|=>])%1%1%1%1%1%1") and line:match("^.......(.?)")
    marker = marker and (marker == "" or marker == " ") and line:sub(1, 1) or nil
    if marker == "<" then
      cur, part = { first = i, ours = {}, base = {}, theirs = {} }, "ours"
    elseif cur and marker == "|" and part == "ours" then
      part = "base"
    elseif cur and marker == "=" and part ~= "theirs" then
      part = "theirs"
    elseif cur and marker == ">" and part == "theirs" then
      cur.last = i
      found[#found + 1] = cur
      cur = nil
    elseif cur then
      table.insert(cur[part], line)
    end
  end
  return found
end

return M
