-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- Git plumbing shared by weld.git, weld.neogit and weld.diffview: coroutine tasks, commands,
-- repository discovery and watching, index/blob access.
local M = {}

local uv = vim.uv

-- Coroutine tasks ----------------------------------------------------------------------------

local tasks = setmetatable({}, { __mode = "k" })

--- Run fn in a task that may use await/exec. Errors are reported like any callback error.
function M.async(fn, ...)
  local co = coroutine.create(fn)
  tasks[co] = true
  local function step(...)
    local ok, err = coroutine.resume(co, ...)
    if not ok then
      local trace = debug.traceback(co, err)
      vim.schedule(function()
        error(trace, 0)
      end)
    end
  end
  tasks[co] = step
  step(...)
end

--- Suspend the task until `start(resume)` calls resume; returns what it was given.
function M.await(start)
  local co = coroutine.running()
  local step, done, ret = tasks[co], false, nil
  local suspended = false
  start(function(...)
    if suspended then
      step(...)
    else
      done, ret = true, { n = select("#", ...), ... }
    end
  end)
  if done then
    return unpack(ret, 1, ret.n)
  end
  suspended = true
  return coroutine.yield()
end

--- Run a command; in a task it does not block. Returns {code, stdout, stderr}. In a task, stream.on_data
--- gets the output as it comes, in place of `stdout`, and stream.proc is the process.
function M.system(cmd, opts, stream)
  opts = vim.tbl_extend("keep", opts or {}, { text = false })
  local co = coroutine.running()
  if not (co and tasks[co]) then
    return vim.system(cmd, opts):wait()
  end
  if stream then
    opts.stdout = vim.schedule_wrap(function(_, data)
      if data then
        stream.on_data(data)
      end
    end)
  end
  return M.await(function(resume)
    local ok, proc = pcall(vim.system, cmd, opts, vim.schedule_wrap(resume))
    if not ok then
      resume({ code = -1, stdout = "", stderr = tostring(proc) })
    elseif stream then
      stream.proc = proc
    end
  end)
end

--- Split command output into lines, without the entry the final newline makes.
function M.lines(text)
  local lines = vim.split(text or "", "\n", { plain = true })
  if lines[#lines] == "" then
    lines[#lines] = nil
  end
  return lines
end

--- vim.text.diff on a worker thread, so a large file does not block the UI.
function M.diff_indices(old, new, opts)
  local a, b = table.concat(old, "\n"), table.concat(new, "\n")
  if not tasks[coroutine.running() or 0] or #a + #b < 100000 then
    return vim.text.diff(a, b, opts)
  end
  return M.await(function(resume)
    uv.new_work(function(a0, b0, o)
      return vim.mpack.encode(vim.text.diff(a0, b0, vim.mpack.decode(o)))
    end, vim.schedule_wrap(function(r)
      resume(vim.mpack.decode(r))
    end)):queue(a, b, vim.mpack.encode(opts))
  end)
end

-- Repository ---------------------------------------------------------------------------------

local Repo = {}
Repo.__index = Repo
local repos = {} -- by git dir

local function read_info(cwd)
  local r = M.system({
    "git", "rev-parse", "--path-format=absolute", "--show-toplevel", "--git-dir", "--git-common-dir",
    "HEAD", "--abbrev-ref", "HEAD",
  }, { cwd = cwd })
  local out = M.lines(r.stdout)
  -- An unborn branch fails after printing the directories.
  if #out < 3 or (r.code ~= 0 and #out > 4) or not uv.fs_stat(out[2]) then
    return
  end
  local info = { toplevel = out[1], gitdir = out[2], commondir = out[3] }
  if r.code ~= 0 then
    info.head = ""
    return info
  end
  info.head_oid, info.head = out[4], out[5]
  if info.head == "HEAD" then
    info.head = info.head_oid:sub(1, 7)
    if uv.fs_stat(info.gitdir .. "/rebase-merge") or uv.fs_stat(info.gitdir .. "/rebase-apply") then
      info.head = info.head .. "(rebasing)"
    end
  else
    info.branch = info.head
  end
  return info
end

--- The repository containing directory cwd, or nil. Every get needs a matching unref.
function M.get(cwd)
  if not uv.fs_stat(cwd) then
    return
  end
  local info = read_info(cwd)
  if not info then
    return
  end
  local repo = repos[info.gitdir]
  if not repo then
    repo = setmetatable({ refs = 0, callbacks = {}, handles = {}, waiters = {} }, Repo)
    repos[info.gitdir] = repo
  end
  for k, v in pairs(info) do
    repo[k] = v
  end
  repo.refs = repo.refs + 1
  repo:_watch()
  return repo
end

--- The repository of a git dir that is already in use.
function M.get_open(gitdir)
  local repo = repos[gitdir]
  if repo then
    repo.refs = repo.refs + 1
  end
  return repo
end

function Repo:ref()
  self.refs = self.refs + 1
  return self
end

function Repo:unref()
  self.refs = self.refs - 1
  if self.refs == 0 then
    repos[self.gitdir] = nil
    for dir, handle in pairs(self.handles) do
      handle:close()
      self.handles[dir] = nil
    end
    if self.timer then
      self.timer:close()
      self.timer = nil
    end
  end
end

function Repo:_watch()
  local ref_dir = self.commondir .. "/refs/heads"
  if self.branch and self.branch:find("/") then
    ref_dir = ref_dir .. "/" .. vim.fs.dirname(self.branch)
  end
  local wanted = {}
  for _, dir in ipairs({ self.gitdir, self.commondir, self.commondir .. "/reftable", ref_dir }) do
    wanted[dir] = uv.fs_stat(dir) ~= nil or nil
  end
  for dir, handle in pairs(self.handles) do
    if not wanted[dir] then
      handle:close()
      self.handles[dir] = nil
    end
  end
  for dir in pairs(wanted) do
    if not self.handles[dir] then
      local handle = assert(uv.new_fs_event())
      self.handles[dir] = handle
      handle:start(dir, {}, function(err, name)
        if err or (name and (vim.startswith(name, "index.lock") or vim.startswith(name, ".watchman-cookie"))) then
          return
        end
        if self.refs > 0 then
          self.event_at = uv.hrtime()
          self.timer = self.timer or assert(uv.new_timer())
          self.timer:start(200, 0, vim.schedule_wrap(function()
            if self.refs > 0 then
              M.async(self._changed, self)
            end
          end))
        end
      end)
    end
  end
end

function Repo:_changed()
  local info = read_info(self.toplevel)
  if not info or self.refs == 0 then
    return
  end
  self.head_oid, self.head, self.branch = info.head_oid, info.head, info.branch
  self:_watch()
  for _, cb in ipairs(vim.deepcopy(self.callbacks)) do
    M.async(cb)
  end
end

--- Call cb in a task after the git dir changed; returns the function that stops it.
--- self.event_at is when the last change was seen, in uv.hrtime().
function Repo:on_update(cb)
  table.insert(self.callbacks, cb)
  return function()
    self.callbacks = vim.tbl_filter(function(c)
      return c ~= cb
    end, self.callbacks)
  end
end

--- Run fn while no other task holds this repository's index.
function Repo:lock(fn)
  while self.locked do
    M.await(function(resume)
      table.insert(self.waiters, resume)
    end)
  end
  self.locked = true
  local r = { pcall(fn) }
  self.locked = false
  local waiter = table.remove(self.waiters, 1)
  if waiter then
    vim.schedule(waiter)
  end
  if not r[1] then
    error(r[2], 0)
  end
  return unpack(r, 2, table.maxn(r))
end

--- Run git here. Returns stdout, an error message when it failed, and the exit code. stream: see M.system.
function Repo:git(args, stdin, stream)
  -- Without optional locks a read never writes the index, which would look like a change.
  local cmd = { "git", "--no-optional-locks", "-c", "core.quotepath=off", "-c", "color.ui=false", "-C", self.toplevel }
  local r = M.system(vim.list_extend(cmd, args), { stdin = stdin }, stream)
  local err = r.code ~= 0 and (vim.trim(r.stderr) ~= "" and vim.trim(r.stderr) or "git " .. args[1] .. " failed") or nil
  return r.stdout, err, r.code
end

function Repo:check_attr(attr, relpath)
  local out = self:git({ "check-attr", "-z", attr, "--", relpath })
  return vim.split(out, "\0", { plain = true })[3]
end

--- The clean/smudge driver that applies to a path, if one is configured.
function Repo:filter(relpath)
  local driver = self:check_attr("filter", relpath)
  if not driver or driver == "" or driver == "set" or driver == "unset" or driver == "unspecified" then
    return
  end
  local out = self:git({ "config", "--get-regexp", "^filter\\..*\\.(clean|smudge|process)$" })
  for _, line in ipairs(M.lines(out)) do
    for _, kind in ipairs({ "clean", "smudge", "process" }) do
      local prefix = "filter." .. driver .. "." .. kind .. " "
      if vim.startswith(line, prefix) and #line > #prefix then
        return driver
      end
    end
  end
end

local function autocrlf(repo)
  local value = vim.trim((repo:git({ "config", "--get", "core.autocrlf" }))):lower()
  return value == "true" or value == "input" or value == "yes" or value == "on" or value == "1"
end

--- Index state of a file: {relpath, mode, oid, conflict, crlf}; relpath is nil when git ignores it.
--- `crlf` is "text"/"auto" when git turns CRLF into LF on the way into the index.
function Repo:index_info(relpath)
  local info = {}
  local out, err = self:git({
    "--literal-pathspecs", "ls-files", "-z", "--stage", "--others", "--exclude-standard", "--eol", "--", relpath,
  })
  if err then
    return info
  end
  for _, entry in ipairs(vim.split(out, "\0", { plain = true, trimempty = true })) do
    local stage, eol, path = entry:match("^(%d+ %x+ %d)\t([^\t]*)\t(.*)$")
    if stage then
      local mode, oid, n = stage:match("^(%d+) (%x+) (%d)$")
      if tonumber(n) <= 1 then
        info.mode, info.oid = mode, oid
      end
      info.conflict = info.conflict or n ~= "0"
    else
      eol, path = entry:match("^([^\t]*)\t(.*)$")
    end
    info.relpath = path
    local index_eol, attr = eol:match("^(%S+)%s+%S*%s+attr/(.-)%s*$")
    if attr == "text" then
      info.crlf = "text"
    elseif index_eol ~= "i/crlf" and index_eol ~= "i/mixed" and (attr == "text=auto" or (attr == "" and autocrlf(self))) then
      info.crlf = "auto"
    end
  end
  return info
end

--- Convert between utf-8 and a buffer's fileencoding; text is returned as is when it cannot be.
function M.iconv(text, from, to)
  if from == to then
    return text
  end
  return vim.iconv(text, from, to) or text
end

--- Lines of `object` ("<oid>" or "<rev>:<path>") in utf-8, or nil when it does not exist.
function Repo:blob(object, relpath, encoding, filter)
  local out, err
  if filter then
    out, err = self:git({ "cat-file", "--filters", "--path=" .. relpath, object })
  else
    out, err = self:git({ "cat-file", "blob", object })
  end
  if err then
    return nil, err
  end
  return vim.split(M.iconv(out, encoding or "utf-8", "utf-8"), "\n", { plain = true })
end

--- Renames between a revision (HEAD) and the index, as {[old] = new}.
function Repo:renames(revision)
  local args = { "diff", "--name-status", "-z", "--find-renames", "--find-copies", "--cached", revision }
  local out = self:git(args)
  local fields, ret, i = vim.split(out, "\0", { plain = true }), {}, 1
  while fields[i] and fields[i] ~= "" do
    if fields[i]:match("^[RC]") then
      if vim.startswith(fields[i], "R") then
        ret[fields[i + 1]] = fields[i + 2]
      end
      i = i + 3
    else
      i = i + 2
    end
  end
  return ret
end

--- Lines of a path at a revision, following renames up to the index.
--- Returns nil when the revision has no such file, and the path it had there.
function Repo:revision_text(revision, relpath, encoding, filter)
  local text = self:blob(revision .. ":" .. relpath, relpath, encoding, filter)
  if text or vim.startswith(revision, ":") then
    return text, relpath
  end
  local old
  for from, to in pairs(self:renames(revision)) do
    if to == relpath then
      old = from
    end
  end
  if not old then
    local out = self:git({
      "log", "--follow", "--name-status", "--diff-filter=R", "--format=", revision .. "..HEAD", "--", relpath,
    })
    local lines = M.lines(out)
    old = lines[#lines] and lines[#lines]:match("^R%d*\t([^\t]*)\t")
  end
  if old then
    return self:blob(revision .. ":" .. old, old, encoding, filter), old
  end
end

--- Store text as a blob; with relpath the path's filters and line ending rules apply.
function Repo:hash_object(text, relpath)
  local args = { "hash-object", "-w", "--stdin" }
  if relpath then
    vim.list_extend(args, { "--path", relpath })
  end
  local out, err = self:git(args, text)
  return not err and vim.trim(out) or nil, err
end

--- Point an index entry at a blob.
function Repo:update_index(mode, oid, relpath, add)
  local args = { "update-index", "--cacheinfo", ("%s,%s,%s"):format(mode, oid, relpath) }
  if add then
    table.insert(args, 2, "--add")
  end
  local _, err = self:git(args)
  return err
end

return M
