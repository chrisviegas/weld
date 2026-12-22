-- Derived from neogit (MIT, NeogitOrg)
-- What neogit knows about a repository, and the commands it runs. Everything here runs in a task.
local M = {}

local Repo = require("weld.git.repo")
local uv = vim.uv

M.history = {} -- finished commands: {cmd, code, stdout, stderr, time, hidden}
M.state = nil -- see refresh()

function M.merge(...)
  local out = {}
  for i = 1, select("#", ...) do
    for _, v in ipairs(select(i, ...) or {}) do
      out[#out + 1] = v
    end
  end
  return out
end

--- Values without nil/"" holes or duplicates, in order.
function M.unique(list, n)
  local out, seen = {}, {}
  for i = 1, n or table.maxn(list) do
    local v = list[i]
    if v and v ~= "" and not seen[v] then
      seen[v] = true
      out[#out + 1] = v
    end
  end
  return out
end

--- Run functions as concurrent tasks and wait for all of them.
function M.parallel(fns)
  local left, failure = #fns, nil
  Repo.await(function(resume)
    if left == 0 then
      return resume()
    end
    for _, fn in ipairs(fns) do
      Repo.async(function()
        local ok, err = xpcall(fn, debug.traceback)
        failure = failure or (not ok and err) or nil
        left = left - 1
        if left == 0 then
          resume()
        end
      end)
    end
  end)
  if failure then
    error(failure, 0)
  end
end

-- Commands -----------------------------------------------------------------------------------

local function strip_ansi(s)
  return (s:gsub("\27%[[%d;?]*[%a]", ""):gsub("\r", ""))
end

local function finish(cmd, code, stdout, stderr, start, hidden)
  local r = {
    cmd = table.concat(cmd, " "),
    code = code,
    ok = code == 0,
    stdout = stdout,
    stderr = stderr,
    time = math.floor((uv.hrtime() - start) / 1e6),
    hidden = hidden,
  }
  table.insert(M.history, r)
  if #M.history > 1000 then
    table.remove(M.history, 1)
  end
  return r
end

--- Query the repository. Returns the lines git printed, and the whole result.
--- opts: cwd, stdin, env, visible (listed in the command history)
function M.query(args, opts)
  opts = opts or {}
  local cmd = M.merge({ "git" }, args)
  local start = uv.hrtime()
  local full = M.merge({
    "git", "--no-pager", "--literal-pathspecs", "--no-optional-locks",
    "-c", "core.preloadindex=true", "-c", "core.quotepath=false", "-c", "color.ui=never", "-c", "diff.noprefix=false",
    "-c", "diff.mnemonicPrefix=false", "-c", "log.showSignature=false",
  }, args)
  local r = Repo.system(full, { cwd = opts.cwd or M.state.root, stdin = opts.stdin, env = opts.env })
  local lines = Repo.lines(r.stdout)
  local result = finish(cmd, r.code, lines, Repo.lines(r.stderr), start, not opts.visible)
  result.raw = r.stdout
  return lines, result
end

function M.query1(args, opts)
  return M.query(args, opts)[1]
end

local prompts = {
  { "^Are you sure you want to continue connecting", false },
  { "^Username for ", false },
  { "^Enter passphrase", true },
  { "^Password for", true },
  { "^Enter PIN for", true },
}

--- Run a command that changes something. opts: pty (credentials can be asked, and a fatal error is
--- told, unless silent), env, stdin (text),
--- on_retry(env), user (args are a whole command the user typed: keep the console open), long (known to
--- take its time: no console).
function M.run(args, opts)
  opts = opts or {}
  local cmd = opts.user and args or M.merge({ "git", "--no-pager", "-c", "diff.noprefix=false" }, args)
  local shown = opts.user and args or M.merge({ "git" }, args)
  local hook = M.has_hook(args[1]) and not vim.tbl_contains(args, "--no-verify")
  local env = vim.tbl_extend("force", { TERM = "xterm-256color", LANGUAGE = "en" }, opts.env or {})
  local attempts, cached = 0, {}

  local function once()
    local start = uv.hrtime()
    local asked_password, cancelled, told = false, false, false
    local out = { stdout = { "" }, stderr = { "" } }
    local console = require("weld.neogit.console").new(table.concat(shown, " "))
    local job
    local function on_prompt(line)
      line = strip_ansi(line)
      for _, p in ipairs(prompts) do
        if line:match(p[1]) and line:match("[?:]%s*$") then
          local value = cached[line]
          console:pause()
          if not value then
            vim.fn.inputsave()
            local ok, answer = pcall(p[2] and vim.fn.inputsecret or vim.fn.input, {
              prompt = line,
              cancelreturn = "\0",
            })
            vim.fn.inputrestore()
            value = ok and answer or "\0"
          end
          if p[2] then
            asked_password = true
          elseif value ~= "\0" then
            cached[line] = value
          end
          if value == "\0" or value == "\n" then
            cancelled = true
            vim.fn.jobstop(job)
          else
            vim.api.nvim_chan_send(job, value .. "\n")
          end
          console:resume()
          return
        end
      end
    end
    local function collect(name)
      return function(_, data)
        local lines = out[name]
        lines[#lines] = lines[#lines] .. data[1]
        for i = 2, #data do
          lines[#lines + 1] = data[i]
        end
        console:write(table.concat(data, "\r\n"))
        if opts.pty and not opts.silent and not opts.user then
          for i = 1, #data do
            local line = strip_ansi(data[i])
            if not told and line:match("^fatal") then
              told = true
              M.error(line)
            end
          end
        end
        if opts.pty and lines[#lines] ~= "" then
          vim.schedule(function()
            on_prompt(lines[#lines])
          end)
        end
      end
    end
    local code = Repo.await(function(resume)
      job = vim.fn.jobstart(cmd, {
        cwd = opts.cwd or M.state.root,
        env = env,
        pty = opts.pty,
        width = 200,
        height = 24,
        on_stdout = collect("stdout"),
        on_stderr = collect("stderr"),
        on_exit = vim.schedule_wrap(function(_, c)
          resume(c)
        end),
      })
      console.job = job
      if opts.stdin then
        vim.api.nvim_chan_send(job, opts.stdin)
      end
      if not opts.pty then
        vim.fn.chanclose(job, "stdin")
      end
      if opts.user then
        console.keep = true
        console:show()
      elseif not opts.long then
        console:start(hook and 800 or 2000)
      end
    end)
    for _, lines in pairs(out) do
      for i, l in ipairs(lines) do
        lines[i] = strip_ansi(l)
      end
      if lines[#lines] == "" then
        lines[#lines] = nil
      end
    end
    local r = finish(shown, code, out.stdout, out.stderr, start)
    r.cancelled = cancelled or console.stopped
    console:done(code, hook and code ~= 0 and not r.cancelled and not M.any_unmerged())
    return r, asked_password
  end

  local r, asked = once()
  while not r.ok and asked and not r.cancelled and attempts < 2 do
    attempts = attempts + 1
    M.warn("Authentication Failed")
    if opts.on_retry then
      opts.on_retry(env)
    end
    r, asked = once()
  end
  if not r.ok and asked and not r.cancelled then
    M.error("Authentication failed after 3 attempts")
  end
  return r
end

--- Whether run() worked. As in neogit a failure shows only in the command history: a caller that
--- wants to say more does so.
function M.try(args, opts)
  local r = M.run(args, opts)
  return r.ok, r
end

local function notify(level)
  return function(msg)
    vim.schedule(function()
      vim.notify(msg, level, { title = "Neogit", icon = "󰊢" })
    end)
  end
end
M.info, M.warn, M.error = notify(vim.log.levels.INFO), notify(vim.log.levels.WARN), notify(vim.log.levels.ERROR)

function M.event(name, data)
  vim.api.nvim_exec_autocmds("User", { pattern = "Neogit" .. name, modeline = false, data = data })
end

local hooks = {
  commit = { "pre-commit", "pre-merge-commit", "prepare-commit-msg", "commit-msg", "post-commit", "post-rewrite" },
  merge = { "pre-merge-commit", "commit-msg", "post-merge" },
  rebase = { "pre-rebase", "post-rewrite" },
  checkout = { "post-checkout" },
  push = { "pre-push" },
}

function M.has_hook(cmd)
  for _, name in ipairs(hooks[cmd] or {}) do
    if M.state and uv.fs_access(M.state.commondir .. "/hooks/" .. name, "X") then
      return true
    end
  end
  return false
end

-- Diffs --------------------------------------------------------------------------------------

local function parse_hunks(lines, first, file)
  local hunks, hunk = {}, nil
  for i = first, #lines do
    local line = lines[i]
    local index_from, index_len, disk_from, disk_len
    if line:match("^@@@") then
      index_from, index_len, disk_from, disk_len = line:match("^@@@* %-(%d+),?(%d*) .* %+(%d+),?(%d*) @@@*")
    else
      index_from, index_len, disk_from, disk_len = line:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@")
    end
    if index_from then
      hunk = {
        file = file,
        line = line,
        lines = {},
        index_from = tonumber(index_from),
        index_len = tonumber(index_len) or 1,
        disk_from = tonumber(disk_from),
        disk_len = tonumber(disk_len) or 1,
      }
      hunks[#hunks + 1] = hunk
    elseif hunk then
      table.insert(hunk.lines, line)
    end
  end
  for _, h in ipairs(hunks) do
    h.hash = vim.fn.sha256(table.concat(h.lines, "\n"))
  end
  return hunks
end

--- One file of a patch: {kind, file, info, hunks, lines}.
local function parse_file(lines)
  local kind, info, old, new, first = "modified", {}, nil, nil, #lines + 1
  for i, l in ipairs(lines) do
    if l:match("^@@") then
      first = i
      break
    elseif l:match("^new file mode") then
      kind = "new file"
    elseif l:match("^deleted file mode") then
      kind = "deleted file"
    elseif l:match("^rename from ") or l:match("^copy from ") then
      kind, old = l:match("^copy") and "copied" or "renamed", l:match("from (.*)")
      info[1] = l
    elseif l:match("^rename to ") or l:match("^copy to ") then
      new = l:match("to (.*)")
      info[2] = l
    elseif l:match("^old mode") or l:match("^new mode") or l:match("^Binary files") then
      info[#info + 1] = l
    elseif not old and l:match("^%-%-%- a/") then
      old = l:match("^%-%-%- a/(.-)\t?$")
    elseif not new and l:match("^%+%+%+ b/") then
      new = l:match("^%+%+%+ b/(.-)\t?$")
    end
  end
  local file = (kind == "renamed" or kind == "copied") and ("%s -> %s"):format(old, new) or new or old
  if not file then -- no textual change
    file = lines[1]:match("^diff %-%-git a/(.*) b/%1$") or lines[1]:match(" b/(.*)$") or lines[1]:match("^diff %-%-%a+ (.*)$")
  end
  local hunks = parse_hunks(lines, first, new or old or file)
  return { kind = kind, file = file, info = info, hunks = hunks, lines = lines }
end

function M.parse_diff(lines)
  local files, cur = {}, nil
  for _, l in ipairs(lines) do
    if l:match("^diff %-") then
      cur = {}
      files[#files + 1] = cur
    end
    if cur then
      cur[#cur + 1] = l
    end
  end
  return vim.tbl_map(parse_file, files)
end

local none = { kind = "", file = "", info = {}, hunks = {}, lines = {} }

--- The diff of a file in the status buffer.
function M.item_diff(section, item)
  local args = { "diff", "--no-ext-diff" }
  if section == "untracked" then
    vim.list_extend(args, { "--no-index", "--", "/dev/null", item.name })
  elseif section == "staged" then
    vim.list_extend(args, { "--cached", "--", item.name, item.original_name })
  else
    vim.list_extend(args, { "--", item.name })
  end
  return M.parse_diff((M.query(args)))[1] or none
end

--- Patch text for lines from..to (all by default) of a hunk; "" when none of them changes anything.
function M.patch(hunk, opts)
  opts = opts or {}
  local from, to = opts.from or 1, opts.to or #hunk.lines
  local out = {}
  local len_start, len_offset = hunk.index_len, 0
  local readd, first_added
  local changes = false
  for k = from, to do
    if vim.startswith(hunk.lines[k] or "", "+") then
      first_added = hunk.lines[k]:sub(2)
      break
    end
  end
  for k, line in ipairs(hunk.lines) do
    local op, text = line:sub(1, 1), line:sub(2)
    if op == "+" or op == "-" then
      if from <= k and k <= to then
        len_offset = len_offset + (op == "+" and 1 or -1)
        out[#out + 1] = line
        changes = true
      elseif not opts.reverse then
        if op == "-" then
          -- A kept last line without final newline can't stay context when lines are added after it.
          if k < from and first_added and vim.startswith(hunk.lines[k + 1] or "", "\\") then
            out[#out + 1] = line
            len_offset = len_offset - 1
            if first_added ~= text then
              readd = "+" .. text
              len_offset = len_offset + 1
            end
          else
            out[#out + 1] = " " .. text
          end
        end
      else
        if op == "+" then
          out[#out + 1] = " " .. text
        end
        len_start = len_start + (op == "-" and -1 or 1)
      end
    else
      out[#out + 1] = line
      if readd then
        out[#out + 1] = readd
        readd = nil
      end
    end
  end
  if not changes then
    return ""
  end
  table.insert(out, 1, ("@@ -%d,%d +%d,%d @@"):format(hunk.index_from, len_start, hunk.index_from, len_start + len_offset))
  table.insert(out, 1, "+++ b/" .. hunk.file)
  table.insert(out, 1, "--- a/" .. hunk.file)
  return table.concat(out, "\n") .. "\n"
end

function M.apply(patch, flags)
  if patch == "" then
    return { ok = true }
  end
  return M.run(M.merge({ "apply" }, flags, { "--ignore-space-change", "-" }), { stdin = patch })
end

-- Log ----------------------------------------------------------------------------------------

local fields = {
  "oid", "%H", "abbrev", "%h", "parent", "%P", "refs", "%D", "subject", "%s", "body", "%b", "author_name", "%aN",
  "author_email", "%aE", "author_date", "%aD", "committer_name", "%cN", "committer_email", "%cE", "committer_date", "%cD",
  "rel_date", "%cr", "unix_date", "%ct", "author_local_date", "%ad", "committer_local_date", "%cd",
}

--- Commits. args are git log arguments; with graph each also has .graph, and rows between commits
--- appear as {graph = ...}.
function M.log(args, graph, files, visible)
  args = vim.list_slice(args or {})
  local count
  for _, a in ipairs(args) do
    count = count or tonumber(a:match("^%-%-max%-count=(%d+)$"))
  end
  if not count then
    table.insert(args, 1, "--max-count=256")
  end
  local ordered = vim.iter(args):any(function(a)
    return a == "--topo-order" or a == "--date-order" or a == "--author-date-order"
  end)
  if graph and not ordered then
    table.insert(args, 1, "--topo-order")
  end
  local names, format = {}, {}
  for i = 1, #fields, 2 do
    names[#names + 1], format[#format + 1] = fields[i], fields[i + 1]
  end
  for i, a in ipairs(args) do
    if a == "--show-signature" then
      table.remove(args, i)
      if (count or 256) <= 256 then
        names[#names + 1], format[#format + 1] = "signature", "%G?"
      end
      break
    end
  end
  local cmd = M.merge({ "log", "--no-patch", "--format=" .. table.concat(format, "%x1f") .. "%x1e" }, args)
  if files and #files > 0 then
    table.insert(cmd, "--")
    vim.list_extend(cmd, files)
  end
  local _, r = M.query(cmd, { visible = visible })
  local commits = {}
  for _, record in ipairs(vim.split(r.raw, "\30\n?", { trimempty = true })) do
    local c = {}
    for i, v in ipairs(vim.split(record, "\31", { plain = true })) do
      c[names[i]] = v
    end
    if c.subject then
      c.body = c.body:gsub("[\r\n]+$", "")
      c.rel_date = c.rel_date:gsub(" ago$", "")
      commits[#commits + 1] = c
    end
  end
  return graph and require("weld.neogit.graph").build(commits) or commits, r
end

function M.message(rev)
  return M.query1({ "log", "-1", "--format=%s", rev })
end

function M.oid(rev)
  return M.query1({ "rev-parse", "--verify", "--quiet", rev })
end

function M.is_ancestor(a, b)
  return select(2, M.query({ "merge-base", "--is-ancestor", a, b })).ok
end

function M.has_parent(commit)
  return M.oid(commit .. "^") ~= nil
end

--- Split "%D" into head, local names, {name = remotes} and tags.
function M.decorations(refs)
  local out = { locals = {}, remotes = {}, tags = {}, names = {} }
  for _, name in ipairs(vim.split(refs, ", ", { trimempty = true })) do
    local tag = name:match("^tag: (.*)")
    if tag then
      table.insert(out.tags, tag)
    else
      local head = name:match("^HEAD %-> (.*)")
      name = head or name
      out.head = head or out.head
      local remote, branch
      for _, r in ipairs(M.state.remotes) do
        if vim.startswith(name, r .. "/") then
          remote, branch = r, name:sub(#r + 2)
        end
      end
      if branch ~= "HEAD" then
        local key = branch or (name == "HEAD" and "@" or name)
        if not out.locals[key] and not out.remotes[key] then
          table.insert(out.names, key)
        end
        if remote then
          out.remotes[key] = out.remotes[key] or {}
          table.insert(out.remotes[key], remote)
        else
          out.locals[key] = true
        end
      end
    end
  end
  return out
end

--- Files and summary of --stat output.
function M.parse_stat(lines)
  local files, summary = {}, ""
  for _, l in ipairs(lines) do
    local path, changes = l:match("^ (.*)%s+|%s+(.*)$")
    if path then
      local n, plus, minus = changes:match("^(%d+) ?(%+*)(%-*)$")
      table.insert(files, { path = path, changes = n or changes, insertions = plus or "", deletions = minus or "" })
    elseif l:match("^ %d+ file") then
      summary = vim.trim(l)
    end
  end
  return files, summary
end

--- Everything the commit view shows.
function M.commit(rev)
  local info = M.log({ "--max-count=1", rev })[1]
  if not info then
    return
  end
  info.arg = rev
  info.description = M.merge({ info.subject }, info.body ~= "" and M.merge({ "" }, vim.split(info.body, "\n")) or {})
  -- A stash is a merge; magit and neogit show it against its first parent too.
  info.diffs = M.parse_diff((M.query({ "show", "--no-ext-diff", "--format=fuller", info.oid }, { visible = true })))
  info.files, info.summary = M.parse_stat((M.query({ "show", "--format=", "--stat", rev })))
  if vim.fn.executable("gpg") == 1 then
    info.signature = select(2, M.query({ "verify-commit", info.oid }, { visible = true })).stderr
  end
  return info
end

--- Reflog entries: {oid, index, type, subject, rel_date}.
function M.reflog(ref, args)
  args = vim.tbl_filter(function(a)
    return a ~= "--simplify-by-decoration" and a ~= "--follow"
  end, args)
  local out = {}
  local lines = M.query(M.merge({ "reflog", "show", "--format=%H%x1f%gs%x1f%cr" }, args, { ref, "--" }))
  for i, l in ipairs(lines) do
    local oid, text, date = unpack(vim.split(l, "\31", { plain = true }))
    local command, message = (text or ""):match("^(.-): (.*)")
    command = command or (text or ""):match("^(.-):")
    if command then
      if command:match("^pull") then
        command = "pull"
      elseif command:match("^merge") then
        command, message = "merge", (command:match("^merge (.*)") or "") .. ": " .. (message or "")
      elseif command:match("^rebase") then
        command = "rebase " .. (command:match("%((.-)%)") or command)
      elseif command:match("commit %(.-%)") then
        command = command:match("%((.-)%)")
      end
      table.insert(out, { oid = oid, index = i - 1, type = command, subject = message or "", rel_date = date })
    end
  end
  return out
end

-- Refs and configuration ---------------------------------------------------------------------

function M.refs(namespace)
  return vim.tbl_map(function(l)
    return (l:gsub("^refs/[^/]*/", ""))
  end, (M.query({ "for-each-ref", "--sort=-committerdate", "--format=%(refname)", namespace })))
end

--- Every ref with what the refs view shows of it, by kind; remote branches by remote.
function M.all_refs()
  local out = { branches = {}, remotes = {}, tags = {} }
  local format = table.concat({
    "%(HEAD)", "%(objectname)", "%(refname)", "%(refname:short)", "%(upstream:trackshort)", "%(upstream:short)", "%(subject)",
  }, "%1f")
  for _, l in ipairs((M.query({ "for-each-ref", "--sort=-committerdate", "--format=" .. format }))) do
    local head, oid, ref, name, track, upstream, subject = unpack(vim.split(l, "\31", { plain = true }))
    local r = { head = head == "*", oid = oid, name = name, track = track, upstream = upstream, subject = subject, full = name }
    local kind = ref:match("^refs/([^/]+)")
    if kind == "heads" then
      r.type = "branch"
      table.insert(out.branches, r)
    elseif kind == "remotes" then
      r.type = "remote"
      r.remote, r.name = ref:match("^refs/remotes/([^/]*)/(.*)$")
      r.full = r.remote .. "/" .. r.name
      out.remotes[r.remote] = out.remotes[r.remote] or {}
      table.insert(out.remotes[r.remote], r)
    elseif kind == "tags" then
      r.type, r.full = "tag", "tags/" .. name
      table.insert(out.tags, r)
    end
  end
  return out
end

--- Commits of head missing upstream, newest first, "+" or "-" when an equivalent one is there.
function M.cherries(upstream, head)
  return vim.iter((M.query({ "cherry", "--verbose", upstream, head }))):rev():map(function(l)
    local status, oid, subject = l:match("^([+-]) (%x+) ?(.*)")
    return { status = status, oid = oid, subject = subject }
  end):totable()
end

function M.locals()
  return M.refs("refs/heads/")
end

function M.remote_branches()
  return M.refs("refs/remotes/")
end

function M.branches()
  return M.merge(M.locals(), M.remote_branches())
end

--- Every branch but the current one and the remotes' HEAD.
function M.other_branches()
  return vim.tbl_filter(function(b)
    return b ~= M.state.branch and not b:match("/HEAD$")
  end, M.branches())
end

function M.tags()
  return M.refs("refs/tags/")
end

function M.heads()
  return vim.tbl_filter(function(h)
    return uv.fs_stat(M.state.gitdir .. "/" .. h) ~= nil
  end, { "HEAD", "ORIG_HEAD", "FETCH_HEAD", "MERGE_HEAD", "CHERRY_PICK_HEAD" })
end

function M.stashes()
  return (M.query({ "stash", "list" }))
end

--- A configuration value, or nil when unset. scope: "local", "global" or nil for what applies.
function M.config(key, scope)
  local value = M.query1(M.merge({ "config" }, { scope and "--" .. scope }, { "--includes", "--get", key }))
  return value ~= "" and value or nil
end

function M.set_config(key, value)
  if value and value ~= "" then
    M.run({ "config", key, value })
  elseif M.config(key, "local") then
    M.run({ "config", "--unset", key })
  end
end

function M.branch_exists(name)
  return select(2, M.query({ "show-ref", "--verify", "--quiet", "refs/heads/" .. name })).ok
end

--- "origin/x" → "origin", "x"; a local branch → ".", name.
function M.parse_remote_branch(ref)
  if M.branch_exists(ref) then
    return ".", ref
  end
  for _, r in ipairs(M.state.remotes) do
    if vim.startswith(ref, r .. "/") then
      return r, ref:sub(#r + 2)
    end
  end
  return ref:match("^([^/]*)/(.*)$")
end

function M.push_remote(branch)
  branch = branch or M.state.branch
  return branch and M.config("branch." .. branch .. ".pushRemote", "local")
end

function M.upstream_of(name)
  return M.query1({ "rev-parse", "--symbolic-full-name", "--abbrev-ref", name .. "@{upstream}" }, { visible = true })
end

function M.upstream_remote()
  local s = M.state
  if s.upstream then
    return s.upstream.remote
  end
  return #s.remotes == 1 and s.remotes[1] or vim.tbl_contains(s.remotes, "origin") and "origin" or nil
end

function M.base_branch()
  return M.config("neogit.baseBranch")
    or (M.branch_exists("master") and "master")
    or (M.branch_exists("main") and "main")
    or nil
end

function M.recent_branches()
  local known, out = {}, {}
  for _, b in ipairs(M.locals()) do
    known[b] = b ~= M.state.branch
  end
  for _, l in ipairs((M.query({ "reflog", "show", "--format=%gs", "--date=relative" }))) do
    local name = l:match("^checkout: moving from .* to (.*)$")
    if name and known[name] then
      out[#out + 1] = name
    end
  end
  return M.unique(out)
end

local services = {
  ["github.com"] = {
    pull_request = "https://github.com/${owner}/${repository}/compare/${branch_name}?expand=1",
    commit = "https://github.com/${owner}/${repository}/commit/${oid}",
    tree = "https://${host}/${owner}/${repository}/tree/${branch_name}",
  },
  ["bitbucket.org"] = {
    pull_request = "https://bitbucket.org/${owner}/${repository}/pull-requests/new?source=${branch_name}&t=1",
    commit = "https://bitbucket.org/${owner}/${repository}/commits/${oid}",
    tree = "https://bitbucket.org/${owner}/${repository}/branch/${branch_name}",
  },
  ["gitlab.com"] = {
    pull_request = "https://gitlab.com/${owner}/${repository}/merge_requests/new?merge_request[source_branch]=${branch_name}",
    commit = "https://gitlab.com/${owner}/${repository}/-/commit/${oid}",
    tree = "https://gitlab.com/${owner}/${repository}/-/tree/${branch_name}?ref_type=heads",
  },
  ["azure.com"] = {
    pull_request = "https://dev.azure.com/${owner}/_git/${repository}/pullrequestcreate?sourceRef=${branch_name}&targetRef=${target}",
  },
  ["codeberg.org"] = {
    pull_request = "https://${host}/${owner}/${repository}/compare/${branch_name}",
    commit = "https://${host}/${owner}/${repository}/commit/${oid}",
    tree = "https://${host}/${owner}/${repository}/src/branch/${branch_name}",
  },
}

--- The web page of the upstream remote's "commit", "tree" or "pull_request". ask_target() names
--- azure's target branch.
function M.web_url(kind, values, ask_target)
  local remote = M.upstream_remote()
  local url = remote and M.query1({ "remote", "get-url", remote })
  if not url then
    return
  end
  local rest = url:gsub("^%a+://", ""):gsub("^[^@/]*@", "")
  local host, path = rest:match("^([^:/]+):?%d*[:/](.*)$")
  for service, templates in pairs(services) do
    if url:find(service, 1, true) and templates[kind] and path then
      path = path:gsub("%.git/?$", ""):gsub("/$", "")
      local owner, repository = path:match("^(.*)/([^/]+)$")
      if service == "azure.com" then
        owner = owner:gsub("v3/", ""):gsub("/_git$", "")
        values.target = ask_target()
      end
      values = vim.tbl_extend("keep", values, { host = host, owner = owner, repository = repository })
      return (templates[kind]:gsub("${([%w_]+)}", function(k)
        return values[k] or ""
      end))
    end
  end
end

-- Stashes ------------------------------------------------------------------------------------

local function stashed(ok)
  M.event("Stash", { success = ok })
end

function M.apply_stash(name)
  local ok = M.run({ "stash", "apply", "--index", name }).ok or M.try({ "stash", "apply", name })
  stashed(ok)
  return ok
end

function M.pop_stash(name)
  -- Without the index it may apply too, but then the stash is kept.
  local ok = M.run({ "stash", "apply", "--index", name }).ok
  if ok then
    M.try({ "stash", "drop", name })
  else
    ok = M.try({ "stash", "apply", name })
  end
  stashed(ok)
end

function M.stash(args)
  stashed((M.try(M.merge({ "stash" }, args))))
end

-- State --------------------------------------------------------------------------------------

local unmerged = { DD = true, AU = true, UD = true, UA = true, DU = true, AA = true, UU = true }

function M.is_unmerged(mode)
  return unmerged[mode] == true
end

function M.any_unmerged()
  for _, item in ipairs(M.state and M.state.unstaged or {}) do
    if unmerged[item.mode] then
      return true
    end
  end
  return #M.query({ "ls-files", "--unmerged" }, { visible = true }) > 0
end

--- Parse `git status --porcelain=2 --branch -z`.
local function parse_status(raw, s)
  local entries = vim.split(raw, "\0", { plain = true, trimempty = true })
  local head, i = {}, 1
  s.staged, s.unstaged, s.untracked = {}, {}, {}
  local function add(section, mode, name, original, modes, sub)
    local submodule
    if sub and sub:sub(1, 1) == "S" then
      submodule = sub:sub(2, 2) == "C" and "new commits"
        or sub:sub(3, 3) == "M" and "modified content"
        or sub:sub(4, 4) == "U" and "untracked content"
        or nil
    end
    table.insert(s[section], {
      section = section,
      mode = mode,
      name = name,
      original_name = original,
      path = s.root .. "/" .. name,
      modes = modes,
      submodule = submodule,
    })
  end
  while entries[i] do
    local e = entries[i]
    local kind = e:sub(1, 1)
    if kind == "#" then
      local k, v = e:match("^# branch%.(%S+) (.*)$")
      if k then
        head[k] = v
      end
    elseif kind == "?" then
      add("untracked", "?", e:sub(3))
    elseif kind == "u" then
      local mode, name = e:match("^u (..) %S+ %S+ %S+ %S+ %S+ %S+ %S+ %S+ (.*)$")
      add("unstaged", mode, name)
    elseif kind == "1" or kind == "2" then
      local x, y, sub, mh, mw, hh, name = e:match("^%d (.)(.) (%S+) (%d+) %d+ (%d+) (%x+) %x+ (.*)$")
      local original
      if kind == "2" then
        name = name:match("^%S+ (.*)$")
        i = i + 1
        original = entries[i]
      end
      if x ~= "." then
        add("staged", hh:match("^0+$") and "N" or x, name, original, { mh, mw }, sub)
      end
      if y ~= "." then
        add("unstaged", y, name, original, { mh, mw }, sub)
      end
    end
    i = i + 1
  end
  return head
end

local function read(path)
  local f = io.open(path)
  if f then
    local text = f:read("*a")
    f:close()
    return text
  end
end

local function sequencer_lines(text, state)
  local out = {}
  for line in (text or ""):gmatch("[^\r\n]+") do
    if not line:match("^#") then
      local action, oid = line:match("^(%w+) .-(%x%x%x%x%x%x%x+)")
      if oid then
        table.insert(out, {
          action = action,
          oid = oid,
          subject = (line:match("^%w+ .-%x%x%x%x%x%x%x+ (.*)$") or ""):gsub("^# ", ""),
          state = state,
        })
      end
    end
  end
  return out
end

local function rebase_state(s)
  local dir
  for _, name in ipairs({ "rebase-merge", "rebase-apply" }) do
    if uv.fs_stat(s.gitdir .. "/" .. name .. "/head-name") then
      dir = s.gitdir .. "/" .. name
    end
  end
  if not dir then
    return
  end
  local r = { items = sequencer_lines(read(dir .. "/done"), "done") }
  local head = vim.trim(read(dir .. "/head-name") or "")
  r.head = head:match("^refs/heads/(.*)") or "(detached)"
  r.head_oid = M.oid(head:match("^refs/") and head or "ORIG_HEAD")
  if #r.items > 0 then
    r.items[#r.items].state = "current"
    r.current = #r.items
  end
  vim.list_extend(r.items, sequencer_lines(read(dir .. "/git-rebase-todo"), "pending"))
  local onto = read(dir .. "/onto")
  if onto then
    onto = vim.trim(onto)
    r.onto = M.query1({ "name-rev", "--name-only", "--no-undefined", "--refs=refs/heads/*", "--exclude=*/HEAD", onto }) or onto
    r.onto_is_remote = not M.branch_exists(r.onto)
    table.insert(r.items, { state = "pending", action = "onto", oid = onto, subject = M.message(onto) })
  end
  return r
end

--- A cherry-pick or revert that stopped.
local function sequencer_state(s)
  local kind, head
  for name, k in pairs({ CHERRY_PICK_HEAD = "cherry_pick", REVERT_HEAD = "revert" }) do
    local text = read(s.gitdir .. "/" .. name)
    if text then
      kind, head = k, vim.trim(text)
    end
  end
  local todo = read(s.gitdir .. "/sequencer/todo")
  if not kind and not todo then
    return
  end
  local items = sequencer_lines(todo)
  kind = kind or (items[1] and (items[1].action == "revert" and "revert" or "cherry_pick"))
  if not kind then
    return
  end
  if not todo then
    items = { { action = "join", oid = head, subject = M.message(head) } }
  end
  if s.oid then
    table.insert(items, 1, { action = "onto", oid = s.oid, subject = s.message })
  end
  return { kind = kind, items = items }
end

local function merge_state(s)
  local head = read(s.gitdir .. "/MERGE_HEAD")
  if head then
    head = head:match("%x+")
    return {
      head = head,
      subject = M.message(head),
      branch = (read(s.gitdir .. "/MERGE_MSG") or ""):match("^Merge [%w%-]*%s?branch '([^\r\n]-)'"),
    }
  end
end

local function bisect_state(s)
  local log = read(s.gitdir .. "/BISECT_LOG")
  if not log then
    return
  end
  local b = { items = {}, finished = false }
  for line in log:gmatch("[^\r\n]+") do
    local action, oid, subject = line:match("^# ([^:]+): %[(%x+)%] (.+)")
    if action then
      b.finished = action == "first bad commit"
      table.insert(b.items, { action = action, oid = oid, subject = subject, finished = b.finished })
    end
  end
  local expected = read(s.gitdir .. "/BISECT_EXPECTED_REV")
  b.current = expected and M.log({ "--max-count=1", vim.trim(expected) })[1]
  return b
end

--- Point this module at a repository without reading its status yet.
function M.open(cwd)
  local out, r = M.query({
    "rev-parse", "--path-format=absolute", "--show-toplevel", "--git-dir", "--git-common-dir",
  }, { cwd = cwd })
  if not r.ok or #out < 3 then
    return false
  end
  if not M.state or M.state.gitdir ~= out[2] or M.state.root ~= out[1] then
    M.state = {
      root = out[1], gitdir = out[2], commondir = out[3],
      remotes = {}, staged = {}, unstaged = {}, untracked = {}, stashes = {}, recent = {},
    }
  end
  return true
end

--- Read everything the status buffer shows. Returns the new state, also kept in M.state.
function M.refresh()
  local settings = require("weld.neogit.settings")
  local old = M.state
  local s = { root = old.root, gitdir = old.gitdir, commondir = old.commondir }
  s.remotes = (M.query({ "remote" }))
  old.remotes = s.remotes
  local _, status = M.query({ "status", "--porcelain=2", "--branch", "-z" })
  local head = parse_status(status.raw or "", s)
  s.detached = head.head == "(detached)"
  s.branch = not s.detached and head.head or nil
  s.head = head.head
  s.oid = head.oid ~= "(initial)" and head.oid or nil

  local function describe(ref)
    local c = M.query1({ "log", "-1", "--format=%H%x1f%s", ref, "--" })
    local oid, message = (c or ""):match("^(%x+)\31(.*)$")
    local remote, branch = M.parse_remote_branch(ref)
    return { ref = ref, remote = remote, branch = branch, oid = oid, message = message }
  end
  local function commits(range)
    local list = M.log({ range })
    if settings.get("margin--shortstat", false) then
      M.shortstat(list)
    end
    return list
  end

  local tasks = {
    function()
      s.message = s.oid and M.message("HEAD")
    end,
    function()
      if head.upstream and s.oid then
        s.upstream = describe(head.upstream)
        if s.upstream.oid then
          s.upstream.unmerged = commits("@{upstream}..")
          s.upstream.unpulled = commits("..@{upstream}")
        end
      end
    end,
    function()
      local remote = s.branch and s.oid and M.config("branch." .. s.branch .. ".pushRemote", "local")
      if remote then
        s.push = describe(remote .. "/" .. s.branch)
        s.push.remote, s.push.branch = remote, s.branch
        if s.push.oid then
          s.push.unmerged = commits(s.push.ref .. "..")
          s.push.unpulled = commits(".." .. s.push.ref)
        end
      end
    end,
    function()
      s.stashes = {}
      for _, l in ipairs((M.query({ "stash", "list", "--format=%gd%x1f%H%x1f%cr%x1f%gs" }))) do
        local name, oid, date, message = unpack(vim.split(l, "\31", { plain = true }))
        table.insert(s.stashes, { stash = name, oid = oid, rel_date = date, message = message })
      end
    end,
    function()
      s.recent = {}
      if s.oid then
        local order = settings.get("NeogitMarginPopup---order", "topo")
        local args = { "--max-count=10" }
        if order ~= "" then
          table.insert(args, "--" .. order .. "-order")
        end
        s.recent = M.log(args)
        if settings.get("margin--shortstat", false) then
          M.shortstat(s.recent)
        end
      end
    end,
    function()
      local tag, distance = (M.query1({ "describe", "--long", "--tags", "HEAD" }) or ""):match("^(.-)%-([0-9]+)%-g%x+$")
      if tag then
        s.tag = { name = tag, distance = tonumber(distance), oid = M.oid(tag) }
      end
    end,
    function()
      s.rebase = rebase_state(s)
    end,
    function()
      s.merge = merge_state(s)
    end,
    function()
      s.bisect = bisect_state(s)
    end,
  }
  M.parallel(tasks)
  s.sequencer = sequencer_state(s)
  if M.state.gitdir == s.gitdir and M.state.root == s.root then
    M.state = s
  end
  return s
end

function M.shortstat(commits)
  for _, c in ipairs(commits) do
    c.shortstat = M.query1({ "show", "--format=", "--shortstat", c.oid }, { visible = true }) or ""
  end
end

function M.anything_staged()
  return #M.query({ "diff", "--cached", "--name-only" }) > 0
end

function M.anything_unstaged()
  return #M.query({ "diff", "--name-only" }) > 0
end

return M
