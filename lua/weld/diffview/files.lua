-- :DiffviewOpen: the files that differ between two revisions, the index or the working tree.
local M = {}

local dv = require("weld.diffview.git")
local async = require("weld.git.repo").async
local ui = require("weld.diffview.view")

local Files = setmetatable({}, { __index = ui.View })
Files.__index = Files

local sections = {
  { "conflicting", "Conflicts" }, { "working", "Changes" }, { "staged", "Staged changes" },
}

-- Panel --------------------------------------------------------------------------------------

--- Directories (first) and files as a sorted tree.
local function tree(files, flatten)
  local root = { dirs = {}, files = {} }
  for _, file in ipairs(files) do
    local node, path = root, nil
    for part in (vim.fs.dirname(file.path) .. "/"):gmatch("([^/]+)/") do
      if part ~= "." then
        path = path and path .. "/" .. part or part
        node.dirs[part] = node.dirs[part] or { dirs = {}, files = {}, name = part, path = path, kind = file.kind, all = {} }
        node = node.dirs[part]
        table.insert(node.all, file)
      end
    end
    table.insert(node.files, file)
  end
  local function by(name)
    return function(x, y)
      return name(x):lower() < name(y):lower()
    end
  end
  local function sort(node)
    local dirs = vim.tbl_values(node.dirs)
    for i, dir in ipairs(dirs) do
      local name = dir.name
      while flatten and #dir.files == 0 and vim.tbl_count(dir.dirs) == 1 do
        dir = select(2, next(dir.dirs))
        name = name .. "/" .. dir.name
      end
      dir.name = name
      dirs[i] = dir
      sort(dir)
    end
    table.sort(dirs, by(function(d)
      return d.name
    end))
    table.sort(node.files, by(function(f)
      return vim.fs.basename(f.path)
    end))
    node.dirs = dirs
  end
  sort(root)
  return root
end

local function dir_key(dir)
  return dir.kind .. ":" .. dir.path
end

--- The files in the order the panel shows them, also those in closed folders.
function Files:files()
  local out = {}
  local function visit(node)
    for _, dir in ipairs(node.dirs) do
      visit(dir)
    end
    vim.list_extend(out, node.files)
  end
  for _, section in ipairs(sections) do
    local files = self.changed[section[1]]
    if self.as_list then
      vim.list_extend(out, files)
    else
      visit(tree(files, self.flatten))
    end
  end
  return out
end

function Files:panel_lines()
  local lines = {
    { { ui.shorten(vim.fn.fnamemodify(self.repo.toplevel, ":~"), 29), "DiffviewFilePanelRootPath" } },
    { { "Help: ", "DiffviewFilePanelPath" }, { "g?", "DiffviewFilePanelCounter" } },
    {},
  }
  local function add_file(file, depth)
    local line = { { file.status .. " ", ui.status_hl(file.status) } }
    if depth then
      line[2] = { ("  "):rep(depth + 1) }
    end
    vim.list_extend(line, self:file_segments(file, file == self.entry))
    if file.kind == "conflicting" then
      local left = self.conflicts[file.path]
      line[#line + 1] = {
        " " .. (left == 0 and "✓" or left or "!"),
        left == 0 and "DiffviewFilePanelInsertions" or "DiffviewFilePanelConflicts",
      }
    end
    if not depth and file.path:find("/") then
      line[#line + 1] = { " " .. vim.fs.dirname(file.path), "DiffviewFilePanelPath" }
    end
    line.item = file
    lines[#lines + 1] = line
  end
  local function add_node(node, depth)
    for _, dir in ipairs(node.dirs) do
      local closed, status = self.closed[dir_key(dir)], dir.all[1].status
      for _, file in ipairs(dir.all) do
        status = file.status == status and status or "M"
      end
      lines[#lines + 1] = {
        { closed and status .. " " or "  ", ui.status_hl(status) },
        { ("  "):rep(depth) },
        { closed and "" or "", "DiffviewNonText" },
        { closed and "  " or "  ", "DiffviewFolderSign" },
        { dir.name, "DiffviewFolderName" },
        item = dir,
      }
      if not closed then
        add_node(dir, depth + 1)
      end
    end
    for _, file in ipairs(node.files) do
      add_file(file, depth)
    end
  end
  local others = #self.changed.conflicting + #self.changed.staged > 0
  for _, section in ipairs(sections) do
    local files = self.changed[section[1]]
    if #files > 0 or section[1] == "working" and not others then
      lines[#lines + 1] = {
        { section[2] .. " ", "DiffviewFilePanelTitle" }, { "(" .. #files .. ")", "DiffviewFilePanelCounter" },
      }
      if self.as_list then
        vim.iter(files):each(add_file)
      else
        add_node(tree(files, self.flatten), 0)
      end
      lines[#lines + 1] = {}
    end
  end
  if self.shown_rev or #self.paths > 0 then
    lines[#lines + 1] = { { "Showing changes for:", "DiffviewFilePanelTitle" } }
    for _, name in ipairs(vim.list_extend({ self.shown_rev }, self.paths)) do
      lines[#lines + 1] = { { ui.shorten(name, 30), "DiffviewFilePanelPath" } }
    end
  end
  return lines
end

--- The file the keys work on: under the panel's cursor, or else the open one.
function Files:file()
  if not self:in_panel() then
    return self.entry
  end
  local item = self:item()
  return item and not item.all and item or nil
end

function Files:log_range()
  if self.left == ":0" then
    return
  end
  return (self.left == "LOCAL" and "HEAD" or self.left) .. ".." .. (#self.right < 40 and "HEAD" or self.right)
end

-- Files --------------------------------------------------------------------------------------

--- Open the diff of a file. keep: leave the panel's cursor when the user is in the panel
function Files:select(file, keep)
  for path in vim.fs.parents(file.path) do
    self.closed[file.kind .. ":" .. path] = nil
  end
  self:show(file)
  if not (keep and self:in_panel()) then
    self:reveal(file)
  end
end

--- Open the diff n files further, around the ends.
function Files:step(n, keep)
  local files = self:files()
  if #files == 0 then
    return
  end
  local at = 0
  for i, file in ipairs(files) do
    at = file == self.entry and i or at
  end
  if #files > 1 or at == 0 then
    self:select(files[at == 0 and 1 or (at + n - 1) % #files + 1], keep)
  end
end

function Files:open_item(item)
  if item.all then
    self.closed[dir_key(item)] = not self.closed[dir_key(item)] or nil
    self:render()
  else
    self:select(item, true)
  end
end

--- Read the changes again and keep showing the open file. done runs after it.
function Files:refresh(done)
  if self.refreshing then
    self.again = true
    return
  end
  self.refreshing = true
  async(function()
    if self.tracks_head then
      self.left = self.repo.head_oid
    end
    local before = self:files()
    -- Not while the index is written here: a file on its way to the other section would be in none.
    local changed = self.repo:lock(function()
      return dv.files(self)
    end)
    if #changed.conflicting > 0 then
      self.titles = dv.merge_titles(self.repo)
    end
    self.refreshing = false
    if not vim.api.nvim_tabpage_is_valid(self.tab) then
      return
    end
    self.changed = changed
    local files, open = self:files(), nil
    local function find(kind, path)
      return vim.iter(files):find(function(f)
        return f.kind == kind and f.path == path
      end)
    end
    local first = not self.initialized
    self.initialized = true
    if self.entry and not first then
      open = find(self.entry.kind, self.entry.path)
      if not open then -- gone: where it went, or the one before it
        local gone = false
        open = vim.iter(files):find(function(f)
          return f.path == self.entry.path
        end)
        for i = #before, 1, -1 do
          open = open or gone and find(before[i].kind, before[i].path)
          gone = gone or before[i] == self.entry
        end
      end
    elseif self.selected then
      open = vim.iter(files):find(function(f)
        return f.path == self.selected
      end)
    end
    open = open or files[1]
    local old = self.entry
    if not open then
      self:show({ sides = {}, kind = "none" })
    elseif old and not first and vim.deep_equal(old.sides, open.sides) and old.kind == open.kind then
      self.entry = open
      self:render()
      if self.undo then
        self:announce()
      end
    else
      self:show(open)
    end
    self:walk(0)
    if first and open then
      self:reveal(open)
    end
    if done then
      done()
    end
    if self.again then
      self.again = nil
      self:refresh()
    end
  end)
end

--- The repository or a file changed.
function Files:outdated()
  self:refresh()
end

-- Actions ------------------------------------------------------------------------------------

--- Run fn(repo) on the index, then read the changes again.
local function change(view, fn, failure)
  async(function()
    local err = view.repo:lock(function()
      return fn(view.repo)
    end)
    if err then
      dv.error(failure .. "\n" .. err)
      return
    end
    view:refresh(function()
      if view.entry then
        view:reveal(view.entry)
      end
    end)
  end)
end

local function toggle_stage(view)
  local item = view.entry
  if view:in_panel() then
    item = view:item()
  end
  if not (item and item.path and view.left == ":0" and view.right == "LOCAL") then
    return
  end
  -- Move on first, so the next file is open when this one leaves the section.
  if item.all then
    local files, last = view:files(), 0
    for i, file in ipairs(files) do
      last = vim.tbl_contains(item.all, file) and i or last
    end
    view:select(files[last % #files + 1])
  else
    view.entry = item
    view:step(1, true)
  end
  change(view, function(repo)
    return (item.kind == "staged" and dv.unstage or dv.add)(repo, { item.path })
  end, ("Failed to stage/unstage file: '%s'"):format(item.path))
end

local function stage_all(view)
  local paths = {}
  for _, kind in ipairs({ "working", "conflicting" }) do
    for _, file in ipairs(view.changed[kind]) do
      paths[#paths + 1] = file.path
    end
  end
  if #paths > 0 and view.left == ":0" then
    change(view, function(repo)
      return dv.add(repo, paths)
    end, "Failed to stage files!")
  end
end

local function unstage_all(view)
  change(view, function(repo)
    return dv.unstage(repo, vim.tbl_map(function(file)
      return file.path
    end, view.only and view.changed.staged or {}))
  end, "Failed to unstage files!")
end

local function restore(view)
  if view.right ~= "LOCAL" then
    dv.error("The right side of the diff is not local! Aborting file restoration.")
    return
  end
  local file = view:file()
  if file and file.path then
    async(function()
      dv.restore(view.repo, file.path, file.kind, view.left ~= ":0" and view.left or nil)
      view:refresh()
    end)
  end
end

local function toggle(field)
  return function(view)
    view[field] = not view[field]
    view:render()
  end
end

--- The folder under the cursor, or the one its file is in.
local function folder(view)
  local item = view:item()
  if view.as_list or not item then
    return
  elseif item.all then
    return item, true
  end
  local line = vim.iter(view.lines):find(function(l)
    return l.item and l.item.all and vim.tbl_contains(l.item.files, item)
  end)
  return line and line.item
end

--- open: true, false, or nil to toggle
local function fold(open)
  return function(view)
    local dir, on_it = folder(view)
    if not dir then
      return
    end
    local key = dir_key(dir)
    if open == false and on_it and view.closed[key] then -- close the one around it
      local around = vim.iter(view.lines):find(function(l)
        return l.item and l.item.all and vim.tbl_contains(l.item.dirs, dir)
      end)
      key = around and dir_key(around.item) or key
    end
    local closed = open == false or open == nil and not view.closed[key]
    view.closed[key] = closed or nil
    view:render()
    for i, l in ipairs(view.lines) do
      if closed and l.item and l.item.all and dir_key(l.item) == key then
        vim.api.nvim_win_set_cursor(0, { i, 0 })
      end
    end
  end
end

local function fold_all(closed)
  return function(view)
    view.closed = {}
    if closed then
      for _, file in ipairs(view:files()) do
        for path in vim.fs.parents(file.path) do
          view.closed[file.kind .. ":" .. path] = true
        end
      end
    end
    view:render()
    view:walk(0)
  end
end

local keys = vim.iter({
  {
    { "n", "-", toggle_stage, "Stage / unstage the selected entry" },
    { "n", "s", toggle_stage, "Stage / unstage the selected entry" },
    { "n", "S", stage_all, "Stage all entries" },
    { "n", "U", unstage_all, "Unstage all entries" },
    { "n", "X", restore, "Restore entry to the state on the left side" },
    { "n", "L", ui.commit_log, "Open the commit log panel" },
    { "n", "zo", fold(true), "Expand fold" },
    { "n", "h", fold(false), "Collapse fold" },
    { "n", "zc", fold(false), "Collapse fold" },
    { "n", "za", fold(nil), "Toggle fold" },
    { "n", "zR", fold_all(false), "Expand all folds" },
    { "n", "zM", fold_all(true), "Collapse all folds" },
    { "n", "i", toggle("as_list"), "Toggle between 'list' and 'tree' views" },
    { "n", "f", toggle("flatten"), "Flatten empty subdirectories in tree listing style" },
    { "n", "R", function(view)
      view:refresh()
    end, "Update stats and entries in the file list" },
  },
  ui.panel_keys,
  ui.conflict_keys,
}):flatten(1):totable()

--- v: repo, left, right, paths, and optionally shown_rev, untracked, selected, only, tracks_head
function M.open(v)
  v.side, v.title, v.own_keys = "left", "FILE-PANEL", keys
  v.buffer_name, v.filetype = "DiffviewFilePanel", "DiffviewFiles"
  v.changed, v.closed, v.flatten = { conflicting = {}, working = {}, staged = {} }, {}, true
  return ui.open(Files, v)
end

return M
