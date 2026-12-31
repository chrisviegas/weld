-- The lists of the git page: what each one reads, the rows it shows, and what the pane shows of a row.
--   rows: segments for weld.git.look, with {id, kind} and what they stand for; without an id the cursor skips them
local M = {}

local git = require("weld.neogit.git")
local look = require("weld.git.look")
local Repo = require("weld.git.repo")
local show = require("weld.git.show")

M.list = { "Changes", "Branches", "Commits", "Stash", "Trees", "PRs" }
local PAGE = 256 -- commits read at a time
local FEW = 200 -- files of an untracked folder that are listed one by one

-- Pieces of rows ---------------------------------------------------------------------------------

--- Time since `time`, as short as it gets.
local function age(time)
  local seconds = math.max(0, os.time() - (tonumber(time) or os.time()))
  for _, unit in ipairs({ { 31536000, " y" }, { 2592000, " mo" }, { 86400, " d" }, { 3600, " h" }, { 60, " min" } }) do
    if seconds >= unit[1] then
      return math.floor(seconds / unit[1]) .. unit[2]
    end
  end
  return "now"
end

local function head(id, text, count, more)
  local row = {
    { text, "NeogitSectionHeader", cut = "tail" }, { count and count ~= 0 and " (" .. count .. ")" or "", "NeogitSectionHeaderCount" },
    id = "#" .. id, kind = "head", head = id,
  }
  return vim.tbl_extend("error", row, more or {})
end

local function note(text, group)
  return { { text, group or "NeogitSubtleText", cut = "tail" } }
end

--- A group of rows under its title, with air above.
local function section(rows, title, list, empty)
  if #rows > 0 then
    rows[#rows + 1] = {}
  end
  rows[#rows + 1] = title
  vim.list_extend(rows, list)
  if #list == 0 and empty then
    rows[#rows + 1] = note(empty)
  end
end

--- item: {name, original_name, mode}; numbers: lines added and removed
local function file_row(id, item, numbers)
  local path = item.name:gsub("/$", "")
  local folder = path ~= item.name
  local icon, icon_hl = "\u{e5ff}", "Directory"
  if not folder then
    icon, icon_hl = require("weld.icons").file(path)
  end
  local dir = vim.fs.dirname(path)
  local mode = git.is_unmerged(item.mode) and "!" or item.mode
  local from = item.original_name and "← " .. item.original_name or dir ~= "." and dir or ""
  if item.submodule then
    from = item.submodule
  end
  local row = {
    { mode .. " ", look.status(mode) }, { icon .. " ", icon_hl }, { vim.fs.basename(path), cut = "tail" },
    id = id, kind = "file", item = item,
  }
  if numbers then
    vim.list_extend(row, {
      { " " .. numbers[1], "NeogitDiffAdditions" }, { ", " }, { tostring(numbers[2]), "NeogitDiffDeletions" },
    })
  end
  return vim.list_extend(row, { { " " }, { from, "NeogitSubtleText", cut = "head" } })
end

local function commit_row(c, unpushed)
  if not c.oid then
    return { { (" "):rep(8) }, { c.graph, "Include" } }
  end
  local row = { { c.abbrev .. " ", "NeogitObjectId" }, { c.graph or "", "Include" }, id = c.oid, kind = "commit", oid = c.oid, commit = c }
  row[#row + 1] = (c.graph or "") ~= "" and { " " } or nil
  if (c.refs or "") ~= "" then
    -- The first name; the diff pane has them all.
    local names = 0
    for _, seg in ipairs(require("weld.neogit.views").ref_segs(c.refs)) do
      if seg[1] == " " then
        names = names + 1
      elseif names == 0 then
        row[#row + 1] = seg
      end
    end
    row[#row + 1] = names > 1 and { " +" .. names - 1, "NeogitSubtleText" } or nil
    row[#row + 1] = { " " }
  end
  row[#row + 1] = c.type and { c.type .. " ", "NeogitSubtleText" } or nil
  row[#row + 1] = { c.subject, cut = "tail" }
  row.right = { unpushed and unpushed[c.oid] and { "↑ ", "NeogitGraphCyan" } or { "" }, { c.rel or age(c.unix_date), "Special" } }
  return row
end

local function unpushed()
  local out, s = {}, git.state
  for _, remote in ipairs({ s.push or s.upstream }) do
    for _, c in ipairs(remote.unmerged or {}) do
      out[c.oid] = true
    end
  end
  return out
end

local function commit_rows(commits)
  local ours = unpushed()
  return vim.tbl_map(function(c)
    return commit_row(c, ours)
  end, commits)
end

-- Reading ----------------------------------------------------------------------------------------

--- {name = {added, removed}} of `git diff --numstat -z`.
local function numstat(args)
  local _, r = git.query(git.merge({ "diff", "--numstat", "-z" }, args))
  local out, fields, i = {}, vim.split(r.raw or "", "\0", { plain = true }), 1
  while fields[i] and fields[i] ~= "" do
    local added, removed, name = fields[i]:match("^(%S+)\t(%S+)\t(.*)$")
    if name == "" then -- a rename: the old and the new name follow
      name, i = fields[i + 2], i + 2
    end
    if name and added ~= "-" then
      out[name] = { added, removed }
    end
    i = i + 1
  end
  return out
end

--- Untracked files, those of small folders too. big: folders that are not worth listing again
local function untracked(big)
  local out, dirs = {}, {}
  for _, item in ipairs(git.state.untracked) do
    if item.name:sub(-1) == "/" and not big[item.name] then
      dirs[#dirs + 1] = item
    else
      out[#out + 1] = item
    end
  end
  for _, item in ipairs(dirs) do
    local names = git.query({ "ls-files", "--others", "--exclude-standard", "--", item.name })
    if #names > FEW or #names == 0 then
      big[item.name] = true
      out[#out + 1] = item
    else
      for _, name in ipairs(names) do
        out[#out + 1] = vim.tbl_extend("force", item, { name = name, path = git.state.root .. "/" .. name })
      end
    end
  end
  return out
end

local function branches()
  local out = { heads = {}, remotes = {}, tags = {} }
  local fields = {
    "%(refname)", "%(objectname)", "%(HEAD)", "%(upstream:short)", "%(upstream:track,nobracket)", "%(creatordate:unix)", "%(worktreepath)",
  }
  local lines = git.query({
    "for-each-ref", "--sort=-creatordate", "--format=" .. table.concat(fields, "%1f"), "refs/heads", "refs/remotes", "refs/tags",
  })
  local known = {}
  for _, line in ipairs(lines) do
    local ref, oid, current, upstream, track, date, tree = unpack(vim.split(line, "\31", { plain = true }))
    local kind, name = ref:match("^refs/(%a+)/(.*)$")
    if kind == "heads" then
      known[upstream], known["origin/" .. name] = true, true
    end
    if not name:match("/HEAD$") then
      table.insert(out[kind], {
        name = name, oid = oid, current = current == "*", date = date, tree = tree ~= "" and tree or nil,
        ahead = track:match("ahead (%d+)"), behind = track:match("behind (%d+)"), gone = track == "gone", upstream = upstream,
      })
    end
  end
  out.remotes = vim.tbl_filter(function(b)
    return not known[b.name]
  end, out.remotes)
  return out
end

--- Worktrees with how many files changed in each; `partial` is called before those are known.
local function trees(partial)
  local out = {}
  for _, line in ipairs((git.query({ "worktree", "list", "--porcelain" }))) do
    local key, value = line:match("^(%S+) ?(.*)$")
    if key == "worktree" then
      out[#out + 1] = { path = value, main = #out == 0 }
    elseif key then
      out[#out][key] = value
    end
  end
  partial(out)
  -- A few at a time: there may be dozens, and each one reads a whole tree.
  local next_one = 0
  local function worker()
    while next_one < #out do
      next_one = next_one + 1
      local tree = out[next_one]
      if vim.uv.fs_stat(tree.path) and not tree.bare then
        local lines, r = git.query({ "status", "--porcelain" }, { cwd = tree.path })
        tree.changes = r.ok and lines or nil
      else
        tree.gone = not tree.bare
      end
    end
  end
  git.parallel({ worker, worker, worker, worker, worker, worker })
  return out
end

local pulls = {} -- by root: {time, items, error}; GitHub is slow to answer

--- `partial` is called with the list; the checks take longer.
local function pull_requests(all, partial)
  local root = git.state.root
  local key = root .. (all and ":all" or "")
  local old = pulls[key]
  if old and os.time() - old.time < 60 then
    return old
  end
  local gh = require("weld.picker.source.gh")
  local new, rollups = { time = os.time(), items = {} }, {}
  local function ask(fields)
    local r = Repo.system({ "gh", "pr", "list", "--limit", "50", "--state", all and "all" or "open", "--json", fields }, { cwd = root })
    return r.code == 0 and vim.json.decode(r.stdout, { luanil = { object = true, array = true } }), r
  end
  git.parallel({
    function()
      local list, r = ask(gh.list_fields.pr)
      if list then
        for _, data in ipairs(list) do
          table.insert(new.items, gh.fill({ type = "pr" }, data))
        end
        partial(new)
      else
        new.error = Repo.lines(r.stderr)[1] or "gh is not installed"
      end
    end,
    function()
      for _, data in ipairs(ask("number,statusCheckRollup") or {}) do
        rollups[data.number] = data.statusCheckRollup
      end
    end,
  })
  for _, item in ipairs(new.items) do
    item.data.statusCheckRollup = item.data.statusCheckRollup or rollups[item.number]
  end
  pulls[key] = not new.error and new or nil
  return new
end

function M.forget_pull_requests()
  pulls = {}
end

-- Rooms ------------------------------------------------------------------------------------------
-- load(page, partial) runs in a task after git.refresh() and returns the data; rows(data, page)

M.rooms = {}

M.rooms.Changes = {
  load = function(page)
    local data = {}
    git.parallel({
      function()
        data.unstaged = numstat({})
      end,
      function()
        data.staged = numstat({ "--cached" })
      end,
      function()
        data.untracked = untracked(page.big)
      end,
    })
    return data
  end,
  rows = function(data)
    local s, rows = git.state, {}
    local state = M.state_text()
    if state then
      rows[1] = {
        { state.title, "NeogitSectionHeader" }, { " " .. state.text, "NeogitBranch", cut = "tail" },
        right = { { "<cr>", "NeogitPopupActionKey" }, { " " .. state.hint } }, id = "#state", kind = "state", popup = state.popup,
      }
    end
    local conflicts, changed, staged = {}, {}, {}
    for _, item in ipairs(s.unstaged) do
      local unmerged = git.is_unmerged(item.mode)
      table.insert(unmerged and conflicts or changed, file_row("c:" .. item.name, item, not unmerged and data.unstaged[item.name] or nil))
    end
    for _, item in ipairs(data.untracked) do
      changed[#changed + 1] = file_row("c:" .. item.name, item)
    end
    for _, item in ipairs(s.staged) do
      staged[#staged + 1] = file_row("s:" .. item.name, item, data.staged[item.name])
    end
    if #conflicts > 0 then
      section(rows, head("conflicts", "Conflicts", #conflicts), conflicts)
    end
    if #changed + #staged + #conflicts == 0 then
      section(rows, head("changes", "Changes"), {}, "Nothing to commit")
    else
      if #changed > 0 or #conflicts == 0 then
        section(rows, head("changes", "Changes", #changed), changed, "Everything is staged")
      end
      section(rows, head("staged", "Staged", #staged), staged, "Nothing yet")
    end
    local remote, listed = s.push or s.upstream, false
    if remote and #(remote.unmerged or {}) > 0 then
      section(rows, head("unpushed", "To push to " .. remote.ref, #remote.unmerged), commit_rows(remote.unmerged))
      listed = true
    end
    if s.upstream and #(s.upstream.unpulled or {}) > 0 then
      section(rows, head("unpulled", "To pull from " .. s.upstream.ref, #s.upstream.unpulled), commit_rows(s.upstream.unpulled))
    end
    if not listed and #s.recent > 0 then
      section(rows, head("recent", "Recent commits"), commit_rows(s.recent))
    end
    return rows
  end,
}

--- What git is in the middle of: {title, text, hint, popup}.
function M.state_text()
  local s = git.state
  if s.rebase then
    local total = 0
    for _, item in ipairs(s.rebase.items) do
      total = total + (item.action ~= "onto" and 1 or 0)
    end
    local text = ("%s onto %s  %d/%d"):format(s.rebase.head, s.rebase.onto or "?", s.rebase.current or 0, total)
    return { title = "Rebasing", text = text, hint = "go on or abort", popup = "rebase" }
  elseif s.merge then
    return { title = "Merging", text = s.merge.branch or s.merge.subject or "", hint = "commit or abort", popup = "merge" }
  elseif s.sequencer then
    local pick = s.sequencer.kind == "cherry_pick"
    local last = s.sequencer.items[#s.sequencer.items]
    return {
      title = pick and "Cherry-picking" or "Reverting", text = last and last.subject or "", hint = "go on or abort", popup = s.sequencer.kind,
    }
  elseif s.bisect then
    local current = s.bisect.current
    return { title = "Bisecting", text = current and current.subject or "", hint = "good or bad", popup = "bisect" }
  end
end

local function branch_row(b, kind, root)
  local elsewhere = b.tree and b.tree ~= root
  local track = (b.ahead and "↑" .. b.ahead or "") .. (b.ahead and b.behind and " " or "") .. (b.behind and "↓" .. b.behind or "")
  local row = {
    { b.name, ({ branch = b.current and "NeogitBranchHead" or "NeogitBranch", remote = "NeogitRemote", tag = "NeogitTagName" })[kind], cut = "tail" },
    { elsewhere and " in " .. vim.fs.basename(b.tree) or b.gone and " gone from the remote" or "", "NeogitSubtleText", cut = "tail" },
    right = { { track ~= "" and track .. "  " or "", "NeogitGraphCyan" }, { age(b.date), "Special" } },
    id = kind .. ":" .. b.name, kind = kind, name = b.name, oid = b.oid, branch = b,
  }
  table.insert(row, 1, { b.current and "@ " or "  ", "NeogitGraphBoldPurple" })
  return row
end

M.rooms.Branches = {
  load = branches,
  rows = function(data)
    local rows, root = {}, git.state.root
    for _, group in ipairs({
      { "heads", "Branches", "branch", "None yet" }, { "remotes", "Only on the remote", "remote" }, { "tags", "Tags", "tag" },
    }) do
      local list = vim.tbl_map(function(b)
        return branch_row(b, group[3], root)
      end, data[group[1]])
      if #list > 0 or group[4] then
        section(rows, head(group[1], group[2], #list), list, group[4])
      end
    end
    return rows
  end,
}

M.rooms.Commits = {
  load = function(page)
    local from = page.log
    page.wanted = page.wanted or PAGE
    local commits
    if from then
      commits = from.fetch(page.wanted)
    else
      commits = git.state.oid and git.log({ "--max-count=" .. page.wanted }) or {}
    end
    local count = #vim.tbl_filter(function(c)
      return c.oid
    end, commits)
    return { commits = commits, more = count >= page.wanted, count = count }
  end,
  --- Read another page of commits.
  extend = function(page)
    page.wanted = page.wanted + PAGE
  end,
  rows = function(data, page)
    local rows = {}
    local title = page.log and page.log.title or "Commits in " .. git.state.head
    section(rows, head("commits", title, data.count .. (data.more and "+" or "")), commit_rows(data.commits), "None yet")
    return rows
  end,
}

M.rooms.Stash = {
  load = function()
    return true
  end,
  rows = function()
    local rows = {}
    section(rows, head("stash", "Stash", #git.state.stashes), vim.tbl_map(function(s)
      local on, text = s.message:match("^[Ww][Ii][Pp] on ([^:]+): (.*)$")
      if not on then
        on, text = s.message:match("^On ([^:]+): (.*)$")
      end
      return {
        { s.stash .. ": ", "NeogitSubtleText" }, { text or s.message, cut = "tail" }, { on and " " .. on or "", "NeogitBranch", cut = "tail" },
        right = { { age(s.date), "Special" } }, id = s.oid, kind = "stash", stash = s.stash, oid = s.oid, text = s.message,
      }
    end, git.state.stashes), "Empty. Z z puts your changes away")
    return rows
  end,
}

M.rooms.Trees = {
  load = function(_, partial)
    return trees(partial)
  end,
  rows = function(data)
    local rows, root = {}, git.state.root
    section(rows, head("trees", "Worktrees", #data), vim.tbl_map(function(t)
      local here = t.path == root
      local branch = t.branch and t.branch:gsub("^refs/heads/", "") or t.HEAD and t.HEAD:sub(1, 7) or ""
      local n = t.changes and #t.changes
      local text = t.gone and "gone" or t.locked and "locked" or n and (n == 0 and "clean" or n == 1 and "1 change" or n .. " changes") or ""
      return {
        { here and "@ " or "  ", "NeogitGraphBoldPurple" }, { vim.fs.basename(t.path), cut = "tail" },
        { " " .. branch, "NeogitBranch", cut = "tail" },
        right = { { text, n and n > 0 and "NeogitChangeModified" or "NeogitSubtleText" } },
        id = t.path, kind = "tree", tree = t, name = branch,
      }
    end, data))
    return rows
  end,
}

local function checks(rollup)
  local bad, running, total = 0, 0, #(rollup or {})
  for _, check in ipairs(rollup or {}) do
    local state = check.conclusion ~= "" and check.conclusion or check.state or check.status
    if vim.tbl_contains({ "FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED" }, state) then
      bad = bad + 1
    elseif not vim.tbl_contains({ "SUCCESS", "NEUTRAL", "SKIPPED" }, state) then
      running = running + 1
    end
  end
  if total == 0 then
    return { "" }
  elseif bad > 0 then
    return { ("✗ %d of %d"):format(bad, total), "DiagnosticError" }
  elseif running > 0 then
    return { "running", "DiagnosticWarn" }
  end
  return { "✓ " .. total, "DiagnosticOk" }
end

M.rooms.PRs = {
  slow = true,
  load = function(page, partial)
    return pull_requests(page.all, partial)
  end,
  rows = function(data, page)
    local rows = {}
    if data.error then
      section(rows, head("prs", "Pull requests"), { note("Could not read them", "DiagnosticError") })
      return rows
    end
    section(rows, head("prs", page.all and "Pull requests, closed too" or "Pull requests", #data.items), vim.tbl_map(function(item)
      local d = item.data
      local review = ({ APPROVED = "approved", CHANGES_REQUESTED = "changes requested" })[d.reviewDecision or ""]
        or (d.isDraft or item.state ~= "open") and item.status
      return {
        { item.hash .. " ", d.isDraft and "NeogitSubtleText" or "NeogitRemote" }, { item.title, cut = "tail" },
        { " " .. d.author.login, "NeogitGraphAuthor", cut = "tail" },
        right = { { review and review .. "  " or "", "NeogitSubtleText" }, checks(d.statusCheckRollup) },
        id = item.hash, kind = "pr", pr = item, name = d.headRefName,
      }
    end, data.items), "None open")
    return rows
  end,
}

--- What stands over every list: the branch, and where it goes.
function M.header()
  local s = git.state
  if not s.head then
    return {} -- not read yet
  end
  local function line(label, hl, ref, oid, message)
    return {
      { ("%-10s"):format(label .. ":"), "NeogitStatusHEAD" }, { (oid or "0000000"):sub(1, 7) .. " ", "NeogitObjectId" }, { ref .. " ", hl },
      { message or "(no commits)", cut = "tail" },
    }
  end
  local rows = { line("Head", "NeogitBranch", s.head, s.oid, s.message) }
  for _, r in ipairs({ { "Merge", s.upstream }, { "Push", s.push } }) do
    if r[2] and r[2].ref and not s.detached then
      rows[#rows + 1] = line(r[1], "NeogitRemote", r[2].ref, r[2].oid, r[2].message)
    end
  end
  rows[#rows + 1] = {}
  return rows
end

-- What the pane shows ----------------------------------------------------------------------------
-- docs[kind](row, emit, page) runs in a task and may call emit(doc) more than once

local docs = {}

local cached, order = {}, {} -- documents of commits: they never change

local function keep(id, doc)
  cached[id] = doc
  order[#order + 1] = id
  if #order > 60 then
    cached[table.remove(order, 1)] = nil
  end
  return doc
end

--- The files of a commit or a stash, as a document.
function M.commit_doc(row)
  if cached[row.oid] then
    return cached[row.oid]
  end
  local c, patch = row.commit, nil
  if row.kind == "stash" then
    patch = git.query({ "stash", "show", "--patch", "--include-untracked", "--no-ext-diff", row.oid })
    return keep(row.oid, { id = row.oid, title = row.text, files = show.files(patch), empty = "It has no changes" })
  end
  patch = git.query({ "show", "--no-ext-diff", "--diff-merges=first-parent", "--format=", row.oid })
  c = c.body and c or git.log({ "--max-count=1", row.oid })[1] or c -- entries of the reflog have no more than a subject
  local lines = {}
  if (c.refs or "") ~= "" then
    lines[1] = require("weld.neogit.views").ref_segs(c.refs)
  end
  if c.author_name then
    lines[#lines + 1] = { { "Author:     ", "NeogitSubtleText" }, { ("%s <%s>"):format(c.author_name, c.author_email or "") } }
  end
  vim.list_extend(lines, {
    { { "Date:       ", "NeogitSubtleText" }, { c.author_date or c.rel or age(c.unix_date) } },
    {},
    { { c.subject, "NeogitCommitViewDescription" } },
  })
  local message -- folded until asked for
  if (c.body or "") ~= "" then
    message = {}
    for _, line in ipairs(vim.split(c.body, "\n", { plain = true })) do
      message[#message + 1] = { { line, "NeogitCommitViewDescription" } }
    end
  end
  return keep(row.oid, { id = row.oid, title = "Commit " .. row.oid, title_hl = "NeogitCommitViewHeader", lines = lines, message = message, files = show.files(patch) })
end

function docs.commit(row, emit)
  emit(M.commit_doc(row))
end
docs.stash = docs.commit

local STAGED = { unstaged = "not staged", untracked = "new file", staged = "staged" }

function docs.file(row, emit)
  local item = row.item
  if item.diff then -- of a commit
    return emit({ id = row.id, title = item.name, files = { { diff = item.diff } }, single = true })
  end
  if item.name:sub(-1) == "/" then
    local names = git.query({ "ls-files", "--others", "--exclude-standard", "--", item.name })
    local lines = vim.tbl_map(function(name)
      return { { name } }
    end, vim.list_slice(names, 1, 500))
    return emit({ id = row.id, title = item.name, note = #names .. " new files", lines = lines })
  end
  local diff = git.item_diff(item.section, item)
  emit({
    id = row.id, title = item.name, files = { { diff = diff, section = item.section, item = item } }, single = true,
    note = git.is_unmerged(item.mode) and "conflict" or STAGED[item.section], empty = item.submodule or "Empty file",
  })
end

--- Everything in a section, one file after the other.
function docs.head(row, emit, page)
  local rows, files = page:section(row), {}
  if row.head == "prs" and page.data.PRs.error then
    return emit({ id = "#error", title = "GitHub", empty = (page.data.PRs.error:gsub(("."):rep(50) .. "%S*() +", "%0\n")) })
  elseif not (rows[1] and rows[1].kind == "file") then
    return emit({ id = row.id, title = row[1][1], empty = "" })
  elseif rows[1].item.diff then
    return docs.commit(page.drill, emit)
  end
  -- shortcut: the first files only; read them as the pane gets there when that is not enough.
  local some = vim.list_slice(rows, 1, 40)
  git.parallel(vim.tbl_map(function(r)
    return function()
      if r.item.name:sub(-1) ~= "/" then
        files[r.id] = { diff = git.item_diff(r.item.section, r.item), section = r.item.section, item = r.item }
      end
    end
  end, some))
  local list = {}
  for _, r in ipairs(some) do
    list[#list + 1] = files[r.id]
  end
  emit({ id = row.id, title = row[1][1], note = #rows > #some and ("the first %d of %d files"):format(#some, #rows) or nil, files = list })
end

function docs.state(_, emit)
  local s = git.state
  local items = s.rebase and s.rebase.items or s.sequencer and s.sequencer.items or s.bisect and s.bisect.items or {}
  local lines = {}
  for _, item in ipairs(items) do
    local current = item.state == "current"
    lines[#lines + 1] = {
      { current and "> " or "  " }, { ("%-6s "):format(item.action), item.state == "done" and "NeogitRebaseDone" or "NeogitGraphOrange" },
      { (item.oid or ""):sub(1, 7) .. " ", "NeogitObjectId" }, { item.subject or "", item.state == "done" and "NeogitRebaseDone" or nil },
    }
  end
  if s.merge then
    lines = { { { s.merge.head:sub(1, 7) .. " ", "NeogitObjectId" }, { s.merge.subject or "" } } }
  end
  emit({ id = "#state", title = M.state_text().title, lines = lines })
end

local function log_lines(rev, cwd)
  local lines = git.query({ "log", "--max-count=100", "--format=%h%x1f%s%x1f%ct%x1f%an", rev, "--" }, { cwd = cwd })
  return vim.tbl_map(function(line)
    local short, subject, date, author = unpack(vim.split(line, "\31", { plain = true }))
    return { { short .. " ", "NeogitObjectId" }, { subject }, { " " .. author, "NeogitGraphAuthor" }, { " " .. age(date), "Special" } }
  end, lines)
end

function docs.branch(row, emit)
  local b = row.branch
  local about = b.upstream ~= "" and b.upstream ~= nil and b.upstream or nil
  emit({ id = row.id, title = row.name, note = about, lines = log_lines(row.oid) })
end
docs.remote, docs.tag = docs.branch, docs.branch

function docs.tree(row, emit)
  local t = row.tree
  if t.gone or t.bare then
    return emit({ id = row.id, title = t.path, empty = t.bare and "Bare repository" or "Its folder is gone. x forgets it" })
  end
  local lines = vim.tbl_map(function(line)
    local mode = vim.trim(line:sub(1, 2)):sub(1, 1)
    return { { mode .. " ", look.status(mode) }, { line:sub(4) } }
  end, vim.list_slice(t.changes or {}, 1, 200))
  if #lines > 0 then
    lines[#lines + 1] = {}
  end
  emit({ id = row.id, title = vim.fn.fnamemodify(t.path, ":~"), note = row.name, lines = vim.list_extend(lines, log_lines("HEAD", t.path)) })
end

function docs.pr(row, emit)
  local gh, item = require("weld.picker.source.gh"), row.pr
  local function doc()
    local lines = vim.list_slice(gh.lines(item), 3) -- its title is above already
    return { id = row.id, title = item.hash .. " " .. item.title, lines = lines, files = item.files }
  end
  emit(doc())
  gh.load(item, function()
    emit(doc())
  end)
  if not item.files then
    local r = Repo.system({ "gh", "pr", "diff", tostring(item.number), "--repo", item.repo }, { cwd = git.state.root })
    item.files = r.code == 0 and show.files(Repo.lines(r.stdout)) or {}
    emit(doc())
  end
end

function M.preview(row, emit, page)
  docs[row.kind](row, emit, page)
end

--- The files of a commit or a stash as rows, under its title.
function M.drill(row)
  local rows, files = {}, {}
  for i, file in ipairs(M.commit_doc(row).files) do
    local diff = file.diff
    local mode = ({ ["new file"] = "A", ["deleted file"] = "D", renamed = "R", copied = "C" })[diff.kind] or "M"
    local old, new = diff.file:match("^(.-) %-> (.*)$")
    local item = { name = new or diff.file, original_name = old, mode = mode, diff = diff }
    files[i] = file_row(row.oid .. ":" .. item.name, item, { show.counts(diff) })
  end
  section(rows, head("files", row.commit and row.commit.subject or row.text, #files), files, "It has no changes")
  return rows
end

return M
