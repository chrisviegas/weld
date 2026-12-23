-- Derived from neogit (MIT, NeogitOrg)
-- Commit, log, reflog, refs and stash views, the commit chooser and the command history.
local M = {}

local api = vim.api
local ask = require("weld.neogit.ask")
local git = require("weld.neogit.git")
local ui = require("weld.neogit.ui")
local Repo = require("weld.git.repo")
local async = Repo.async

-- Popups -------------------------------------------------------------------------------------

M.popup_keys = {
  A = "cherry_pick", b = "branch", B = "bisect", c = "commit", d = "diff", f = "fetch", i = "ignore", l = "log",
  L = "margin", m = "merge", M = "remote", p = "pull", P = "push", r = "rebase", t = "tag", v = "revert", w = "worktree",
  X = "reset", Z = "stash",
}

--- Open a popup by name.
function M.popup(name, env)
  async(function()
    require("weld.neogit.popups." .. name)(env or {})
  end)
end

--- Popup keys for views that list commits.
local function commit_popups(section)
  local maps = {}
  for key, name in pairs(M.popup_keys) do
    if not vim.tbl_contains({ "ignore", "log", "margin", "stash", "worktree" }, name) then
      maps[key] = function(view)
        local commits = view:commits()
        local env = { commits = commits, commit = view:get("oid") }
        if name == "diff" then
          env = { section = section, item = commits[1] }
          if #commits > 1 then
            env.item = section == "log" and git.merge({ commits[1] .. "~1" }, commits) or commits
          end
        end
        M.popup(name, env)
      end
    end
  end
  return maps
end

-- Shared pieces ------------------------------------------------------------------------------

local signature_hl = {
  G = "NeogitSignatureGood", B = "NeogitSignatureBad", U = "NeogitSignatureGoodUnknown", X = "NeogitSignatureGoodExpired",
  Y = "NeogitSignatureGoodExpiredKey", R = "NeogitSignatureGoodRevokedKey", E = "NeogitSignatureMissing", N = "NeogitSignatureNone",
}

--- Branch and tag names in front of a commit's subject: only local, then also remote, then tags.
function M.ref_segs(refs)
  local info = git.decorations(refs)
  local segs, last = {}, {}
  local function hl(name)
    return info.head == name and "NeogitBranchHead" or "NeogitBranch"
  end
  for _, name in ipairs(info.names) do
    if name:match("^refs/") then
      vim.list_extend(last, { { name, "NeogitGraphGray" }, { " " } })
    elseif not info.remotes[name] then
      vim.list_extend(segs, { { name, hl(name) }, { " " } })
    end
  end
  for _, name in ipairs(info.names) do
    local remotes = info.remotes[name]
    if remotes then
      local prefix = #remotes == 1 and remotes[1] or "{" .. table.concat(remotes, ",") .. "}"
      vim.list_extend(segs, {
        { prefix .. "/", "NeogitRemote" }, { name, info.locals[name] and hl(name) or "NeogitRemote" }, { " " },
      })
    end
  end
  for _, tag in ipairs(info.tags) do
    vim.list_extend(segs, { { tag, "NeogitTagName" }, { " " } })
  end
  return git.merge(segs, last)
end

--- "2 years, 3 months" → "2y 3 months"; one digit is padded.
function M.date(rel_date)
  if rel_date:match(" years?,") then
    return rel_date:gsub(" years?,", "y") .. " "
  end
  return (rel_date:match("^%d ") and " " or "") .. rel_date
end

function M.pad(s, width)
  return s .. (" "):rep(width - vim.fn.strdisplaywidth(s))
end

--- Cut or pad to exactly width cells, keeping a space at the end.
function M.clamp(s, width)
  if vim.fn.strdisplaywidth(s) > width - 1 then
    s = vim.fn.strcharpart(s, 0, width - 1)
  end
  return M.pad(s, width)
end

--- A commit of a log. o: graph, decorate, details
local function commit_node(c, o)
  local graph = o.graph and { { c.graph or "", "WeldMuted" } } or {}
  local date = M.date(c.rel_date)
  local lines = {
    ui.line(
      git.merge(
        { { c.abbrev, signature_hl[c.signature] or "NeogitObjectId" }, { " " } },
        graph,
        { { " " } },
        o.decorate and c.refs ~= "" and M.ref_segs(c.refs) or nil,
        { { c.subject } }
      ),
      {
        virt = {
          { " " }, { M.clamp(c.author_name, 30 - math.max(10, #date)), "WeldMuted" }, { M.pad(date, 10), "NeogitSubtleText" }, { "  " },
        },
      }
    ),
  }
  if not o.details then
    return ui.block(lines, { oid = c.oid })
  end
  local trunk = o.graph and { { ((c.graph or ""):gsub("•", "")), "WeldMuted" } } or {}
  local function detail(...)
    lines[#lines + 1] = ui.line(git.merge({ { (" "):rep(#c.abbrev + 1) } }, trunk, { ... }))
  end
  detail({ " " }, { "Author:     ", "NeogitSubtleText" }, { c.author_name }, { " <" .. c.author_email .. ">" })
  detail({ " " }, { "AuthorDate: ", "NeogitSubtleText" }, { c.author_date })
  detail({ " " }, { "Commit:     ", "NeogitSubtleText" }, { c.committer_name .. " <" .. c.committer_email .. ">" })
  detail({ " " }, { "CommitDate: ", "NeogitSubtleText" }, { c.committer_date })
  detail()
  detail({ " " }, { c.subject, "NeogitCommitViewDescription" })
  local body = vim.split(c.body, "\n", { plain = true })
  if #body > 1 then
    detail()
  end
  for _, l in ipairs(body) do
    detail({ " " }, { l, "NeogitCommitViewDescription" })
  end
  if #body > 2 then
    detail()
  end
  return ui.block(lines, { oid = c.oid, fold = "Commit", folded = true, key = c.oid })
end

local function commit_nodes(commits, o)
  local width = commits[1] and #(commits[1].abbrev or "") + 1 or 0
  return vim.tbl_map(function(c)
    return c.oid and commit_node(c, o) or ui.line({ { (" "):rep(width) }, { c.graph, "WeldMuted" } })
  end, commits)
end

--- Lines about a commit, as in "git show --format=fuller".
function M.person_lines(c)
  local function line(label, text)
    return ui.line({ { label, "NeogitSubtleText" }, { text } })
  end
  return {
    line("Author:     ", c.author_name .. " <" .. c.author_email .. ">"),
    line("AuthorDate: ", c.author_local_date),
    line("Committer:  ", c.committer_name .. " <" .. c.committer_email .. ">"),
    line("CommitDate: ", c.committer_local_date),
  }
end

local function yank(view)
  local value = view:get("oid")
  if value then
    vim.fn.setreg("+", value)
  end
  vim.cmd.echo(value and ("%q"):format(value) or "''")
end
M.yank = yank

function M.browse(oid)
  async(function()
    local url = git.web_url("commit", { oid = oid })
    if url then
      git.info(("Opening %q in your browser."):format(url))
      vim.ui.open(url)
    else
      git.warn("Couldn't determine commit URL to open")
    end
  end)
end

--- Close what is on top of a view first: a commit, the history, and then the view.
function M.close_topmost(view)
  local top = ui.find("NeogitCommitView") or ui.find("NeogitGitCommandHistory") or view
  top:close()
end

--- Keys shared by the views that list commits.
local function list_maps(section, files)
  local function on_commit(fn)
    return function(view)
      local oid = view:get("oid")
      if oid then
        fn(oid, view)
      end
    end
  end
  local function peek(motion)
    return function(view)
      vim.cmd("normal! " .. motion)
      local oid = view:get("oid")
      if oid then
        M.show_commit(oid, files)
      end
    end
  end
  local maps = {
    n = vim.tbl_extend("force", commit_popups(section), {
      o = on_commit(M.browse),
      Y = yank,
      q = M.close_topmost,
      ["<esc>"] = M.close_topmost,
      ["<cr>"] = on_commit(function(oid)
        M.commit(oid, nil, files)
      end),
      ["<s-cr>"] = on_commit(function(oid, view)
        M.commit(oid, nil, files, view)
      end),
      ["]c"] = on_commit(function(oid)
        M.scroll_commit(oid, 1, files)
      end),
      ["[c"] = on_commit(function(oid)
        M.scroll_commit(oid, -1, files)
      end),
      ["<c-k>"] = peek("k"),
      ["<c-j>"] = peek("j"),
    }),
    v = commit_popups(section),
  }
  return maps
end

-- Commit view --------------------------------------------------------------------------------

local function commit_view_nodes(info, files)
  local shown, diffs = info.files, info.diffs
  if files and #files > 0 then
    shown = vim.tbl_filter(function(f)
      return vim.tbl_contains(files, vim.trim(f.path))
    end, shown)
    diffs = vim.tbl_filter(function(d)
      return vim.tbl_contains(files, d.file)
    end, diffs)
  end
  local function lines(list, hl)
    return vim.tbl_map(function(l)
      return ui.line({ { l, hl } })
    end, list)
  end
  return git.merge(
    { ui.line({ { "Commit ", "NeogitCommitViewHeader" }, { info.arg, "NeogitObjectId" } }) },
    info.arg ~= info.oid and { ui.line({ { info.arg .. " " }, { info.oid, "NeogitObjectId" } }) } or { ui.blank() },
    M.person_lines(info),
    { ui.blank() },
    lines({ info.description[1] }, "NeogitCommitViewHeader"),
    lines(vim.list_slice(info.description, 2), "NeogitCommitViewDescription"),
    { ui.blank() },
    lines(info.signature or {}),
    { ui.blank() },
    { ui.line({ { info.summary } }) },
    ui.overview(shown),
    { ui.blank() },
    vim.tbl_map(ui.diff_node, diffs)
  )
end

--- Go to what the cursor is on: a file of the overview, or the line of a diff in that commit
--- (or its parent, for deleted lines) or, with worktree, in the working tree.
local function visit(view, worktree)
  local info = view.info
  local lnum = vim.fn.line(".")
  local file = view:get("file")
  if file and not worktree then
    for _, node in ipairs(view.lines) do
      local diff = node.parent and node.parent.diff
      if diff and node.line_hl == "NeogitDiffHeader" and diff.file:gsub(" %-> ", " => ") == file then
        vim.cmd("normal! m'")
        api.nvim_win_set_cursor(0, { node.first, 0 })
        return
      end
    end
    return
  end
  local hunk, node = view:get("hunk")
  if not hunk or lnum == node.first then
    return
  end
  local old, new = hunk.index_from - 1, hunk.disk_from - 1
  for i = 1, lnum - node.first do
    local op = (hunk.lines[i] or ""):sub(1, 1)
    old, new = old + ((op == "-" or op == " ") and 1 or 0), new + ((op == "+" or op == " ") and 1 or 0)
  end
  old, new = math.max(1, old), math.max(1, new)
  local deleted = vim.startswith(hunk.lines[lnum - node.first] or "", "-")
  if worktree then
    M.open_file(hunk.file, new)
    return
  end
  async(function()
    local rev = deleted and git.oid(info.oid .. "^") or info.oid
    local path = deleted and node.parent.diff.file:match("^(.-) %-> ") or hunk.file
    local lines, r = git.query({ "show", rev .. ":" .. path })
    if not r.ok then
      git.error(("Unable to read %s at %s"):format(path, rev))
      return
    end
    local win, cursor = api.nvim_get_current_win(), api.nvim_win_get_cursor(0)
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    api.nvim_buf_set_name(buf, ("neogit://%s/%s"):format(rev, path))
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable, vim.bo[buf].readonly = false, true
    vim.keymap.set("n", "q", function()
      vim.cmd.enew()
      vim.bo.bufhidden = "wipe"
      M.commit(info.arg, "replace", nil, nil, cursor)
    end, { buffer = buf, nowait = true, silent = true })
    api.nvim_win_set_buf(win, buf)
    vim.bo[buf].filetype = vim.filetype.match({ filename = path, buf = buf }) or ""
    pcall(api.nvim_win_set_cursor, win, { deleted and old or new, 0 })
    vim.cmd("normal! zz")
  end)
end

--- Edit a file of the working tree in a window with a normal file, or in a new tab.
function M.open_file(path, line)
  local file = vim.fs.joinpath(git.state.root, path)
  if not vim.uv.fs_stat(file) then
    git.warn("Path " .. file .. " not found in current HEAD")
    return
  end
  local here, target = api.nvim_get_current_tabpage(), nil
  for _, win in ipairs(api.nvim_list_wins()) do
    local buf = api.nvim_win_get_buf(win)
    if api.nvim_win_get_config(win).relative == "" and vim.bo[buf].buflisted and vim.bo[buf].buftype == "" then
      if not target or api.nvim_win_get_tabpage(win) == here then
        target = win
      end
    end
  end
  if target then
    api.nvim_set_current_win(target)
  else
    vim.cmd.tabnew()
  end
  vim.cmd(("silent! edit %s | %d | redraw! | normal! zz"):format(vim.fn.fnameescape(file), line))
end

local function reverse(view)
  local hunk = view:get("hunk")
  local diff = view:get("diff")
  local hunks, message = {}, nil
  if hunk then
    hunks, message = { hunk }, "Reverse hunk?"
  elseif diff then
    hunks, message = diff.hunks, ("Reverse %q?"):format(diff.file)
  else
    message = ("Reverse all changes from %s?"):format(view.info.oid:sub(1, 8))
    for _, d in ipairs(view.info.diffs) do
      vim.list_extend(hunks, d.hunks)
    end
  end
  if #hunks > 0 and ask.permit(message) then
    async(function()
      for _, h in ipairs(hunks) do
        git.apply(git.patch(h, { reverse = true }), { "--reverse" })
      end
      require("weld.neogit.status").refresh()
      vim.cmd("silent! checktime")
    end)
  end
end

local function yank_popup(view)
  local info = view.info
  local hunk = view:get("hunk")
  async(function()
    local all = {}
    for _, d in ipairs(info.diffs) do
      vim.list_extend(all, d.lines)
    end
    M.popup("yank", {
      hash = info.oid,
      subject = info.description[1],
      message = table.concat(info.description, "\n"),
      body = table.concat(info.description, "\n", 2),
      url = git.web_url("commit", { oid = info.oid }),
      diff = table.concat(hunk and git.merge({ hunk.line }, hunk.lines) or all, "\n"),
      author = ("%s <%s>"):format(info.author_name, info.author_email),
      tags = table.concat(git.query({ "tag", "--points-at", info.oid }), ", "),
    })
  end)
end

local function commit_view_maps()
  local V = ui.View
  local maps = {
    o = function(view)
      M.browse(view.info.oid)
    end,
    a = function(view)
      visit(view, true)
    end,
    ["<cr>"] = visit,
    ["{"] = V.previous_header,
    ["}"] = V.next_header,
    ["<tab>"] = V.toggle,
    za = V.toggle,
    ["-"] = reverse,
    Y = yank_popup,
    q = V.close,
    ["<esc>"] = V.close,
  }
  for key, name in pairs(M.popup_keys) do
    if name ~= "margin" then
      maps[key] = function(view)
        local oid = view.info.oid
        local env = { commits = { oid }, commit = oid }
        if name == "diff" then
          env = { section = "log", item = oid }
        elseif name == "revert" then
          env.hunk = view:get("hunk")
        elseif name == "ignore" then
          local hunk = view:get("hunk")
          env = { paths = { hunk and hunk.file } }
        end
        M.popup(name, env)
      end
    end
  end
  return maps
end

--- Show a commit. keep: the view that keeps the cursor. cursor: where to put it.
function M.commit(rev, kind, files, keep, cursor)
  async(function()
    local info = git.commit(rev)
    if not info then
      git.warn(("No commit %q"):format(rev))
      return
    end
    local view = ui.open({
      name = "NeogitCommitView",
      kind = kind or "vsplit",
      context = true,
      maps = { n = commit_view_maps() },
      render = function(view)
        view.info = view.info or info
        return commit_view_nodes(view.info, files)
      end,
      autocmds = {
        WinLeave = function()
          local view = ui.find("NeogitCommitView")
          if view and view.kind == "floating" then
            vim.schedule(function()
              view:close()
            end)
          end
        end,
      },
      on_close = function()
        ui.mark_active(nil)
      end,
    })
    if cursor then
      pcall(api.nvim_win_set_cursor, view.win, cursor)
    end
    ui.mark_active(info.oid)
    if keep then
      keep:focus()
    end
  end)
end

--- Show another commit in the open commit view, or open one beside the current window.
function M.show_commit(rev, files)
  local view = ui.find("NeogitCommitView")
  if not view then
    return M.commit(rev, nil, files)
  end
  view.wanted = rev
  async(function()
    local info = git.commit(rev)
    if info and view:valid() and view.wanted == rev then
      view.info, view.root = info, nil
      view:render(commit_view_nodes(info, files))
      api.nvim_win_call(view.win, function()
        vim.cmd("normal! gg")
      end)
      ui.mark_active(info.oid)
    end
  end)
end

--- Scroll the commit view half a page when it shows that commit, or else show it.
function M.scroll_commit(rev, direction, files)
  local view = ui.find("NeogitCommitView")
  if view and view.info.arg == rev then
    api.nvim_win_call(view.win, function()
      vim.cmd("normal! " .. vim.keycode(direction > 0 and "<c-d>" or "<c-u>"))
    end)
    return
  end
  if view then
    view:close()
  end
  local win = api.nvim_get_current_win()
  M.commit(rev, nil, files, {
    focus = function()
      if api.nvim_win_is_valid(win) then
        api.nvim_set_current_win(win)
      end
    end,
  })
end

-- Log ----------------------------------------------------------------------------------------

--- fetch(shown) returns the commits: a first page, or that many more. o: header, files, graph, decorate
function M.log(fetch, o)
  async(function()
    local commits = fetch()
    local function nodes()
      return git.merge(
        commit_nodes(commits, { graph = o.graph, decorate = o.decorate, details = true }),
        { ui.line({ { "+", "WeldMuted" }, { " more history", "WeldFaint" } }) }
      )
    end
    local maps = list_maps("log", o.files)
    -- Rows that only draw the graph start with a space: walk over them.
    local function walk(motion, stop)
      return function()
        vim.cmd("normal! " .. (vim.v.count > 0 and vim.v.count or "") .. motion)
        while api.nvim_get_current_line():sub(1, 1) == " " and vim.fn.line(".") ~= vim.fn.line(stop) do
          vim.cmd("normal! " .. motion)
        end
      end
    end
    -- Open the next commit, or show it in the commit view when there is one.
    local function peek(motion, last)
      return function(view)
        pcall(vim.cmd, "normal! zc")
        repeat
          local before = vim.fn.line(".")
          vim.cmd("normal! " .. motion)
        until vim.fn.foldlevel(".") > 0 or vim.fn.line(".") == before or vim.fn.line(".") == last()
        if ui.find("NeogitCommitView") then
          local oid = view:get("oid")
          if oid then
            M.show_commit(oid, o.files)
          end
        else
          pcall(vim.cmd, "normal! zo")
          vim.cmd("normal! zz")
        end
      end
    end
    maps.n.j, maps.n.k = walk("j", "$"), walk("k", "1")
    maps.n["<c-j>"] = peek("j", function()
      return vim.fn.line("$")
    end)
    maps.n["<c-k>"] = peek("k", function()
      return 1
    end)
    maps.n["<tab>"] = ui.View.toggle
    maps.n["+"] = function(view)
      if view.loading then
        return
      end
      view.loading = true
      async(function()
        local shown = 0
        for _, c in ipairs(commits) do
          shown = shown + (c.oid and 1 or 0)
        end
        commits = fetch(shown)
        view.loading = false
        view:render()
      end)
    end
    ui.open({ name = "NeogitLogView", kind = "tab", header = o.header, active = true, maps = maps, render = nodes })
  end)
end

local function reflog_hl(type)
  return (type == "commit" or type == "merge") and "String"
    or type == "reset" and "Error"
    or (type == "checkout" or type == "branch") and "Special"
    or (type == "cherry-pick" or type == "revert") and "Boolean"
    or (type:match("^rebase") or type == "amend") and "Keyword"
    or "Operator"
end

function M.reflog(ref, args)
  async(function()
    local entries = git.reflog(ref, args)
    local width = #tostring(#entries) + 1
    ui.open({
      name = "NeogitReflogView",
      kind = "tab",
      header = "Reflog for " .. ref,
      context = true,
      active = true,
      maps = list_maps("log"),
      render = function()
        return vim.tbl_map(function(e)
          local number, unit = unpack(vim.split(e.rel_date, " "))
          return ui.line({
            { e.oid:sub(1, 7), "NeogitObjectId" },
            { " " .. M.pad(tostring(e.index), width) },
            { M.pad(e.type, 16), reflog_hl(e.type) },
            { e.subject },
          }, { oid = e.oid, context = true, virt = { { " " }, { number .. (unit or ""):sub(1, 1), "NeogitSubtleText" }, { "  " } } })
        end, entries)
      end,
    })
  end)
end

-- Refs ---------------------------------------------------------------------------------------

local ref_hl = { branch = "NeogitBranch", remote = "NeogitRemote", tag = "NeogitTagName" }
local track_hl = {
  ["<>"] = "NeogitGraphYellow", ["="] = "NeogitGraphGreen", ["<"] = "NeogitGraphPurple", [">"] = "NeogitGraphCyan",
  [""] = "NeogitGraphRed",
}

local function load_cherries(node, view)
  node.on_open = nil
  async(function()
    local short = node.oid:sub(1, 7)
    api.nvim_echo({ { "Getting cherries for " .. short } }, false, {})
    local cherries = git.cherries("HEAD", node.oid)
    if not view:valid() then
      return
    end
    if #cherries == 0 then
      node.on_open = load_cherries
      api.nvim_echo({ { "No cherries found for " .. short } }, false, {})
      return
    end
    for _, c in ipairs(cherries) do
      table.insert(node.children, ui.line({
        { "  " }, { c.status, c.status == "+" and "NeogitGraphCyan" or "NeogitGraphPurple" }, { " " },
        { c.oid:sub(1, 7), "NeogitObjectId" }, { " " }, { c.subject, "NeogitGraphWhite" },
      }, { oid = c.oid }))
    end
    table.insert(node.children, ui.line({ { "  " } }))
    node.folded = false
    view:draw()
    api.nvim_echo({ { ("Got %d cherries for %s"):format(#cherries, short) } }, false, {})
  end)
end

local function ref_section(refs, heading)
  local children = { ui.line(git.merge(heading, { { "  " .. #refs, "NeogitSectionHeaderCount" } })) }
  for _, r in ipairs(refs) do
    local name = vim.fn.strdisplaywidth(r.name) > 34 and vim.trim(r.name:sub(1, 31)) .. "..." or r.name
    table.insert(children, ui.block({
      ui.line({
        { r.head and "@ " or "  ", "NeogitGraphBoldPurple" },
        { name, ref_hl[r.type] },
        { (" "):rep(35 - #name) },
        r.upstream ~= "" and { r.upstream .. " ", track_hl[r.track] } or { "" },
        { r.subject },
      }),
    }, { oid = r.oid, ref = r, fold = "Ref", on_open = load_cherries }))
  end
  table.insert(children, ui.blank())
  return ui.block(children, { fold = "Section" })
end

local function refs_nodes()
  local refs = git.all_refs()
  local nodes = { ref_section(refs.branches, { { "Branches", "NeogitSectionHeader" } }) }
  local names = vim.tbl_keys(refs.remotes)
  table.sort(names)
  local width = 0
  for _, name in ipairs(names) do
    width = math.max(width, #name)
  end
  for _, name in ipairs(names) do
    local url = git.config("remote." .. name .. ".url", "local") or ""
    table.insert(nodes, ref_section(refs.remotes[name], {
      { "Remote ", "NeogitSectionHeader" }, { M.pad(name, width), "NeogitRemote" }, { "  " .. url, "NeogitSubtleText" },
    }))
  end
  table.insert(nodes, ref_section(refs.tags, { { "Tags", "NeogitSectionHeader" } }))
  return nodes
end

--- Redraw the refs view after something changed.
function M.refresh_refs()
  local view = ui.find("NeogitRefsView")
  if view then
    view:render(refs_nodes())
    git.event("RefsRefreshed")
  end
end

function M.refs()
  async(function()
    local nodes = refs_nodes()
    local maps = list_maps("log")
    local function delete(view)
      local refs = view:selected("ref")
      local message = #refs == 1 and ("Delete branch: '%s'?"):format(refs[1].full) or ("Delete %s branch(es)?"):format(#refs)
      if #refs > 0 and ask.permit(message) then
        async(function()
          for _, r in ipairs(refs) do
            if r.remote then
              git.try({ "push", r.remote, "--delete", r.name }, { pty = true, silent = true })
            else
              M.delete_branch(r.full)
            end
          end
          M.refresh_refs()
        end)
      end
    end
    maps.n.x, maps.v.x = delete, delete
    maps.n.b = function(view)
      local ref = view:get("ref")
      M.popup("branch", { ref = ref and ref.full, commits = view:commits(), suggested = ref and ref.name })
    end
    local function walk(motion)
      return function()
        vim.cmd("normal! " .. (vim.v.count > 0 and vim.v.count or "") .. motion)
        if api.nvim_get_current_line() == "  " then
          vim.cmd("normal! " .. motion)
        end
      end
    end
    maps.n.j, maps.n.k = walk("j"), walk("k")
    maps.n["<tab>"] = ui.View.toggle
    maps.n["<c-r>"] = function()
      async(M.refresh_refs)
    end
    ui.open({ name = "NeogitRefsView", kind = "tab", active = true, maps = maps, render = function()
      return nodes
    end })
  end)
end

--- Delete a local branch, asking first when its commits are nowhere else. Returns whether it is gone.
function M.delete_branch(name)
  local base = git.base_branch()
  local unmerged = base and #git.query({ "cherry", base, name }) > 0
  if unmerged and not ask.permit(("'%s' contains unmerged commits! Are you sure you want to delete it?"):format(name)) then
    return false
  end
  return (git.try({ "branch", unmerged and "-D" or "-d", name }))
end

-- Stashes ------------------------------------------------------------------------------------

function M.stashes()
  async(function()
    git.refresh()
    local function title(name)
      for _, s in ipairs(git.state.stashes) do
        if s.stash == name then
          return name .. ": " .. s.message
        end
      end
    end
    local function drop(view)
      local names = view:selected("oid")
      local message = #names == 1 and "Drop stash " .. title(names[1])
        or table.concat(names, "\n") .. "\n\nDrop " .. #names .. " stashes?"
      if #names > 0 and ask.permit(message) then
        async(function()
          -- Dropping one renumbers those after it.
          for i = #names, 1, -1 do
            git.try({ "stash", "drop", names[i] })
          end
          require("weld.neogit.status").refresh()
          git.refresh()
          view:render()
        end)
      end
    end
    local maps = list_maps("stashes")
    maps.n.x, maps.v.x = drop, drop
    maps.n.V = function()
      vim.cmd("normal! V")
    end
    maps.v.A = nil
    maps.n.A = function(view)
      local name = view:get("oid")
      if name and ask.permit("Pop stash " .. title(name)) then
        async(function()
          git.pop_stash(name)
          require("weld.neogit.status").refresh()
          git.refresh()
          view:render()
        end)
      end
    end
    ui.open({
      name = "NeogitStashView",
      kind = "tab",
      header = "Stashes (" .. #git.state.stashes .. ")",
      context = true,
      active = true,
      maps = maps,
      render = function()
        return vim.tbl_map(function(s)
          return ui.line(
            { { s.stash, "NeogitSubtleText" }, { " " .. s.message } },
            { oid = s.stash, virt = { { " " }, { s.rel_date, "NeogitSubtleText" }, { "  " } } }
          )
        end, git.state.stashes)
      end,
    })
  end)
end

-- Choosing a commit --------------------------------------------------------------------------

--- Let the user pick commits, newest first; {} when aborted. Runs in a task.
function M.select_commits(args, header)
  local commits = git.log(args or {}, nil, nil, true)
  return Repo.await(function(resume)
    local function finish(value)
      if resume then
        local done = resume
        resume = nil
        done(value)
      end
    end
    local function accept(view)
      local picked = view:selected("oid")
      if #picked > 0 then
        local done = resume
        resume = nil
        vim.schedule(function()
          view:close()
          done(picked)
        end)
      end
    end
    local function close(view)
      view:close()
    end
    ui.open({
      name = "NeogitCommitSelectView",
      kind = "tab",
      header = header or "Select a commit with <cr>, or <esc> to abort",
      maps = {
        n = { ["<cr>"] = accept, q = close, ["<esc>"] = close, Y = yank, ["<tab>"] = function() end },
        v = { ["<cr>"] = accept },
      },
      render = function()
        return commit_nodes(commits, { graph = true, decorate = true })
      end,
      on_close = function()
        vim.schedule(function()
          finish({})
        end)
      end,
    })
  end)
end

-- Command history ----------------------------------------------------------------------------

function M.history()
  local function peek(motion)
    return function()
      pcall(vim.cmd, "normal! zc")
      vim.cmd("normal! " .. motion)
      pcall(vim.cmd, "normal! zo")
      vim.cmd("normal! zz")
    end
  end
  ui.open({
    name = "NeogitGitCommandHistory",
    kind = "popup",
    title = "Git history",
    hints = { { "tab", "output" }, { "esc", "close" } },
    pill = function(view, row)
      return view.folds[row] ~= nil
    end,
    maps = {
      n = {
        q = ui.View.close, ["<esc>"] = ui.View.close, ["<tab>"] = ui.View.toggle, ["<c-k>"] = peek("k"), ["<c-j>"] = peek("j"),
      },
    },
    render = function()
      local nodes = {}
      for _, h in ipairs(git.history) do
        if not h.hidden then
          local code = ("%3d"):format(h.code)
          local info = ("%.0f ms  %s %d"):format(h.time, h.ok and "stdout" or "stderr", #(h.ok and h.stdout or h.stderr))
          local lines = {
            ui.line({
              { code, h.ok and "NeogitCommandCodeNormal" or "NeogitCommandCodeError" },
              { " " .. h.cmd },
              { "   " .. info, "NeogitCommandTime" },
            }),
          }
          for _, l in ipairs(git.merge(h.stdout, h.stderr)) do
            lines[#lines + 1] = ui.line({ { "    " .. l, "NeogitCommandText" } })
          end
          nodes[#nodes + 1] = ui.block(lines, { fold = "Command", folded = true })
        end
      end
      if #nodes == 0 then
        nodes[1] = ui.line({ { "No commands yet", "WeldFaint" } })
      end
      table.insert(nodes, 1, ui.blank())
      return nodes
    end,
  })
  vim.cmd("normal! j")
end

return M
