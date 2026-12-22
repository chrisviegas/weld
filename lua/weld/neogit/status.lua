-- Derived from neogit (MIT, NeogitOrg)
-- The status buffer.
local M = {}

local api = vim.api
local ask = require("weld.neogit.ask")
local git = require("weld.neogit.git")
local settings = require("weld.neogit.settings")
local ui = require("weld.neogit.ui")
local views = require("weld.neogit.views")
local Repo = require("weld.git.repo")
local async = Repo.async

-- shortcut: one status buffer at a time, as git.state follows one repository; keep a state per buffer if two are needed.
local view, unwatch
local saved = {} -- by worktree: folds, cursor and scroll position of a closed status buffer

-- Rendering ----------------------------------------------------------------------------------

local mode_text = {
  M = "modified", N = "new file", A = "added", D = "deleted", C = "copied", U = "updated", R = "renamed", T = "changed",
  DD = "unmerged", AU = "unmerged", UD = "unmerged", UA = "unmerged", DU = "unmerged", AA = "unmerged", UU = "unmerged",
}
local unmerged_text = {
  DD = " (both deleted)", DU = " (deleted by us)", UD = " (deleted by them)", AA = " (both added)",
  AU = " (added by us)", UA = " (added by them)",
}

local function hint()
  local segs = { { "Hint: ", "NeogitSubtleText" } }
  local keys = {
    { "<tab> za", "toggle" }, { "s", "stage" }, { "u", "unstage" }, { "x", "discard" }, { "c", "commit" }, { "?", "help" },
  }
  for i, k in ipairs(keys) do
    vim.list_extend(segs, { { i > 1 and " | " or "", "NeogitSubtleText" }, { k[1], "NeogitPopupActionKey" }, { " " .. k[2] } })
  end
  return ui.line(segs)
end

local function head_line(label, hl, ref, oid, message)
  return ui.line({
    { ("%-10s"):format(label .. ":"), "NeogitStatusHEAD" },
    { (oid or "0000000"):sub(1, 7), "NeogitObjectId" },
    { " " },
    { ref, hl },
    { " " .. (message or "(no commits)") },
  }, { yank = oid })
end

local function head_nodes(s)
  local nodes = { head_line("Head", "NeogitBranch", s.head, s.oid, s.message) }
  local function remote(label, r)
    if r and not s.detached then
      table.insert(nodes, head_line(label, "NeogitRemote", r.ref, r.oid, r.message))
    end
  end
  remote("Merge", s.upstream)
  remote("Push", s.push)
  if s.tag then
    table.insert(nodes, ui.line(
      git.merge(
        { { ("%-10s"):format("Tag:"), "NeogitStatusHEAD" }, { s.tag.name, "NeogitTagName" } },
        not s.detached and { { " (" }, { tostring(s.tag.distance), "NeogitTagDistance" }, { ")" } } or nil
      ),
      { yank = s.tag.oid }
    ))
  end
  return ui.block(nodes, { fold = "Section" })
end

local function file_node(section, item, diff)
  local text = mode_text[item.mode]
  local node = ui.block({
    ui.line({
      { text and ("%-11s"):format(text) or "", git.is_unmerged(item.mode) and "NeogitChangeUnmerged" or require("weld.neogit.hl").change(item.mode) },
      { item.original_name and ("%s -> %s"):format(item.original_name, item.name) or item.name },
      { unmerged_text[item.mode] or "", "NeogitSubtleText" },
      {
        item.modes and item.modes[1] ~= item.modes[2] and tonumber(item.modes[1]) > 0 and tonumber(item.modes[2]) > 0
            and (" %s -> %s"):format(item.modes[1], item.modes[2])
          or "",
        "NeogitSubtleText",
      },
      { item.submodule and (" (%s)"):format(item.submodule) or "", "NeogitTagName" },
    }),
  }, { fold = "Item", key = item.name, id = item.name, item = item, yank = item.name, context = true, folded = true })
  if diff then
    node.diff = diff
    vim.list_extend(node.children, ui.diff_nodes(diff))
  else
    node.on_open = M.load_diff
  end
  node.section_name = section
  return node
end

local function first_char(s)
  return vim.fn.strcharpart(s, 0, 1)
end

--- Author and date, or the size of the change, at the right of a commit.
local function margin(c)
  if not settings.get("margin--visibility", true) then
    return
  end
  if settings.get("margin--shortstat", false) then
    local stat = c.shortstat or ""
    local files, plus, minus = stat:match("^ (%d+) files?"), stat:match("(%d+) insertions?"), stat:match("(%d+) deletions?")
    return {
      { " " }, { ("%5s"):format(plus and plus .. "+" or " "), "NeogitDiffAdditions" },
      { " " }, { ("%5s"):format(minus and minus .. "-" or " "), "NeogitDiffDeletions" },
      { " " }, { ("%3s"):format(files or ""), "NeogitSubtleText" },
    }
  end
  local style = settings.get("margin--date_style", 1)
  local date, date_width, width = views.date(c.rel_date), 10, 30
  if style == 1 then
    local words = vim.split(vim.trim(date), " ")
    local number, unit = words[#words - 1], words[#words]
    if number then
      unit = unit:match("months?") and "M" or first_char(unit)
      date = (#number == 1 and #words == 2 and " " or "") .. number .. unit
    end
    date_width, width = 3, 23
  elseif style == 3 then
    date, date_width = os.date("%Y-%m-%d %H:%M", tonumber(c.unix_date)), 16
  end
  local author = settings.get("margin--details", true)
    and { views.clamp(c.author_name, width - math.max(date_width, #date)), "NeogitGraphAuthor" }
  return { { " " }, author or { "" }, { views.pad(date, date_width), "Special" } }
end

local function commit_line(c)
  local refs = c.refs ~= "" and settings.get("NeogitMarginPopup--decorate", true) and views.ref_segs(c.refs) or nil
  return ui.line(
    git.merge({ { c.abbrev, "NeogitObjectId" }, { " " } }, refs, { { c.subject } }),
    { virt = margin(c), oid = c.oid, yank = c.oid, id = c.oid }
  )
end

local function section(name, title, children, folded)
  return ui.block(
    git.merge({ ui.line(title) }, children, { ui.blank() }),
    { fold = "Section", section = name, key = name, folded = folded, count = #children }
  )
end

local function counted(title, n)
  return git.merge(title, { { " (" }, { tostring(n), "NeogitSectionHeaderCount" }, { ")" } })
end

local function sequence_line(item)
  local hl = item.action == "join" and "NeogitGraphRed" or item.action == "onto" and "NeogitGraphBlue" or "NeogitGraphOrange"
  return ui.line({
    { item.action ~= "" and ("%-6s "):format(item.action) or "", hl },
    { item.oid:sub(1, 7), "NeogitObjectId" },
    { " " .. (item.subject or "") },
  }, { oid = item.oid, yank = item.oid })
end

--- The whole buffer. diffs: {section = {name = diff}} of the files to show open.
local function nodes(s, diffs)
  local out = { hint(), ui.blank(), head_nodes(s), ui.blank() }
  local function add(...)
    out[#out + 1] = section(...)
  end
  if s.merge then
    add("merge", { { "Merging", "NeogitMerging" }, { " " }, { s.merge.branch or "", "NeogitBranch" } }, {
      sequence_line({ action = "", oid = s.merge.head, subject = s.merge.subject }),
    })
  end
  if s.rebase and #s.rebase.items > 0 then
    local r = s.rebase
    local title = { { "Rebasing", "NeogitRebasing" }, { " " }, { r.head, "NeogitBranch" } }
    if r.onto then
      vim.list_extend(title, { { " onto ", "NeogitSectionHeader" }, { r.onto, r.onto_is_remote and "NeogitRemote" or "NeogitBranch" } })
    end
    title[#title + 1] = { (" (%d/%d)"):format(r.current or 0, #r.items - 1) }
    add("rebase", title, vim.tbl_map(function(item)
      local done = item.state == "done"
      return ui.line({
        { item.state == "current" and "> " or "  " },
        { ("%-6s"):format(item.action), done and "NeogitRebaseDone" or item.action == "onto" and "NeogitGraphBlue" or "NeogitGraphOrange" },
        { " " },
        { item.oid:sub(1, 7), "NeogitRebaseDone" },
        { " " },
        { item.subject or "", done and "NeogitRebaseDone" or nil },
      }, { oid = item.oid, yank = item.oid })
    end, r.items), true)
  end
  if s.sequencer then
    local pick = s.sequencer.kind == "cherry_pick"
    add(
      s.sequencer.kind,
      { { pick and "Cherry Picking" or "Reverting", pick and "NeogitPicking" or "NeogitReverting" } },
      vim.iter(s.sequencer.items):rev():map(sequence_line):totable()
    )
  end
  if s.bisect and #s.bisect.items > 0 then
    local c = s.bisect.current
    if c then
      local details = views.person_lines(c)
      details[#details + 1] = ui.blank()
      for _, l in ipairs(git.merge({ c.subject }, c.body ~= "" and git.merge({ "" }, vim.split(c.body, "\n")) or nil)) do
        details[#details + 1] = ui.line({ { l, "NeogitCommitViewDescription" } })
      end
      add("bisect_details", { { "Bisecting at", "NeogitBisecting" }, { " " }, { c.oid, "NeogitObjectId" } }, details)
      out[#out].yank = c.oid
    end
    add("bisect", { { "Bisecting Log", "NeogitBisecting" } }, vim.tbl_map(function(item)
      local hl = item.action == "good" and "NeogitGraphGreen"
        or item.action == "bad" and "NeogitGraphRed"
        or item.finished and "NeogitGraphBoldOrange"
        or nil
      return ui.line({
        { item.finished and "> " or "  " }, { ("%-5s"):format(item.action), hl }, { " " },
        { item.oid:sub(1, 7), "NeogitObjectId" }, { " " .. item.subject },
      }, { oid = item.oid, yank = item.oid })
    end, s.bisect.items))
  end
  local titles = { untracked = "Untracked files", unstaged = "Unstaged changes", staged = "Staged changes" }
  for _, name in ipairs({ "untracked", "unstaged", "staged" }) do
    local items = s[name]
    if #items > 0 then
      local title = { { titles[name], "Neogit" .. titles[name]:gsub(" ", "") } }
      add(name, counted(title, #items), vim.tbl_map(function(item)
        return file_node(name, item, diffs[name] and diffs[name][item.name])
      end, items))
    end
  end
  if #s.stashes > 0 then
    add("stashes", counted({ { "Stashes", "NeogitStashes" } }, #s.stashes), vim.tbl_map(function(st)
      return ui.line({ { st.stash .. ": ", "NeogitSubtleText" }, { st.message } }, { yank = st.stash, stash = st, id = st.stash })
    end, s.stashes), true)
  end
  local push = s.push and (not s.upstream or s.push.ref ~= s.upstream.ref) and s.push or nil
  local function commits(name, title, hl, ref, list, folded)
    if ref and list and #list > 0 then
      add(name, counted({ { title, hl }, { " " }, { ref, "NeogitRemote" } }, #list), vim.tbl_map(commit_line, list), folded)
      return true
    end
  end
  local up = s.upstream or {}
  local unmerged = commits("upstream_unmerged", "Unmerged into", "NeogitUnmergedchanges", up.ref, up.unmerged)
  commits("pushRemote_unmerged", "Unpushed to", "NeogitUnpushedchanges", push and push.ref, push and push.unmerged)
  if not unmerged and #s.recent > 0 then
    add("recent", { { "Recent Commits", "NeogitRecentcommits" } }, vim.tbl_map(commit_line, s.recent), true)
  end
  commits("upstream_unpulled", "Unpulled from", "NeogitUnpulledchanges", up.ref, up.unpulled, true)
  commits("pushRemote_unpulled", "Unpulled from", "NeogitUnpulledchanges", push and push.ref, push and push.unpulled, true)
  return out
end

-- Cursor and refresh -------------------------------------------------------------------------

local function sections()
  return vim.tbl_filter(function(n)
    return n.section
  end, view.root and view.root.children or {})
end

--- Rows of a section that name something: files, commits and stashes.
local function items_of(node)
  return vim.tbl_filter(function(n)
    return n.id
  end, node.children)
end

local function hunks_of(node)
  return vim.tbl_filter(function(n)
    return n.hunk
  end, node.children or {})
end

local function find_line(list, lnum)
  for i, n in ipairs(list) do
    if n.first <= lnum and lnum <= n.last then
      return n, i
    end
  end
end

--- Where the cursor is, in terms that survive a refresh.
local function locate(lnum)
  local loc = {}
  local sec, si = find_line(sections(), lnum)
  if not sec then
    return loc
  end
  loc.section, loc.section_index = sec.section, si
  if lnum == sec.first then
    return loc
  end
  local items = items_of(sec)
  if #items == 0 then
    loc.offset = lnum - sec.first
    return loc
  end
  local item, ii = find_line(items, lnum)
  if item then
    loc.item, loc.item_index = item.id, ii
    local hunk, hi = find_line(hunks_of(item), lnum)
    if hunk then
      loc.hunk, loc.hunk_index = hunk.hunk.hash, hi
      loc.index_from, loc.size, loc.offset = hunk.hunk.index_from, hunk.last - hunk.first, lnum - hunk.first
    end
  end
  return loc
end

local function by(list, field, value, index)
  for _, n in ipairs(list) do
    if n[field] == value then
      return n, true
    end
  end
  return list[math.min(index or 1, #list)]
end

local function resolve(loc)
  local sec, same = by(sections(), "section", loc.section or "", loc.section_index)
  if not sec then
    return 1
  end
  local items = items_of(sec)
  if not same or not loc.item or #items == 0 then
    return sec.first + (same and #items == 0 and loc.offset or 0)
  end
  local item, found = by(items, "id", loc.item, loc.item_index)
  local hunks = hunks_of(item)
  if not found or not loc.hunk or #hunks == 0 then
    return item.first
  end
  local hunk
  for _, h in ipairs(hunks) do
    if h.hunk.hash == loc.hunk then
      hunk = h
    end
  end
  hunk = hunk or hunks[math.min(loc.hunk_index, #hunks)]
  if hunk.hunk.index_from ~= loc.index_from then
    return hunk.first
  end
  -- The same place in the file, less the lines this hunk lost.
  return math.max(hunk.first, math.min(hunk.last, hunk.first + loc.offset - (loc.size - (hunk.last - hunk.first))))
end

local function open_files(folds)
  local open = {}
  for _, name in ipairs({ "untracked", "unstaged", "staged" }) do
    for _, item in ipairs(git.state[name]) do
      if folds["\0" .. name .. "\0" .. item.name] == false then
        open[#open + 1] = { name, item }
      end
    end
  end
  return open
end

--- Diffs of {section, item} pairs, by section and name.
local function read_diffs(pairs_)
  local diffs = {}
  git.parallel(vim.tbl_map(function(p)
    return function()
      diffs[p[1]] = diffs[p[1]] or {}
      diffs[p[1]][p[2].name] = git.item_diff(p[1], p[2])
    end
  end, pairs_))
  return diffs
end

local function redraw()
  local keep = saved[git.state.root]
  local folds = keep and not view.root and keep.folds or view:fold_state()
  local diffs = read_diffs(open_files(folds))
  if not view or not view:valid() then
    return
  end
  local first = not view.root
  local loc, winview
  if first and keep then
    loc, winview = keep.loc, keep.view
  elseif not first and api.nvim_win_is_valid(view.win) then
    loc = locate(api.nvim_win_get_cursor(view.win)[1])
    winview = api.nvim_win_call(view.win, vim.fn.winsaveview)
  end
  if first then
    -- Give the new tree the folds of the buffer that was closed.
    view.fold_state = function()
      return folds
    end
  end
  view:render(nodes(git.state, diffs))
  view.fold_state = nil
  if not api.nvim_win_is_valid(view.win) then
    return
  end
  api.nvim_win_call(view.win, function()
    if winview then
      winview.lnum = math.min(vim.fn.line("$"), resolve(loc))
      vim.fn.winrestview(winview)
    elseif first and sections()[1] then
      api.nvim_win_set_cursor(0, { sections()[1].first, 0 })
    end
  end)
end

local running, again = false, false

--- Read the repository again and redraw. Calls while it runs become one more run.
function M.refresh()
  if not git.state then
    return
  end
  if running then
    again = true
    return
  end
  running = true
  async(function()
    local ok, err = xpcall(function()
      repeat
        again = false
        git.refresh()
        if view and view:valid() then
          redraw()
        end
        views.refresh_refs()
      until not again
    end, debug.traceback)
    running = false
    if not ok then
      git.error(err)
      return
    end
    vim.cmd("silent! checktime")
    git.event("StatusRefreshed")
  end)
end

function M.focus()
  if view and view:valid() then
    view:focus()
  end
end

function M.is_open()
  return view ~= nil and view:valid()
end

function M.load_diff(node)
  node.on_open = nil
  async(function()
    local diff = git.item_diff(node.section_name, node.item)
    if view and view:valid() and view:at(function(n)
      return n == view.root
    end, 1) then
      node.diff, node.folded = diff, false
      vim.list_extend(node.children, ui.diff_nodes(diff))
      view:draw()
      git.event("DiffLoaded", { item = { absolute_path = node.item.path, relative_path = node.item.name, mode = node.item.mode } })
    end
  end)
end

-- What the cursor or selection is on ---------------------------------------------------------

--- {first, last, section, item, parts = {{name, node, items}}}: section and item contain the whole selection.
local function selection()
  local first, last = ui.range()
  local out = { first = first, last = last, parts = {} }
  for _, sec in ipairs(sections()) do
    if sec.first <= last and sec.last >= first then
      if sec.first <= first and sec.last >= last then
        out.section = sec
      end
      local whole, items = sec.first == first and first == last, {}
      for _, item in ipairs(items_of(sec)) do
        if whole or (item.first <= last and item.last >= first) then
          if item.first <= first and item.last >= last then
            out.item = item
          end
          items[#items + 1] = item
        end
      end
      out.parts[#out.parts + 1] = { name = sec.section, node = sec, items = items }
    end
  end
  return out
end

--- The hunk of an open file that contains lines first..last, and those lines within it.
local function selected_hunk(item, first, last)
  if not item.folded then
    for _, h in ipairs(hunks_of(item)) do
      if h.first <= first and h.last >= last then
        return h.hunk, { from = first - h.first, to = last - h.first }
      end
    end
  end
end

local function names(items)
  return vim.tbl_map(function(n)
    return n.item.name
  end, items)
end

local function files(cmd, list)
  if #list > 0 then
    return git.try(git.merge(cmd, { "--" }, list))
  end
end

local function apply(patch, flags)
  local r = git.apply(patch, flags)
  if not r.ok and not r.cancelled then
    git.error(git.output(r))
  end
  return r.ok
end

local file_sections = { untracked = true, unstaged = true, staged = true }

-- Staging ------------------------------------------------------------------------------------

local function stage_all_modified()
  git.try({ "add", "--update" })
end

--- Open the conflicts of a merge; done() runs when the user comes back.
local function resolve_conflicts(args, done)
  api.nvim_create_autocmd("BufEnter", { buffer = view.buf, once = true, callback = function()
    async(done)
  end })
  require("weld.diffview").open(args, git.state.root)
end

local function conflicted(...)
  return not select(2, git.query(git.merge({ "diff", "--check" }, { ... }))).ok
end

local function stage()
  local sel = selection()
  local sec = sel.section
  if not sec or sec.section == "staged" or not file_sections[sec.section] then
    return
  end
  if sel.item then
    local item = sel.item.item
    if git.is_unmerged(item.mode) then
      if conflicted("--", item.name) then
        resolve_conflicts({ "--selected-file=" .. item.name }, function()
          if not conflicted("--", item.name) then
            files({ "add" }, { item.name })
            M.refresh()
          end
        end)
        return
      end
      files({ "add" }, { item.name })
    else
      local hunk = selected_hunk(sel.item, sel.first, sel.last)
      if hunk and sec.section == "unstaged" then
        apply(git.patch(hunk), { "--cached" })
      else
        files({ "add" }, { item.name })
      end
    end
  elseif sel.first == sec.first or sel.first == sec.last then
    if sec.section == "untracked" then
      files({ "add" }, names(items_of(sec)))
    elseif git.any_unmerged() then
      resolve_conflicts({}, function()
        if not conflicted() then
          stage_all_modified()
          M.refresh()
          views.popup("merge")
        end
      end)
      return
    else
      stage_all_modified()
    end
  end
  M.refresh()
end

local function stage_selection()
  local sel = selection()
  local whole, patches = {}, {}
  for _, part in ipairs(sel.parts) do
    if part.name == "unstaged" or part.name == "untracked" then
      for _, item in ipairs(part.items) do
        if git.is_unmerged(item.item.mode) then
          git.info("Conflicts must be resolved before staging lines")
          return
        end
        local hunk, lines = selected_hunk(item, sel.first, sel.last)
        if hunk then
          patches[#patches + 1] = git.patch(hunk, lines)
        else
          whole[#whole + 1] = item.item.name
        end
      end
    end
  end
  files({ "add" }, whole)
  for _, patch in ipairs(patches) do
    apply(patch, { "--cached" })
  end
  if #whole + #patches > 0 then
    M.refresh()
  end
end

local function unstage()
  local sel = selection()
  if not sel.section or sel.section.section ~= "staged" then
    return
  end
  if sel.item then
    local hunk = sel.item.item.mode ~= "N" and selected_hunk(sel.item, sel.first, sel.last)
    if hunk and sel.first > sel.item.first then
      apply(git.patch(hunk, { reverse = true }), { "--reverse", "--cached" })
    else
      files({ "reset", "--quiet" }, git.unique({ sel.item.item.name, sel.item.item.original_name }, 2))
    end
  else
    git.try({ "reset", "--quiet" })
  end
  M.refresh()
end

local function unstage_selection()
  local sel = selection()
  local whole, patches = {}, {}
  for _, part in ipairs(sel.parts) do
    if part.name == "staged" then
      for _, item in ipairs(part.items) do
        local hunk, lines = selected_hunk(item, sel.first, sel.last)
        if hunk then
          lines.reverse = true
          patches[#patches + 1] = git.patch(hunk, lines)
        else
          vim.list_extend(whole, git.unique({ item.item.name, item.item.original_name }, 2))
        end
      end
    end
  end
  files({ "reset", "--quiet" }, whole)
  for _, patch in ipairs(patches) do
    apply(patch, { "--reverse", "--cached" })
  end
  if #whole + #patches > 0 then
    M.refresh()
  end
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
  files({ "reset", "--quiet" }, clean)
  files({ "checkout" }, clean)
end

local function discard_new(list)
  if #list > 0 and files({ "reset", "--quiet" }, list) then
    delete_paths(list)
  end
end

local function discard_staged(items)
  local new, modified, deleted = {}, {}, {}
  for _, node in ipairs(items) do
    local item = node.item
    if item.mode == "N" or item.mode == "A" then
      new[#new + 1] = item.name
    elseif item.mode == "R" then
      if git.try({ "reset", "--quiet", "HEAD", "--", item.name, item.original_name }) then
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
  if #deleted > 0 and files({ "reset", "--quiet", "HEAD" }, deleted) then
    files({ "checkout" }, deleted)
  end
end

local function discard_unstaged(items)
  local new, other = {}, {}
  for _, node in ipairs(items) do
    table.insert(node.item.mode == "A" and new or other, node.item.name)
  end
  discard_new(new)
  files({ "checkout" }, other)
end

local function take_side(item)
  local choice = ask.choice("Discard conflict by taking...", { "&ours", "&theirs", "&conflict", "&abort" }, 4)
  local side = ({ o = "--ours", t = "--theirs", c = "--merge" })[choice]
  if not side then
    return
  end
  local gone = choice == "o" and item.mode:sub(1, 1) == "D" or choice == "t" and item.mode:sub(2, 2) == "D"
  if gone then
    files({ "rm", "--quiet" }, { item.name })
  elseif files({ "checkout", side }, { item.name }) then
    files({ "add" }, { item.name })
  end
end

local function drop_stashes(items)
  -- Dropping one renumbers those after it.
  for i = #items, 1, -1 do
    git.stash({ "drop", items[i].stash.stash })
  end
end

local function discard()
  git.query({ "update-index", "-q", "--refresh" })
  local sel = selection()
  if not sel.section then
    return
  end
  local name, message, action = sel.section.section, nil, nil
  if sel.item and name == "stashes" then
    message = ("Discard %q?"):format(sel.item.stash.stash .. ": " .. sel.item.stash.message)
    action = function()
      drop_stashes({ sel.item })
    end
  elseif sel.item and file_sections[name] then
    local item = sel.item.item
    if sel.first == sel.item.first then
      message = ("Discard %q?"):format(item.name)
      if git.is_unmerged(item.mode) then
        take_side(item)
        M.refresh()
        return
      elseif name == "untracked" then
        if git.config("status.showUntrackedFiles") ~= "all" then
          message = "Recursively discard " .. message:match(" (.*)")
        end
        action = function()
          delete_paths({ item.name })
        end
      else
        action = function()
          (name == "staged" and discard_staged or discard_unstaged)({ sel.item })
        end
      end
    else
      if git.is_unmerged(item.mode) then
        git.warn("Resolve conflicts in file before discarding hunks.")
        return
      end
      local hunk = selected_hunk(sel.item, sel.first, sel.last)
      if hunk then
        message = "Discard hunk?"
        action = function()
          local patch = git.patch(hunk, { reverse = true })
          if name == "staged" then
            discard_staged_patch(patch, item.name)
          else
            apply(patch, { "--reverse" })
          end
        end
      end
    end
  elseif not sel.item then
    local items = items_of(sel.section)
    message = ("Discard %s files?"):format(#items)
    if name == "untracked" then
      action = function()
        delete_paths(names(items))
      end
    elseif name == "unstaged" then
      if git.any_unmerged() then
        git.warn("Resolve conflicts before discarding section.")
        return
      end
      action = function()
        files({ "checkout" }, names(items))
      end
    elseif name == "staged" then
      action = function()
        discard_staged(items)
      end
    elseif name == "stashes" then
      message = ("Discard %s stashes?"):format(#items)
      action = function()
        drop_stashes(items)
      end
    end
  end
  if action and ask.permit(message) then
    action()
    M.refresh()
  end
end

local function discard_selection()
  local sel = selection()
  local message, count, hunks = "Discard selection?", 0, 0
  local todo = { untracked = {}, unstaged = {}, staged = {}, stashes = {} }
  local patches = {}
  for _, part in ipairs(sel.parts) do
    if file_sections[part.name] then
      count = count + #part.items
      for _, item in ipairs(part.items) do
        local hunk, lines = selected_hunk(item, sel.first, sel.last)
        if hunk then
          hunks = hunks + 1
          lines.reverse = true
          patches[#patches + 1] = { git.patch(hunk, lines), item.item.name, part.name == "staged" }
        else
          message = ("Discard %s files?"):format(count)
          table.insert(todo[part.name], item)
        end
      end
    elseif part.name == "stashes" then
      message = ("Discard %s stashes?"):format(#part.items)
      todo.stashes = part.items
    end
  end
  if hunks > 1 then
    message = ("Discard %s hunks?"):format(hunks)
  end
  if not ask.permit(message) then
    return
  end
  for _, p in ipairs(patches) do
    if p[3] then
      discard_staged_patch(p[1], p[2])
    else
      apply(p[1], { "--reverse" })
    end
  end
  delete_paths(names(todo.untracked))
  discard_unstaged(todo.unstaged)
  discard_staged(todo.staged)
  drop_stashes(todo.stashes)
  M.refresh()
end

local function reverse_patches(message, list)
  if #list > 0 and ask.permit(message) then
    for _, patch in ipairs(list) do
      apply(patch, { "--reverse" })
    end
    M.refresh()
  end
end

local function reverse()
  local sel = selection()
  local name = sel.section and sel.section.section
  if name == "untracked" or name == "unstaged" then
    git.warn(("Cannot reverse %s changes"):format(name))
    return
  elseif name ~= "staged" then
    return
  end
  local patches = {}
  local function add(items)
    local diffs = read_diffs(vim.tbl_map(function(n)
      return { "staged", n.item }
    end, items)).staged or {}
    for _, n in ipairs(items) do
      for _, h in ipairs(diffs[n.item.name].hunks) do
        patches[#patches + 1] = git.patch(h, { reverse = true })
      end
    end
  end
  if sel.item and sel.first == sel.item.first then
    add({ sel.item })
    reverse_patches(("Reverse %q?"):format(sel.item.item.name), patches)
  elseif sel.item then
    local hunk = selected_hunk(sel.item, sel.first, sel.last)
    reverse_patches("Reverse hunk?", { hunk and git.patch(hunk, { reverse = true }) })
  else
    add(items_of(sel.section))
    reverse_patches(("Reverse %s files?"):format(#items_of(sel.section)), patches)
  end
end

local function reverse_selection()
  local sel, patches = selection(), {}
  for _, part in ipairs(sel.parts) do
    if part.name == "untracked" or part.name == "unstaged" then
      git.warn("Cannot reverse untracked or unstaged changes")
      return
    elseif part.name == "staged" then
      for _, item in ipairs(part.items) do
        local hunk, lines = selected_hunk(item, sel.first, sel.last)
        if hunk then
          lines.reverse = true
          patches[#patches + 1] = git.patch(hunk, lines)
        end
      end
    end
  end
  reverse_patches("Reverse selection?", patches)
end

-- Files --------------------------------------------------------------------------------------

local function tracked_files(first)
  local all = git.query({ "ls-tree", "--full-tree", "--name-only", "-r", "HEAD" })
  first = vim.tbl_filter(function(name)
    return vim.tbl_contains(all, name)
  end, first)
  return git.unique(git.merge(first, all))
end

local function selected_names()
  local out = {}
  for _, part in ipairs(selection().parts) do
    if file_sections[part.name] then
      vim.list_extend(out, names(part.items))
    end
  end
  return out
end

local function rename()
  local path = ask.pick(tracked_files(selected_names()), { prompt = "Rename file" })
  local target = path and ask.input("Move to", { completion = "dir", default = path })
  if target then
    if not git.try({ "mv", path, target }) then
      git.warn("Renaming failed")
    end
    M.refresh()
  end
end

local function untrack()
  local paths = ask.pick(tracked_files(selected_names()), { prompt = "Untrack file(s)", multi = true })
  if paths and files({ "rm", "--quiet", "--cached" }, paths) then
    git.info(#paths > 1 and ("%s files untracked"):format(#paths) or ("%q untracked"):format(paths[1]))
    M.refresh()
  end
end

--- The file under the cursor and the line of the worktree the cursor stands for.
local function target()
  local node = view:at(function(n)
    return n.item
  end)
  if not node then
    return
  end
  local lnum, line = vim.fn.line("."), nil
  local h = find_line(hunks_of(node), lnum)
  if h then
    line = h.hunk.disk_from - 1
    for i = 1, lnum - h.first do
      line = line + (vim.startswith(h.hunk.lines[i], "-") and 0 or 1)
    end
    line = math.max(1, line)
  end
  return node.item, line
end

local function edit(cmd, item, line)
  vim.cmd(("silent! %s %s | %d"):format(cmd, vim.fn.fnameescape(item.path), line or 1))
  vim.cmd("redraw! | normal! zz")
end

local function visit()
  local item, line = target()
  if item then
    async(function()
      local submodules = vim.fn.isdirectory(item.path) == 1 and git.query({ "submodule", "status" }) or {}
      for _, l in ipairs(submodules) do
        if vim.trim(l):match("^%S+ (.-)$"):gsub(" %(.*%)$", "") == item.name then
          M.close()
          return require("weld.neogit").open({ cwd = item.path })
        end
      end
      M.close()
      vim.schedule(function()
        edit("edit", item, line)
      end)
    end)
    return
  end
  local rev = view:get("yank")
  if rev then
    views.commit(rev)
  end
end

local function open_in(cmd)
  return function()
    local item, line = target()
    if item then
      edit(cmd, item, line)
    end
  end
end

-- Folds --------------------------------------------------------------------------------------

local function set_fold(cmd)
  return function()
    local node = view:at(function(n)
      return n.fold
    end)
    if not node then
      return
    end
    if node.on_open and cmd ~= "zc" then
      node.on_open(node)
    elseif pcall(vim.cmd, "normal! " .. cmd) then
      api.nvim_win_set_cursor(0, { node.first, 0 })
      node.folded = vim.fn.foldclosed(node.first) ~= -1
    end
  end
end

--- Show a section down to a depth: 1 its title, 2 files, 3 hunks, 4 everything.
local function depth(n)
  return function()
    local name, sec = view:get("section")
    local lnum = vim.fn.line(".")
    if not name or lnum >= sec.last then
      return
    end
    local stay = n > 1 and view:at(function(node)
      return n == 2 or node.context
    end)
    async(function()
      if n > 2 and file_sections[name] then
        local missing = vim.tbl_filter(function(i)
          return i.on_open
        end, items_of(sec))
        local diffs = read_diffs(vim.tbl_map(function(i)
          return { name, i.item }
        end, missing))
        for _, i in ipairs(missing) do
          i.on_open, i.diff = nil, diffs[name][i.item.name]
          vim.list_extend(i.children, ui.diff_nodes(i.diff))
        end
      end
      if not view:valid() then
        return
      end
      local function fold(node, level)
        if node.fold then
          level = level + 1
          node.folded = level >= n
        end
        for _, child in ipairs(node.children or {}) do
          fold(child, level)
        end
      end
      fold(sec, 0)
      view:draw()
      api.nvim_win_set_cursor(view.win, { stay and stay.first or sec.first, 0 })
    end)
  end
end

-- Movement -----------------------------------------------------------------------------------

local function walk(motion)
  return function()
    vim.cmd("normal! " .. (vim.v.count > 0 and vim.v.count or "") .. motion)
    if api.nvim_get_current_line() == "" then
      vim.cmd("normal! " .. motion)
    end
  end
end

local function is_header(n)
  return n.fold == "Item" or n.fold == "Hunk"
end

local function next_header()
  local node, _, sec = view:at(is_header), view:get("section")
  if node and sec then
    if node.fold == "Item" then
      vim.cmd("silent! normal! zo")
    end
    local line = (node.fold == "Item" and vim.fn.line(".") or node.last) + 1
    if line < sec.last then
      api.nvim_win_set_cursor(0, { line, 0 })
    end
    vim.cmd("normal! zt")
  end
end

local function previous_header()
  local line = vim.fn.line(".")
  local node = view:at(is_header, line)
  if node and node.first == line then
    node = view:at(is_header, line - 1)
  end
  if node then
    api.nvim_win_set_cursor(0, { node.first, 0 })
    vim.cmd("normal! zt")
  end
end

local function next_section()
  local _, sec = view:get("section")
  local line = sec and sec.last + 2 or sections()[1] and sections()[1].first + 1
  if line and line <= vim.fn.line("$") then
    api.nvim_win_set_cursor(0, { line, 0 })
  end
end

local function previous_section()
  local _, sec = view:get("section")
  local _, before = view:get("section", sec and math.max(1, sec.first - 1) or 1)
  api.nvim_win_set_cursor(0, { sec and before and before.first + 1 or 1, 0 })
end

-- Popups and the rest ------------------------------------------------------------------------

--- What the cursor or selection offers to a popup.
local function popup_env(name, visual)
  local commits = view:commits()
  if name == "diff" then
    local item = view:get("yank")
    if visual and #commits > 0 then
      item = git.merge({ commits[1] .. "~1" }, commits)
    end
    local sec = selection().section
    return { section = sec and sec.section, item = item }
  elseif name == "stash" then
    local stash = view:get("stash")
    return { name = stash and stash.stash }
  elseif name == "ignore" then
    return { paths = visual and selected_names() or { (view:get("item") or {}).name } }
  elseif name == "help" then
    local env = {}
    for _, popup in pairs(views.popup_keys) do
      env[popup] = popup_env(popup, visual)
    end
    return env
  end
  return { commits = commits, commit = commits[1], several = #commits > 1 }
end

local single = { commit = true, merge = true, push = true, rebase = true, reset = true, tag = true }

local function popup(name, visual)
  return function()
    local env = popup_env(name, visual)
    if not (env.several and single[name]) then
      views.popup(name, env)
    end
  end
end

local function yank()
  local value = view:get("yank")
  async(function()
    if value and value:match("^stash@") then
      value = git.oid(value)
    end
    if value then
      vim.fn.setreg("+", value)
    end
    vim.cmd.echo(value and ("%q"):format(value) or "''")
  end)
end

local function command()
  async(function()
    local cmd = ask.input("Run command in " .. git.state.root, { default = "git " })
    if cmd then
      local words = vim.split(cmd, " ", { trimempty = true })
      if words[1] == "git" then
        table.insert(words, 2, "--no-pager")
      end
      git.run(words, { user = true, pty = true })
      M.refresh()
    end
  end)
end
M.command = command

local function browse()
  local oid = view:get("oid")
  async(function()
    local url
    if oid then
      url = git.web_url("commit", { oid = oid })
    elseif git.state.branch then
      url = git.web_url("tree", { branch_name = git.state.branch })
    end
    if url then
      git.info(("Opening %q in your browser."):format(url))
      vim.ui.open(url)
    else
      git.warn("Couldn't determine commit URL to open")
    end
  end)
end

function M.init_repo()
  async(function()
    local dir = ask.input("Create repository in", { completion = "dir" })
    if not dir then
      return
    end
    dir = vim.fn.fnamemodify(dir, ":p")
    if vim.fn.isdirectory(dir) == 0 then
      git.error("Invalid Directory")
      return
    end
    local _, r = git.query({ "rev-parse", "--is-inside-work-tree" }, { cwd = dir })
    if r.ok and not ask.permit(("Reinitialize existing repository %s?"):format(dir)) then
      return
    end
    if git.try({ "init", dir }, { cwd = dir }) and M.is_open() then
      M.close()
      require("weld.neogit").open({ cwd = dir })
    end
  end)
end

local function parent_repo()
  async(function()
    local parent = git.query1({ "rev-parse", "--show-superproject-working-tree" })
    if parent and parent ~= "" then
      M.close()
      require("weld.neogit").open({ cwd = parent })
    end
  end)
end

local function on_commit(fn)
  return function()
    local oid = view:get("oid")
    if oid then
      fn(oid)
    end
  end
end

local function task(fn)
  return function()
    async(fn)
  end
end

local function maps()
  local n = {
    j = walk("j"), k = walk("k"), o = browse, q = views.close_topmost, I = M.init_repo, Q = command,
    ["1"] = depth(1), ["2"] = depth(2), ["3"] = depth(3), ["4"] = depth(4), zC = depth(1), zO = depth(4),
    ["<tab>"] = set_fold("za"), za = set_fold("za"), zo = set_fold("zo"), zc = set_fold("zc"),
    x = task(discard), ["-"] = task(reverse), s = task(stage), u = task(unstage), K = task(untrack), R = task(rename),
    S = task(function()
      stage_all_modified()
      M.refresh()
    end),
    ["<c-s>"] = task(function()
      git.try({ "add", "--all" })
      M.refresh()
    end),
    U = task(function()
      git.try({ "reset", "--quiet" })
      M.refresh()
    end),
    y = views.refs, ["$"] = views.history, Y = yank, gp = parent_repo, ["<c-r>"] = M.refresh,
    ["<cr>"] = visit, ["<c-v>"] = open_in("vsplit"), ["<c-x>"] = open_in("split"), ["<c-t>"] = open_in("tabedit"),
    ["{"] = previous_header, ["}"] = next_header, ["<c-n>"] = next_section, ["<c-p>"] = previous_section,
    ["]c"] = on_commit(function(oid)
      views.scroll_commit(oid, 1)
    end),
    ["[c"] = on_commit(function(oid)
      views.scroll_commit(oid, -1)
    end),
    V = function()
      vim.cmd("normal! V")
    end,
    ["?"] = popup("help"),
  }
  local v = {
    x = task(discard_selection), ["-"] = task(reverse_selection), s = task(stage_selection), u = task(unstage_selection),
    K = task(untrack), ["?"] = popup("help", true),
  }
  for key, name in pairs(views.popup_keys) do
    n[key], v[key] = popup(name), popup(name, true)
  end
  return { n = n, v = v }
end

function M.close()
  if M.is_open() then
    view:close()
  end
end

--- Show the status of the repository git.state points to.
function M.open(kind, cwd)
  if M.is_open() and view.cwd == git.state.root and view:visible() then
    view:focus()
    M.refresh()
    return
  end
  local autochdir = vim.o.autochdir
  vim.o.autochdir = false
  local repo = Repo.get(git.state.root)
  view = ui.open({
    name = "NeogitStatus",
    kind = kind or "tab",
    cwd = cwd,
    signs = true,
    context = true,
    active = true,
    maps = maps(),
    autocmds = {
      FocusGained = M.refresh,
      BufWinLeave = function(ev)
        local v = ui.views[ev.buf]
        if v and v.root and api.nvim_win_is_valid(v.win) and api.nvim_win_get_buf(v.win) == ev.buf then
          saved[v.cwd] = {
            folds = v:fold_state(),
            loc = locate(api.nvim_win_get_cursor(v.win)[1]),
            view = api.nvim_win_call(v.win, vim.fn.winsaveview),
          }
        end
      end,
    },
    on_close = function(closed)
      closed.unwatch()
      vim.o.autochdir = autochdir
      if view == closed then
        view = nil
      end
    end,
  })
  view.cwd = git.state.root
  unwatch = repo and repo:on_update(M.refresh)
  view.unwatch = function()
    if repo then
      unwatch()
      repo:unref()
    end
  end
  M.refresh()
end

return M
