-- The git page: a list at the right (changes, branches, commits...) and at the left the diff of what the cursor is on.
-- Its keys speak Vim: motions, counts, V, yy, u, <c-r> and . do what they do anywhere else.
local M = {}

local api, fn = vim.api, vim.fn
local ask = require("weld.neogit.ask")
local changes = require("weld.git.changes")
local git = require("weld.neogit.git")
local look = require("weld.git.look")
local Repo = require("weld.git.repo")
local rooms = require("weld.git.rooms")
local show = require("weld.git.show")
local async = Repo.async

local NARROW = 100 -- columns below which the list goes under the diff

-- shortcut: one page at a time, as git.state follows one repository; keep a state per page if two are needed.
local ns_foot = api.nvim_create_namespace("weld_git_home_foot")
local page ---@type table?
local saved = {} -- by worktree: the room and the rows of a page that was closed

local Page = {}
Page.__index = Page

local function valid(win)
  return win and api.nvim_win_is_valid(win)
end

local function visible()
  return page and api.nvim_tabpage_is_valid(page.tab) and api.nvim_get_current_tabpage() == page.tab
end

-- Rows -------------------------------------------------------------------------------------------

local function has_id(row)
  return row and row.id ~= nil
end

--- The nearest row the cursor may be on, first in the direction of `step`.
local function snap(rows, at, step)
  for _, by in ipairs({ step, -step }) do
    local i = at
    while rows[i] do
      if has_id(rows[i]) then
        return i
      end
      i = i + by
    end
  end
  return 1
end

--- Where the cursor goes in new rows: to the row it was on, or else to the one that took its place.
local function place(rows, old, id)
  local by, first = {}, nil
  for i, row in ipairs(rows) do
    if has_id(row) then
      by[row.id] = by[row.id] or i
      first = first or (row.kind ~= "head" and i) or nil
    end
  end
  if by[id] then
    return by[id]
  end
  local at
  for i, row in ipairs(old) do
    at = at or row.id == id and i or nil
  end
  -- What was below it in its section, then what was above.
  for _, step in ipairs(at and { 1, -1 } or {}) do
    local i = at + step
    while old[i] and has_id(old[i]) and old[i].kind ~= "head" do
      if by[old[i].id] then
        return by[old[i].id]
      end
      i = i + step
    end
  end
  return first or snap(rows, 1, 1)
end

--- The rows of the section a title stands for.
function Page:section(title)
  local out, inside = {}, false
  for _, row in ipairs(self.rows) do
    if row.kind == "head" then
      inside = row.id == title.id
    elseif inside and has_id(row) then
      out[#out + 1] = row
    end
  end
  return out
end

function Page:current()
  return valid(self.win) and self.rows[api.nvim_win_get_cursor(self.win)[1]] or nil
end

--- The rows a key is for: the selection, as many as the count says, or the section of a title.
function Page:selected(count)
  local first = api.nvim_win_get_cursor(self.win)[1]
  local last = first + math.max(count or 1, 1) - 1
  if api.nvim_get_current_win() == self.win and fn.mode():find("^[vV\22]") then
    first, last = math.min(first, fn.line("v")), math.max(first, fn.line("v"))
  elseif first == last and self.rows[first] and self.rows[first].kind == "head" then
    return self:section(self.rows[first])
  end
  return vim.tbl_filter(function(row)
    return has_id(row) and row.kind ~= "head"
  end, vim.list_slice(self.rows, first, last))
end

-- Drawing ----------------------------------------------------------------------------------------

local HINTS = {
  file = { { "s", "stage" }, { "x", "discard" }, { "c", "commit" } },
  conflict = { { "⏎", "solve" }, { "x", "take a side" }, { "s", "it is solved" } },
  staged = { { "u", "unstage" }, { "c", "commit" }, { "x", "discard" } },
  drilled = { { "⏎", "open" }, { "^o", "back" } },
  commit = { { "⏎", "files" }, { "J", "join" }, { "R", "reword" }, { "x", "drop" }, { "u", "undo" } },
  branch = { { "⏎", "switch" }, { "R", "rename" }, { "x", "delete" }, { "b", "new" } },
  remote = { { "⏎", "switch" }, { "x", "delete" } },
  tag = { { "⏎", "switch" }, { "x", "delete" } },
  stash = { { "⏎", "files" }, { "Z", "apply" }, { "R", "rename" }, { "x", "drop" } },
  tree = { { "⏎", "go there" }, { "x", "remove" }, { "w", "new" } },
  pr = { { "⏎", "review, merge" }, { "gx", "browser" } },
  state = { { "⏎", "go on or abort" } },
  diff = { { "s", "stage hunk" }, { "V s", "lines" }, { "x", "discard" }, { "tab", "back" } },
  diff_staged = { { "u", "unstage hunk" }, { "V u", "lines" }, { "x", "discard" }, { "tab", "back" } },
  reading = { { "}", "next hunk" }, { "⏎", "open" }, { "tab", "back" } },
}

--- The keys that matter now, as many as fit, in a quiet line at the bottom left of the page.
function Page:hints()
  local win = self.pane.win
  if not valid(win) then
    return
  end
  require("weld.statusline").air()
  local row = self:current()
  local kind = row and row.kind
  local item = row and row.item
  if api.nvim_get_current_win() == win then
    local section = item and item.section
    kind = section == "staged" and "diff_staged" or section and "diff" or "reading"
  elseif item then
    kind = item.section == "staged" and "staged" or item.diff and "drilled" or git.is_unmerged(item.mode) and "conflict" or "file"
  elseif kind == "head" then
    kind = ({ staged = "staged", changes = "file" })[row.head]
  end
  local room = api.nvim_win_get_width(win) - 4
  local text, spans = "  ", {}
  local hints = {}
  for _, hint in ipairs(vim.list_extend(vim.list_slice(HINTS[kind] or {}), { { "g?", "keys" } })) do
    local used = look.width_of(hint[1] .. hint[2]) + 4
    if used <= room or hint[1] == "g?" and #hints > 0 then
      if used > room then
        table.remove(hints)
      end
      hints[#hints + 1] = hint
      room = room - used
    end
  end
  for _, hint in ipairs(hints) do
    spans[#spans + 1] = { #text, #text + #hint[1], "WeldMuted" }
    text = text .. hint[1] .. " "
    spans[#spans + 1] = { #text, #text + #hint[2], "WeldFaint" }
    text = text .. hint[2] .. "   "
  end
  local buf = valid(self.foot) and api.nvim_win_get_buf(self.foot) or api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, { "", text })
  for _, span in ipairs(spans) do
    api.nvim_buf_set_extmark(buf, ns_foot, 1, span[1], { end_col = span[2], hl_group = span[3] })
  end
  local config = {
    relative = "win", win = win, anchor = "SW", row = api.nvim_win_get_height(win), col = 0,
    width = api.nvim_win_get_width(win), height = 2, focusable = false, zindex = 20,
  }
  if valid(self.foot) then
    api.nvim_win_set_config(self.foot, config)
  else
    vim.bo[buf].bufhidden = "wipe"
    self.foot = api.nvim_open_win(buf, false, vim.tbl_extend("error", config, { style = "minimal", noautocmd = true }))
    api.nvim_set_option_value("winhighlight", "NormalFloat:Normal", { win = self.foot })
    api.nvim_set_option_value("winbar", "", { win = self.foot, scope = "local" })
  end
end

--- Read and draw what the cursor is on; at once, or when it rests for a moment.
function Page:preview(at_once)
  local row = self:current()
  self.asked = (self.asked or 0) + 1
  local asked = self.asked
  local function go()
    if page ~= self or self.asked ~= asked or not has_id(row) then
      return
    end
    async(function()
      rooms.preview(row, function(doc)
        if page == self and self.asked == asked and api.nvim_buf_is_valid(self.pane.buf) then
          show.show(self.pane, doc)
          self:hints()
        end
      end, self)
    end)
  end
  if at_once then
    go()
  else
    vim.defer_fn(go, 30)
  end
end

--- The same rows, for another width or other colors.
function Page:paint()
  if #self.rows > 0 then
    look.draw(self.sheet, self.rows)
    self:hints()
  end
end

--- Draw the list. at: the row for the cursor, instead of the one it was on
function Page:draw(at)
  if not valid(self.win) then
    return
  end
  local old, id = self.rows, self.ids[self:where()]
  local room = rooms.rooms[self.room]
  local data = self.data[self.room]
  if self.drill then
    self.rows = rooms.drill(self.drill)
  elseif data == nil then
    self.rows = { { { room.slow and "Asking GitHub…" or "Reading…", "WeldFaint" }, plain = true } }
  else
    self.rows = room.rows(data, self)
  end
  look.draw(self.sheet, self.rows)
  local row = at and snap(self.rows, math.min(math.max(at, 1), #self.rows), 1) or place(self.rows, old, id)
  api.nvim_win_set_cursor(self.win, { row, 0 })
  self.last = row
  look.settle(self.sheet)
  if self:current() and self:current().id then
    self.ids[self:where()] = self:current().id
  end
end

--- What the remembered row belongs to: a room, or the files of a commit.
function Page:where()
  return self.drill and self.drill.oid or self.room
end

-- Reading ----------------------------------------------------------------------------------------

--- Read the repository and draw again; waits for it, in a task.
function Page:reload(at)
  if self.loading then
    self.again = true
    return Repo.await(function(resume)
      table.insert(self.waiting, resume)
    end)
  end
  self.loading, self.stale = true, false
  local ok, err = xpcall(function()
    repeat
      self.again = false
      if not self.fresh then
        self.read_at = vim.uv.hrtime()
        git.refresh()
      end
      self.fresh = false
      local name = self.room
      local room = rooms.rooms[name]
      local function partial(data)
        self.data[name] = data
        if page == self and self.room == name then
          self:draw()
          self:preview(true)
          vim.cmd.redrawtabline()
        end
      end
      local data = room.load(self, partial)
      if page ~= self then
        break
      end
      self.data[name] = data
      if self.room == name then
        self:draw(at)
        self:preview(true)
      end
      vim.cmd.redrawtabline()
    until not self.again
  end, debug.traceback)
  self.loading = false
  if not ok then
    git.error(err)
  end
  vim.cmd("silent! checktime")
  git.event("StatusRefreshed")
  local waiting = self.waiting
  self.waiting = {}
  for _, resume in ipairs(waiting) do
    resume()
  end
end

--- Read the repository again, when somebody is looking; otherwise once they come back.
function M.refresh()
  if not page then
    vim.cmd("silent! checktime")
  elseif visible() then
    async(function()
      page:reload()
    end)
  else
    page.stale = true
  end
end

function M.focus()
  if page and valid(page.win) then
    api.nvim_set_current_win(page.win)
  end
end

function M.is_open()
  return page ~= nil
end

--- One action after the other: each finds the list as the one before left it. fn returns false when nothing changed.
local queue, busy = {}, false
local function perform(action)
  queue[#queue + 1] = action
  if busy then
    return
  end
  busy = true
  async(function()
    while queue[1] do
      local ok, changed = xpcall(table.remove(queue, 1), debug.traceback)
      if not ok then
        git.error(changed)
      elseif changed ~= false and page then
        page:reload(type(changed) == "number" and changed or nil)
      end
    end
    busy = false
  end)
end

-- Rooms ------------------------------------------------------------------------------------------

function Page:enter(name)
  if name ~= "Commits" then
    self.log = nil
  end
  self.drill = nil
  self.room = name
  vim.cmd.redrawtabline()
  if self.data[name] ~= nil then
    self:draw()
    self:preview(true)
  else
    -- What was there stays a moment more: most of the time the new list comes before anyone sees an empty one.
    vim.defer_fn(function()
      if page == self and self.room == name and self.data[name] == nil then
        self:draw()
      end
    end, rooms.rooms[name].slow and 0 or 150)
  end
  M.refresh()
end

function Page:step_room(step)
  local at = vim.iter(ipairs(rooms.list)):find(function(_, name)
    return name == self.room
  end)
  self:enter(rooms.list[(at - 1 + step) % #rooms.list + 1])
end

--- Into the files of a commit or a stash.
function Page:drill_in(row)
  rooms.commit_doc(row)
  self.drill = row
  self:draw()
  self:preview(true)
  return false
end

function Page:back()
  if self.drill then
    self.drill = nil
    self:draw()
    self:preview(true)
  elseif self.log then
    self.log, self.data.Commits, self.wanted = nil, nil, nil
    self:enter("Commits")
  end
end

-- Files ------------------------------------------------------------------------------------------

--- Leave the page for a file, where the user came from or, in another worktree, right here.
function Page:edit(name, line)
  local path = vim.fs.joinpath(git.state.root, name)
  if not vim.uv.fs_stat(path) then
    git.warn(name .. " is not there anymore")
    return false
  end
  local origin = self.origin
  if self.moved or not (origin and api.nvim_win_is_valid(origin)) or api.nvim_win_get_tabpage(origin) == self.tab then
    -- The tab of the page becomes the tab of the file.
    M.close(true)
  else
    M.close()
  end
  vim.cmd.edit(fn.fnameescape(path))
  if line then
    pcall(api.nvim_win_set_cursor, 0, { line, 0 })
    vim.cmd("normal! zz")
  end
  return false
end

--- Solve the conflicts of a file, or of all, with the three sides in view.
local function resolve(name)
  if name then
    page.resolving = name
  end
  require("weld.diffview").open(name and { "--selected-file=" .. name } or {}, git.state.root)
  return false
end

local function targets(rows)
  return vim.tbl_map(function(row)
    return { section = row.item.section, item = row.item }
  end, rows)
end

local function stage(list)
  local any, conflict = changes.stage(list)
  if conflict then
    git.info("Solve the conflicts of " .. conflict .. " first; it is staged when you come back")
    return resolve(conflict)
  end
  return any
end

local function rename_file(rows)
  local item = rows[1].item
  local name = ask.input("Move to", { default = item.name, completion = "file" })
  if not name or name == item.name then
    return false
  elseif item.section == "untracked" then
    fn.mkdir(vim.fs.dirname(vim.fs.joinpath(git.state.root, name)), "p")
    local ok, err = vim.uv.fs_rename(item.path, vim.fs.joinpath(git.state.root, name))
    if not ok then
      git.error(err)
    end
  else
    fn.mkdir(vim.fs.dirname(vim.fs.joinpath(git.state.root, name)), "p")
    local ok, r = git.try({ "mv", item.name, name })
    if not ok then
      git.error(table.concat(r.stderr, "\n"))
    end
  end
end

-- What keys do, by the kind of row ---------------------------------------------------------------
-- verbs[kind][key] = {what it does, fn(rows)}; fn runs in a task and returns false when nothing changed

local function oids(rows)
  local out = {}
  for i = #rows, 1, -1 do
    out[#out + 1] = rows[i].oid
  end
  return out
end

--- Move a commit and follow it.
local function move(step)
  return function(rows)
    local at = api.nvim_win_get_cursor(page.win)[1]
    return require("weld.git.rewrite").move(rows[1].oid, step) and (git.state.rebase and true or at + step)
  end
end

local function switch(args)
  return function(rows)
    local row = rows[1]
    if row.branch.current then
      git.info("You are on it")
      return false
    elseif row.branch.tree and row.branch.tree ~= git.state.root then
      return M.go_to(row.branch.tree)
    end
    local ok, r = git.try(git.merge({ "checkout" }, args, { row.name }))
    if ok then
      git.info("Switched to " .. row.name)
    else
      git.error(table.concat(r.stderr, "\n"))
    end
  end
end

local function delete_branches(rows)
  local names = vim.tbl_map(function(row)
    return row.name
  end, rows)
  if not ask.permit(#names == 1 and ("Delete %s?"):format(names[1]) or ("Delete %d branches?"):format(#names)) then
    return false
  end
  for _, row in ipairs(rows) do
    if row.kind == "remote" then
      local remote, name = git.parse_remote_branch(row.name)
      git.try({ "push", remote, "--delete", name }, { pty = true })
    elseif row.kind == "tag" then
      git.try({ "tag", "--delete", row.name })
    elseif row.branch.current then
      git.warn("You are on " .. row.name .. ". Switch to another one first")
    elseif row.branch.tree then
      git.warn(row.name .. " is in the worktree " .. vim.fs.basename(row.branch.tree))
    else
      require("weld.neogit.views").delete_branch(row.name)
    end
  end
end

local function drop_stashes(rows)
  if not ask.permit(#rows == 1 and ('Drop the stash "%s"?'):format(rows[1].text) or ("Drop %d stashes?"):format(#rows)) then
    return false
  end
  for i = #rows, 1, -1 do -- dropping one renumbers those after it
    git.stash({ "drop", rows[i].stash })
  end
end

--- A stand-in for the picker the actions of a pull request expect.
local function pr_host()
  return {
    closed = false,
    close = function() end,
    cwd = function()
      return git.state.root
    end,
    refresh = function()
      rooms.forget_pull_requests()
      M.refresh()
    end,
  }
end

local function open_url(url)
  if url then
    vim.ui.open(url)
  else
    git.warn("This repository has no page to open")
  end
  return false
end

local function browse(kind, value)
  return function(rows)
    return open_url(git.web_url(kind, value(rows[1])))
  end
end

local commit_page = browse("commit", function(row)
  return { oid = row.oid }
end)
local tree_page = browse("tree", function(row)
  return { branch_name = row and row.name or git.state.branch }
end)

local verbs = {
  file = {
    { "s", "stage", function(rows)
      return stage(targets(rows))
    end },
    { "u", "unstage", function(rows)
      return changes.unstage(targets(rows))
    end },
    { "x", "discard", function(rows)
      return changes.discard(targets(rows))
    end },
    { "<cr>", "open", function(rows)
      local item = rows[1].item
      if git.is_unmerged(item.mode) then
        return resolve(item.name)
      end
      local hunk = page.pane.doc and page.pane.doc.id == rows[1].id and (page.pane.doc.files or {})[1]
      local first = hunk and hunk.diff.hunks[1]
      local line = first and first.disk_from
      for _, text in ipairs(first and first.lines or {}) do
        if text:find("^[+-]") then
          break
        end
        line = line + 1
      end
      return page:edit(item.name, line)
    end },
    { "R", "move or rename", rename_file },
  },
  commit = {
    { "<cr>", "files", function(rows)
      return page:drill_in(rows[1])
    end },
    { "J", "join with the one below", function(rows)
      return require("weld.git.rewrite").join(oids(rows))
    end },
    { "<a-j>", "move down", move(1) },
    { "<a-k>", "move up", move(-1) },
    { "R", "reword", function(rows)
      return require("weld.git.rewrite").reword(rows[1].oid)
    end },
    { "x", "drop", function(rows)
      return require("weld.git.rewrite").drop(oids(rows))
    end },
    { "gx", "open in the browser", commit_page },
  },
  branch = {
    { "<cr>", "switch to it", switch({}) },
    { "R", "rename", function(rows)
      local name = ask.input("Rename " .. rows[1].name .. " to", { default = rows[1].name, dashes = true })
      if not name then
        return false
      end
      local ok, r = git.try({ "branch", "--move", rows[1].name, name })
      if not ok then
        git.error(table.concat(r.stderr, "\n"))
      end
    end },
    { "x", "delete", delete_branches },
    { "gx", "open in the browser", tree_page },
  },
  remote = {
    { "<cr>", "switch to it", switch({ "--track" }) },
    { "x", "delete", delete_branches },
  },
  tag = {
    { "<cr>", "switch to it", switch({}) },
    { "x", "delete", delete_branches },
  },
  stash = {
    { "<cr>", "files", function(rows)
      return page:drill_in(rows[1])
    end },
    { "R", "rename", function(rows)
      return require("weld.neogit.popups.stash").rename(rows[1].stash)
    end },
    { "x", "drop", drop_stashes },
  },
  tree = {
    { "<cr>", "go there", function(rows)
      return M.go_to(rows[1].tree.path)
    end },
    { "x", "remove", function(rows)
      return require("weld.neogit.popups.worktree_actions").remove(rows[1].tree.path, rows[1].name)
    end },
  },
  pr = {
    { "<cr>", "checkout, review, merge", function(rows)
      require("weld.picker.source.gh").actions.gh_actions.action(pr_host(), rows[1].pr, {})
      return false
    end },
    { "gx", "open in the browser", function(rows)
      return open_url(rows[1].pr.url)
    end },
  },
  state = {
    { "<cr>", "go on or abort", function(rows)
      require("weld.neogit.popups." .. rows[1].popup)({})
      return false
    end },
  },
}

local function verb(kind, key)
  for _, v in ipairs(verbs[kind] or {}) do
    if v[1] == key then
      return v[3]
    end
  end
end

--- What `yy` copies of a row.
local function value_of(row)
  return row.kind == "file" and row.item.name or row.kind == "tree" and row.tree.path or row.kind == "pr" and row.pr.url
    or row.oid and vim.tbl_contains({ "commit", "stash" }, row.kind) and row.oid or row.name
end

local function copy(lines, kind)
  if #lines > 0 then
    fn.setreg(vim.v.register, table.concat(lines, "\n"), kind)
    api.nvim_echo({ { #lines > 1 and #lines .. " lines copied" or "Copied " .. lines[1], "WeldMuted" } }, false, {})
  end
end

-- Keys -------------------------------------------------------------------------------------------

local function leave_visual()
  if fn.mode():find("^[vV\22]") then
    vim.cmd("normal! " .. vim.keycode("<esc>"))
  end
end

local function undo(redo)
  perform(function()
    return require("weld.git.undo").run(redo)
  end)
end

local repeated ---@type function?

--- Do what a key does for the rows it is for.
function Page:act(key, count)
  local rows = self.data[self.room] ~= nil and self:selected(count) or {}
  local kind = rows[1] and rows[1].kind
  leave_visual()
  if key == "u" and not (kind == "file" and rows[1].item.section == "staged") then
    return undo()
  end
  local run = verb(kind, key)
  if not run or kind == "file" and rows[1].item.diff and key ~= "<cr>" then
    if key == "gx" then
      perform(function()
        return tree_page({})
      end)
    end
    return
  end
  if key ~= "<cr>" and key ~= "gx" then
    repeated = function()
      page:act(key, count)
    end
  end
  perform(function()
    return run(rows)
  end)
end

--- The rows of the diff that a key is for, as targets.
function Page:diff_act(key)
  local first, last = fn.line("."), fn.line("v")
  local visual = fn.mode():find("^[vV\22]") ~= nil
  if not visual then
    last = first
  end
  local parts = show.targets(self.pane, math.min(first, last), math.max(first, last), visual)
  leave_visual()
  local section = parts[1] and parts[1].section
  if key == "u" and section ~= "staged" then
    return undo()
  elseif not section then
    return
  end
  if visual then
    api.nvim_win_set_cursor(0, { math.min(first, last), 0 })
  end
  repeated = function()
    page:diff_act(key)
  end
  local list = self:current()
  perform(function()
    local done = ({ s = stage, u = changes.unstage, x = changes.discard })[key](parts)
    if done == false then
      return false
    end
    self:reload()
    local now = self:current()
    if api.nvim_get_current_win() == self.pane.win and not (now and now.item and list and now.kind == list.kind) then
      M.focus() -- there is nothing left to go through
    end
    return false
  end)
end

function Page:open_at_cursor()
  local what = self.pane.map[fn.line(".")]
  local row = self:current()
  if what then
    local name = what.file.item and what.file.item.name or what.file.diff.file:gsub("^.* %-> ", "")
    perform(function()
      return self:edit(name, what.line)
    end)
  elseif row and row.kind == "pr" then
    self:act("<cr>")
  end
end

--- What the cursor or the selection offers to a menu.
local function env_of(name, rows)
  local row = rows[1]
  local kind = row and row.kind
  if name == "ignore" then
    return { paths = kind == "file" and vim.tbl_map(value_of, rows) or {} }
  elseif name == "diff" then
    if kind == "file" and row.item.diff then
      return { section = "log", item = page.drill.oid }
    elseif kind == "file" then
      return { section = row.item.section, item = row.item.name }
    elseif kind == "commit" and #rows > 1 then
      local list = oids(rows)
      return { section = "log", item = git.merge({ list[1] .. "~1" }, list) }
    elseif kind == "commit" or kind == "stash" then
      return { section = kind == "stash" and "stashes" or "log", item = row.oid }
    end
    return row and row.branch and { section = "branch", item = row.name } or {}
  elseif kind == "commit" then
    local list = oids(rows)
    return { commits = list, commit = list[1] }
  elseif kind == "stash" then
    return { stash = row.stash, commits = { row.oid }, commit = row.oid }
  elseif row and row.branch then
    return { ref = row.name, suggested = kind == "remote" and row.name:gsub("^[^/]*/", "") or nil, commits = { row.oid }, commit = row.oid }
  elseif page.drill then
    return { commits = { page.drill.oid }, commit = page.drill.oid }
  end
  return {}
end

local MENUS = {
  { "c", "commit", "Commit" }, { "p", "pull", "Pull" }, { "P", "push", "Push" }, { "f", "fetch", "Fetch" }, { "b", "branch", "Branch" },
  { "m", "merge", "Merge" }, { "r", "rebase", "Rebase" }, { "X", "reset", "Reset" }, { "Z", "stash", "Stash" },
  { "A", "cherry_pick", "Cherry-pick" }, { "-", "revert", "Revert" }, { "d", "diff", "Diff, side by side" }, { "l", "log", "Log" },
  { "t", "tag", "Tag" }, { "w", "worktree", "Worktree" }, { "B", "bisect", "Bisect" }, { "M", "remote", "Remotes" }, { "i", "ignore", "Ignore" },
}
local GO = { { "gs", "Changes" }, { "gb", "Branches" }, { "gl", "Commits" }, { "gS", "Stash" }, { "gw", "Trees" }, { "gp", "PRs" } }

function Page:menu(name)
  local rows = valid(self.win) and self:selected(1) or {}
  leave_visual()
  require("weld.neogit.views").popup(name, env_of(name, rows))
end

--- Every key, and what it does here. Picking one does it.
function Page:help()
  local rows = self:selected(1)
  local row = rows[1]
  local kind = row and row.kind
  local function run(key)
    return function()
      vim.schedule(function()
        if page then
          M.focus()
          api.nvim_feedkeys(vim.keycode(key), "m", false)
        end
      end)
    end
  end
  local function list(title, keys)
    local out = { title }
    for _, key in ipairs(keys) do
      out[#out + 1] = { key[1], key[3] or key[2], run(key[1]) }
    end
    return out
  end
  local here = {}
  for _, v in ipairs(kind and not (row.item and row.item.diff and kind == "file") and verbs[kind] or {}) do
    here[#here + 1] = { v[1], v[2] }
  end
  vim.list_extend(here, { { "yy", "copy" }, { ".", "do it again" }, { "u", kind == "file" and "unstage, or undo" or "undo in git" }, { "<c-r>", "redo in git" } })
  local seen = {}
  here = vim.tbl_filter(function(key)
    local new = not seen[key[1]]
    seen[key[1]] = true
    return new
  end, here)
  local half = math.ceil(#MENUS / 2)
  async(function()
    require("weld.neogit.popup").open({
      name = "NeogitHelpPopup",
      highlight = {},
      actions = {
        list("Here", here),
        list("Everywhere", vim.list_extend(vim.list_slice(GO), {
          { "H", "list before" }, { "L", "list after" }, { "<tab>", "to the diff and back" }, { "S", "stage all" }, { "U", "unstage all" },
          { "$", "what git was told" }, { "q", "close" },
        })),
        list("Menus", vim.list_slice(MENUS, 1, half)),
        list("", vim.list_slice(MENUS, half + 1)),
      },
    })
  end)
end

local function page_maps(buf)
  local function map(modes, lhs, run, desc)
    vim.keymap.set(modes, lhs, function()
      if page then
        run(page)
      end
    end, { buffer = buf, silent = true, nowait = #lhs == 1 or lhs:find("^<") ~= nil, desc = desc })
  end
  for _, go in ipairs(GO) do
    map("n", go[1], function(p)
      p:enter(go[2])
    end, go[2])
  end
  for _, menu in ipairs(MENUS) do
    map({ "n", "x" }, menu[1], function(p)
      p:menu(menu[2])
    end, menu[3] .. "…")
  end
  map("n", "H", function(p)
    p:step_room(-1)
  end, "List before")
  map("n", "L", function(p)
    p:step_room(1)
  end, "List after")
  map("n", "<c-r>", function()
    undo(true)
  end, "Redo in git")
  map("n", ".", function()
    if repeated then
      repeated()
    end
  end, "Do it again")
  map("n", "S", function()
    perform(changes.stage_all)
  end, "Stage all")
  map("n", "U", function()
    perform(changes.unstage_all)
  end, "Unstage all")
  map("n", "$", function()
    require("weld.neogit.views").history()
  end, "What git was told")
  map("n", "q", function()
    M.close()
  end, "Close")
  for _, key in ipairs({ "g?", "?" }) do
    map("n", key, function(p)
      p:help()
    end, "Keys")
  end
  return map
end

local function list_maps(buf)
  local map = page_maps(buf)
  local named = {}
  for _, list in pairs(verbs) do
    for _, v in ipairs(list) do
      named[v[1]] = named[v[1]] and named[v[1]] ~= v[2] and "" or v[2]
    end
  end
  for key, desc in pairs(named) do
    map({ "n", "x" }, key, function(p)
      p:act(key, vim.v.count1)
    end, desc ~= "" and desc or nil)
  end
  map("n", "gf", function(p)
    p:act("<cr>", 1)
  end, "Open")
  map("n", "<2-LeftMouse>", function(p)
    p:act("<cr>", 1)
  end, "Open")
  map("n", "<tab>", function(p)
    api.nvim_set_current_win(p.pane.win)
  end, "To the diff")
  for _, key in ipairs({ "<c-o>", "<bs>" }) do
    map("n", key, function(p)
      p:back()
    end, "Back")
  end
  for key, scroll in pairs({ ["<c-f>"] = "<c-d>", ["<c-b>"] = "<c-u>" }) do
    map("n", key, function(p)
      api.nvim_win_call(p.pane.win, function()
        vim.cmd("normal! " .. vim.keycode(scroll))
      end)
    end, "Scroll the diff")
  end
  for key, step in pairs({ ["}"] = 1, ["{"] = -1 }) do
    map({ "n", "x" }, key, function(p)
      local at = api.nvim_win_get_cursor(p.win)[1] + step
      while p.rows[at] and p.rows[at].kind ~= "head" and p.rows[at].kind ~= "state" do
        at = at + step
      end
      if p.rows[at] then
        api.nvim_win_set_cursor(p.win, { at, 0 })
      end
    end, step > 0 and "Next section" or "Section before")
  end
  map("n", "v", function()
    vim.cmd("normal! V")
  end, "Select rows")
  local function yank(p, count)
    local rows = p:selected(count)
    leave_visual()
    copy(vim.tbl_map(value_of, rows), #rows > 1 and "V" or "v")
  end
  map("n", "yy", function(p)
    yank(p, vim.v.count1)
  end, "Copy")
  map("x", "y", yank, "Copy")
end

local function diff_maps(buf)
  local map = page_maps(buf)
  for key, desc in pairs({ s = "Stage", u = "Unstage, or undo in git", x = "Discard" }) do
    map({ "n", "x" }, key, function(p)
      p:diff_act(key)
    end, desc)
  end
  for _, key in ipairs({ "<cr>", "gf" }) do
    map("n", key, function(p)
      local what = p.pane.map[fn.line(".")]
      if what and what.message then
        return show.toggle(p.pane)
      end
      p:open_at_cursor()
    end, "Open the file here")
  end
  map("n", "za", function(p)
    show.toggle(p.pane)
  end, "Show or hide the message")
  map("n", "<tab>", M.focus, "To the list")
  for key, step in pairs({ ["}"] = 1, ["{"] = -1, ["]c"] = 1, ["[c"] = -1, ["]h"] = 1, ["[h"] = -1 }) do
    map({ "n", "x" }, key, function(p)
      for _ = 1, vim.v.count1 do
        local row = show.hunk_row(p.pane, fn.line("."), step)
        if row then
          api.nvim_win_set_cursor(0, { row, 0 })
        end
      end
    end, step > 0 and "Next hunk" or "Hunk before")
  end
  map("n", "yy", function(p)
    local row = fn.line(".")
    copy(show.code(p.pane, row, row + vim.v.count1 - 1), "V")
  end, "Copy the code")
  map("x", "y", function(p)
    if fn.mode() == "V" then
      local first, last = fn.line("v"), fn.line(".")
      leave_visual()
      copy(show.code(p.pane, math.min(first, last), math.max(first, last)), "V")
    else
      vim.cmd('normal! "' .. vim.v.register .. "y")
    end
  end, "Copy the code")
end

-- The page itself --------------------------------------------------------------------------------

--- Watch the repository git.state points to, in place of the one before.
function Page:attach()
  self:detach()
  self.root = git.state.root
  local before = saved[self.root] or {}
  self.room, self.ids = before.room or "Changes", before.ids or {}
  self.rows, self.data, self.big, self.drill, self.log, self.wanted = {}, {}, {}, nil, nil, nil
  local repo = Repo.get(self.root)
  if repo then
    self.read_at = 0
    local stop = repo:on_update(function()
      -- What an action here changed was read right after it: only something newer is worth another look.
      if repo.event_at > self.read_at then
        M.refresh()
      end
    end)
    self.unwatch = function()
      stop()
      repo:unref()
    end
  end
end

function Page:detach()
  if self.root then
    saved[self.root] = { room = self.room, ids = self.ids }
  end
  if self.unwatch then
    self.unwatch()
    self.unwatch = nil
  end
end

--- Put the list at the right, or under the diff where there is no room.
function Page:layout()
  local side = vim.o.columns < NARROW and "below" or "right"
  local size = side == "right" and math.min(math.max(math.floor(vim.o.columns * 0.42), 50), 76) or math.floor(vim.o.lines * 0.45)
  if self.sheet.side ~= side or not valid(self.win) then
    self.sheet.side = side
    if valid(self.win) then
      api.nvim_win_set_config(self.win, { split = side, win = self.pane.win })
    else
      self.win = api.nvim_open_win(self.list, true, { split = side, win = self.pane.win })
    end
    look.dress(self.sheet, self.win)
  end
  if side == "right" then
    api.nvim_win_set_width(self.win, size)
  else
    api.nvim_win_set_height(self.win, size)
  end
end

local function scratch(name, filetype)
  local buf = api.nvim_create_buf(false, true)
  pcall(api.nvim_buf_set_name, buf, name)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = false
  vim.b[buf].completion = false
  return buf, function()
    vim.bo[buf].filetype = filetype
  end
end

local function build(o)
  local self = setmetatable({ rows = {}, ids = {}, waiting = {}, origin = api.nvim_get_current_win(), alone = o.alone }, Page)
  local pane_buf, name_pane = scratch("weld-git://diff", "WeldGitDiff")
  local list, name_list = scratch("weld-git://list", "WeldGit")
  self.list, self.pane = list, { buf = pane_buf, map = {} }
  if o.alone then
    api.nvim_win_set_buf(0, pane_buf)
  else
    vim.cmd("tab sbuffer " .. pane_buf)
  end
  self.tab, self.pane.win = api.nvim_get_current_tabpage(), api.nvim_get_current_win()
  for name, value in pairs({
    number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", statuscolumn = "", colorcolumn = "", wrap = false,
    list = true, spell = false, cursorline = false, foldenable = false, statusline = " ", fillchars = "eob: ,stl: ,stlnc: ,vert: ",
    winhighlight = "WinBar:Normal,WinBarNC:Normal,StatusLine:Normal,StatusLineNC:Normal,"
      .. "SnacksDiffAdd:WeldGitDiffAdd,SnacksDiffDelete:WeldGitDiffDelete",
    winbar = " ", listchars = "extends:\u{203a},precedes:\u{2039},tab:  ",
  }) do
    api.nvim_set_option_value(name, value, { win = self.pane.win, scope = "local" })
  end
  self.sheet = look.sheet(list, "right", function()
    self:paint()
  end)
  self.sheet.side, self.sheet.page = nil, true
  self:layout()
  list_maps(list)
  diff_maps(pane_buf)
  name_pane()
  name_list()

  self.group = api.nvim_create_augroup("weld_git_home", { clear = true })
  local function on(event, opts, callback)
    api.nvim_create_autocmd(event, vim.tbl_extend("force", opts, { group = self.group, callback = callback }))
  end
  on("CursorMoved", { buffer = list }, function()
    local at = api.nvim_win_get_cursor(self.win)[1]
    local row = snap(self.rows, at, at >= (self.last or 1) and 1 or -1)
    if row ~= at then
      api.nvim_win_set_cursor(self.win, { row, 0 })
    end
    if row == self.last then
      return
    end
    self.last = row
    if self.rows[row] and self.rows[row].id then
      self.ids[self:where()] = self.rows[row].id
      self:preview()
    end
    local data = self.data.Commits
    if self.room == "Commits" and not self.drill and data and data.more and row > #self.rows - 30 and not self.loading then
      rooms.rooms.Commits.extend(self)
      M.refresh()
    end
  end)
  on({ "WinEnter", "BufEnter" }, {}, vim.schedule_wrap(function()
    if page == self and visible() then
      self:hints()
      if self.resolving then
        self:resolved()
      elseif self.stale then
        M.refresh()
      end
    end
  end))
  -- the bar of the hunk follows the cursor
  on({ "CursorMoved", "WinEnter", "WinLeave" }, { buffer = pane_buf }, function()
    if valid(self.pane.win) then
      api.nvim__redraw({ win = self.pane.win, valid = false })
    end
  end)
  on({ "BufWritePost", "ShellCmdPost", "VimResume", "FocusGained" }, {}, M.refresh)
  on("VimResized", {}, vim.schedule_wrap(function()
    if page == self and valid(self.pane.win) then
      self:layout()
      self:paint()
    end
  end))
  on("WinClosed", {}, function(ev)
    local win = tonumber(ev.match)
    if win == self.win or win == self.pane.win then
      vim.schedule(function()
        if page == self then
          M.close()
        end
      end)
    end
  end)
  on("User", { pattern = "PersistenceSavePre" }, function()
    M.close() -- a session can't bring it back
  end)
  return self
end

--- Back from solving conflicts: what is solved is staged.
function Page:resolved()
  local name = self.resolving
  self.resolving = nil
  perform(function()
    if not changes.conflicted(name) then
      git.try({ "add", "--", name })
    end
  end)
end

--- stay: keep the tab, for a file
function M.close(stay)
  local self = page
  if not self then
    return
  end
  page = nil
  self:detach()
  api.nvim_del_augroup_by_id(self.group)
  local function drop(win)
    if valid(win) then
      pcall(api.nvim_win_close, win, true)
    end
  end
  drop(self.foot)
  if self.alone and not stay then
    vim.cmd("confirm qall")
    return
  end
  if stay or #api.nvim_list_tabpages() == 1 then
    if not valid(self.pane.win) then
      api.nvim_set_current_win(self.win)
      vim.cmd("leftabove vnew")
      self.pane.win = api.nvim_get_current_win()
    end
    api.nvim_set_current_win(self.pane.win)
    drop(self.win)
    local before = fn.bufnr("#")
    if before > 0 and vim.bo[before].buflisted then
      vim.cmd.buffer(before)
    else
      vim.cmd.enew()
    end
    return
  end
  local origin = self.origin
  if valid(self.win) or valid(self.pane.win) then
    pcall(vim.cmd.tabclose, api.nvim_tabpage_get_number(self.tab))
  end
  if origin and valid(origin) then
    api.nvim_set_current_win(origin)
  end
end

--- Open the page, or go to the one that is open. o: cwd, room, log {title, fetch}, alone (Neovim was started for it)
--- Runs in a task, after git.open().
function M.open(o)
  o = o or {}
  if page and page.root ~= git.state.root then
    page:attach()
  elseif not page then
    git.refresh() -- first, so that the page comes up whole
    if page then
      return -- somebody was faster
    end
    page = build(o)
    page:attach()
    page.fresh = true
  end
  local self = page
  if not visible() then
    api.nvim_set_current_tabpage(self.tab)
  end
  M.focus()
  if o.room == "PRs" and self.all ~= o.all then
    self.all, self.data.PRs = o.all, nil
  end
  if o.log then
    self.log, self.data.Commits, self.wanted = o.log, nil, nil
    self.ids.Commits = nil
  end
  self:enter(o.log and "Commits" or o.room or self.room)
end

--- Show the commits a menu asked for. fetch(count) runs in a task.
function M.show_log(title, fetch)
  if page and git.state then
    M.open({ log = { title = title, fetch = fetch } })
  end
end

--- Another worktree, in the same page.
function M.go_to(path)
  if not vim.uv.fs_stat(path) then
    git.warn(path .. " is not there anymore")
    return false
  elseif not git.open(path) then
    git.error(path .. " is not a repository")
    return false
  end
  M.open()
  page.moved = true
  vim.cmd.tcd(fn.fnameescape(path))
  return false
end

--- For the island: the rooms and the branch, when the page is on screen.
function M.island()
  local s = git.state
  if not visible() or not s then
    return
  end
  local remote = s.push or s.upstream or {}
  return {
    rooms = rooms.list, room = page.room, branch = s.branch or s.oid and s.oid:sub(1, 7) or s.head or "",
    ahead = #(remote.unmerged or {}), behind = #((s.upstream or {}).unpulled or {}),
  }
end

return M
