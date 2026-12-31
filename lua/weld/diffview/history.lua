-- :DiffviewFileHistory: commits that touched paths, with the files of each.
local M = {}

local api = vim.api
local dv = require("weld.diffview.git")
local async = require("weld.git.repo").async
local ui = require("weld.diffview.view")

local History = setmetatable({}, { __index = ui.View })
History.__index = History

-- Panel --------------------------------------------------------------------------------------

function History:files()
  local out = {}
  for _, c in ipairs(self.commits) do
    vim.list_extend(out, c.files)
  end
  return out
end

function History:panel_lines()
  local lines = { { { vim.fn.fnamemodify(self.repo.toplevel, ":~"), "DiffviewFilePanelRootPath" } } }
  local function field(label, value)
    lines[#lines + 1] = { { label, "DiffviewFilePanelPath" }, { value, "DiffviewFilePanelFileName" } }
  end
  local function named(file, active)
    local segs = self:file_segments(file, active)
    if file.path:find("/") then
      table.insert(segs, 2, { vim.fs.dirname(file.path) .. "/", "DiffviewFilePanelPath" })
    end
    return segs
  end
  local first = self.commits[1] and self.commits[1].files[1]
  if self.single then
    if first and first.path then
      lines[#lines + 1] = vim.list_slice(named({ path = first.path }), 1)
    end
  elseif #self.paths > 0 then
    field("Showing history for: ", table.concat(self.paths, " "))
  end
  if self.opts.rev_range then
    field("Revision range: ", self.opts.rev_range)
  end
  for _, hint in ipairs({ { "Options: ", "g!" }, { "Help: ", "g?" } }) do
    lines[#lines + 1] = { { hint[1], "DiffviewFilePanelPath" }, { hint[2], "DiffviewFilePanelCounter" } }
  end
  lines[#lines + 1] = {}
  lines[#lines + 1] = {
    { "File History ", "DiffviewFilePanelTitle" },
    { "(" .. #self.commits .. ")", "DiffviewFilePanelCounter" },
    { self.updating and " (Updating...)" or "", "DiffviewDim1" },
  }
  local most, width = 0, 0
  for _, c in ipairs(self.commits) do
    most = math.max(most, #c.files)
    if c.adds then
      local digits = #tostring(c.adds) + #tostring(c.dels)
      width = math.max(width, digits < 7 and 7 or digits - digits % 2 + 2)
    end
  end
  most = #tostring(most)
  for _, c in ipairs(self.commits) do
    local line = { item = c }
    local function add(text, hl)
      line[#line + 1] = { text, hl }
    end
    if not self.single then
      add(c.folded and " " or " ", "CursorLineNr")
    end
    add(c.status or "-", c.status and ui.status_hl(c.status) or "DiffviewNonText")
    if not self.single then
      if c.files[1].empty then
        local pad = most + 7 - 5
        add((" "):rep(math.floor(pad / 2)) .. "empty" .. (" "):rep(math.ceil(pad / 2)), "DiffviewFilePanelCounter")
      else
        add((" %" .. most .. "d file%s"):format(#c.files, #c.files > 1 and "s" or " "), "DiffviewFilePanelCounter")
      end
    end
    if width > 0 then
      local adds, dels = tostring(c.adds or "-"), tostring(c.dels or "-")
      add(" | ", "DiffviewNonText")
      add(adds, c.adds and "DiffviewFilePanelInsertions" or "DiffviewNonText")
      add((" "):rep(width - #adds - #dels))
      add(dels, c.dels and "DiffviewFilePanelDeletions" or "DiffviewNonText")
      add(" |", "DiffviewNonText")
    end
    add(" " .. c.oid:sub(1, 8), "DiffviewHash")
    if self.opts.walk_reflogs and c.selector ~= "" then
      add(" " .. c.selector, "DiffviewReflogSelector")
    end
    if c.refs ~= "" then
      add(" (" .. c.refs .. ")", "DiffviewReference")
    end
    local subject = c.subject == "" and "[empty message]" or c.subject
    if vim.fn.strchars(subject) > 72 then
      subject = vim.fn.strcharpart(subject, 0, 71) .. "…"
    end
    local active = self.entry and self.entry.commit == c
    add(" " .. subject, active and "DiffviewFilePanelSelected" or "DiffviewFilePanelFileName")
    add((" %s, %s"):format(c.author, c.date), "DiffviewFilePanelPath")
    lines[#lines + 1] = line
    for i, file in ipairs(not (self.single or c.folded) and c.files or {}) do
      local row = { { i == #c.files and "└   " or "│   ", "DiffviewNonText" }, item = file }
      if file.empty then
        row[2] = { "No diff", file == self.entry and "DiffviewFilePanelSelected" or "DiffviewFilePanelFileName" }
      else
        row[2] = { (c.status and file.status or "-") .. " ", c.status and ui.status_hl(file.status) or "DiffviewNonText" }
        vim.list_extend(row, named(file, file == self.entry))
      end
      lines[#lines + 1] = row
    end
  end
  return lines
end

--- The file the keys work on: under the panel's cursor, or else the open one.
function History:file()
  local item = self.entry
  if self:in_panel() then
    item = self:item()
  end
  return item and item.files and item.files[1] or item
end

function History:log_range()
  local file = self:file()
  return file and file.commit and file.commit.oid .. "^!"
end

-- Files --------------------------------------------------------------------------------------

function History:select(file)
  if self.entry and self.entry.commit and self.entry.commit ~= file.commit then
    self.entry.commit.folded = true
  end
  file.commit.folded = false
  if file.hunks and not self.opts.base then
    file.folds = { a = {}, b = {} }
    for _, h in ipairs(file.hunks) do
      table.insert(file.folds.a, h.a)
      table.insert(file.folds.b, h.b)
    end
  end
  self:show(file)
  self:reveal(self.single and file.commit or file)
end

--- Open the diff n files further, around the ends.
function History:step(n)
  local files, at = self:files(), 0
  for i, file in ipairs(files) do
    at = file == self.entry and i or at
  end
  if #files > 1 or at == 0 and files[1] then
    self:select(files[at == 0 and 1 or (at + n - 1) % #files + 1])
  end
end

local function set_fold(view, commit, folded)
  if commit and not view.single then
    commit.folded = folded
    view:render()
    view:reveal(commit)
  end
end

function History:open_item(item)
  if not item.files then
    self:select(item)
  elseif self.single then
    self:select(item.files[1])
  else
    set_fold(self, item, not item.folded)
  end
end

--- Whether the paths are one file, whose renames can be followed.
local function is_single(view)
  if #view.lines_traced > 0 then
    return #view.lines_traced == 1
  end
  local path = view.paths[1]
  return #view.paths == 1 and path:sub(1, 1) ~= ":" and vim.fn.isdirectory(view.repo.toplevel .. "/" .. path) == 0
    and not path:find("[*?%[]")
end

local switches = {
  { "-f", "follow", "Follow renames (only for single file)" },
  { "-p", "first-parent", "Follow only the first parent upon seeing a merge commit" },
  { "-s", "show-pulls", "Show merge commits the first introduced a change to a branch" },
  { "-R", "reflog", "Include all reachable objects mentioned by reflogs" },
  { "-g", "walk-reflogs", "Walk reflogs instead of the commit ancestry chain" },
  { "-a", "all", "Include all refs" },
  { "-m", "merges", "List only merge commits" },
  { "-n", "no-merges", "List no merge commits" },
  { "-r", "reverse", "List commits in reverse order" },
  { "-cp", "cherry-pick", "Omit commits that introduce the same change as another" },
  { "-lo", "left-only", "List only the commits on the left side of a symmetric diff" },
  { "-ro", "right-only", "List only the commits on the right side of a symmetric diff" },
}

local regex, date = "(Extended regular expression)", "(YYYY-mm-dd, YYYY-mm-dd HH:mm:ss)"
-- key, name, flag, description, label of the question
local options = {
  { "=r", "rev_range", "++rev-range=", "Show only commits in the specified revision range", "" },
  { "=b", "base", "++base=", "Set the base revision", "" },
  { "=n", "max_count", "--max-count=", "Limit the number of commits", "" },
  { "=L", "lines", "-L", "Trace line evolution", "(Accepts multiple values)" },
  { "=d", "diff_merges", "--diff-merges=", "Determines how merge commits are treated", "" },
  { "=a", "author", "--author=", "List only commits from a given author", regex },
  { "=g", "grep", "--grep=", "Filter commit messages", regex },
  { "=G", "G", "-G", "Search changes", regex },
  { "=S", "S", "-S", "Search occurrences", regex },
  { "=A", "after", "--after=", "List only commits after a certain date", date },
  { "=B", "before", "--before=", "List only commits before a certain date", date },
  { "--", "paths", "--", "Limit to files", "(Path arguments)" },
}

--- Arguments of git log for the options.
local function log_args(view)
  local o, args = view.opts, {}
  for _, s in ipairs(switches) do
    local name = s[2]:gsub("%-", "_")
    if o[name] and (name ~= "follow" or view.single and #view.lines_traced == 0) then
      args[#args + 1] = "--" .. s[2]
    end
  end
  for name, format in pairs({
    max_count = "--max-count=%s", diff_merges = "--diff-merges=%s", author = "--author=%s", grep = "--grep=%s",
    G = "-G%s", S = "-S%s", after = "--after=%s", before = "--before=%s",
  }) do
    if o[name] then
      args[#args + 1] = format:gsub("%%s", (o[name]:gsub("%%", "%%%%")))
    end
  end
  if o.author or o.grep then
    args[#args + 1] = "--extended-regexp"
  end
  if o.S then
    args[#args + 1] = "--pickaxe-regex"
  end
  return args
end

local function none_found(view, args)
  dv.notify(("No git history for the target(s) given the current options! Targets: %s\nCurrent options: [ %s ]"):format(
    #view.paths > 0 and table.concat(vim.tbl_map(vim.fn.json_encode, view.paths), ", ") or "':(top)'", table.concat(args, " ")
  ))
end

--- Stop reading the log.
function History:cancel()
  if self.reading and self.reading.proc then
    self.reading.proc:kill("sigterm")
  end
  self.reading = nil
end

--- Read the log again. Commits are listed as git finds them, and the first file opens with the first one.
function History:refresh()
  self:cancel()
  self.updating = true
  self.single = is_single(self)
  self:render()
  local stream, draw_at, waiting = {}, nil, false
  self.reading = stream
  local function current()
    return self.reading == stream and api.nvim_tabpage_is_valid(self.tab)
  end
  function stream.on_commits(commits)
    if not current() then
      return
    end
    local start = vim.uv.hrtime()
    if not draw_at then
      self.entry, self.commits = nil, commits
      self:select(commits[1].files[1])
    elseif start >= draw_at then
      self:render()
    else
      if not waiting then
        waiting = true -- git may have nothing more to say for a while
        vim.defer_fn(function()
          waiting = false
          stream.on_commits(commits)
        end, math.ceil((draw_at - start) / 1e6))
      end
      return
    end
    -- A long list takes a while to draw: leave most of the time to the keys.
    local now = vim.uv.hrtime()
    draw_at = now + math.max(100 * 1000 * 1000, 4 * (now - start))
  end
  async(function()
    local o = self.opts
    local range, base = o.rev_range, o.base
    if range and not dv.valid_rev(self.repo, range) then
      dv.notify(("Bad range revision, ignoring: %q"):format(range), vim.log.levels.WARN)
      range = nil
    end
    if base and base ~= "LOCAL" then
      base = dv.valid_rev(self.repo, base)
      if not base then
        dv.notify(("Bad base revision, ignoring: %q"):format(o.base), vim.log.levels.WARN)
      end
    end
    if not current() then
      return
    end
    local args = log_args(self)
    local commits, err = dv.log(self.repo, {
      args = args, range = range, base = base, paths = self.paths, lines = self.lines_traced,
    }, stream)
    if not current() then
      return
    end
    self.updating, self.reading = false, nil
    if err then
      dv.error("Failed to read the history!\n" .. err)
    elseif #commits == 0 and not self.opened then
      none_found(self, args)
    end
    if draw_at then
      return self:render()
    end
    self.entry, self.commits = nil, commits
    if commits[1] then
      self:select(commits[1].files[1])
    else
      self:show({ sides = {}, kind = "none" })
    end
  end)
end

function History:dispose()
  self:cancel()
  ui.View.dispose(self)
end

--- The history doesn't follow what happens in the repository.
function History:outdated() end

-- Options ------------------------------------------------------------------------------------

local function get(view, name)
  if name == "lines" then
    return view.lines_traced
  elseif name == "paths" then
    return view.paths
  end
  return { view.opts[name] }
end

local function ask(view, option, done)
  local _, name, flag, _, label = unpack(option)
  local list = name == "lines" or name == "paths"
  local function set(value)
    if not value then
      return
    end
    local words = vim.split(vim.trim(value), "%s+", { trimempty = true })
    if name == "lines" then
      view.lines_traced = vim.tbl_map(function(w)
        return (w:gsub("^%-L", ""))
      end, words)
    elseif name == "paths" then
      view.paths = words
    else
      view.opts[name] = value ~= "" and value or nil
    end
    done()
  end
  if name == "diff_merges" then
    vim.ui.select({ "", "off", "on", "first-parent", "separate", "combined", "dense-combined", "remerge" }, {
      prompt = flag,
      format_item = function(item)
        return item == "" and "<unset>" or item
      end,
    }, set)
  else
    vim.ui.input({
      prompt = label .. " " .. flag .. (list and " " or ""),
      default = table.concat(get(view, name), " "),
      completion = name == "paths" and "file" or nil,
    }, set)
  end
end

--- A panel to change what git log is asked; the history is read again when it closes.
local function option_panel(view)
  if view.option_win and api.nvim_win_is_valid(view.option_win) then
    api.nvim_set_current_win(view.option_win)
    return
  end
  local buf = ui.panel_buffer("DiffviewFHOptionPanel", "DiffviewFileHistory")
  vim.bo[buf].bufhidden = "wipe"
  local rows
  local function draw()
    rows = { { { "Switches", "DiffviewFilePanelTitle" } } }
    local function add(key, desc, text, on, run)
      rows[#rows + 1] = {
        { " " .. key .. " ", "DiffviewSecondary" }, { desc .. " (", "DiffviewFilePanelFileName" },
        { text, on and "DiffviewFilePanelCounter" or "DiffviewDim1" }, { ")", "DiffviewFilePanelFileName" }, item = run,
      }
      if not vim.b[buf].weld_ready then
        vim.keymap.set("n", key, run, { buffer = buf, nowait = #key > 1 and key ~= "-", desc = desc, silent = true })
      end
    end
    for _, s in ipairs(switches) do
      local name = s[2]:gsub("%-", "_")
      add(s[1], s[3], "--" .. s[2], view.opts[name] and (name ~= "follow" or view.single), function()
        view.opts[name] = not view.opts[name] or nil
        draw()
      end)
    end
    vim.list_extend(rows, { {}, { { "Options", "DiffviewFilePanelTitle" } } })
    for _, o in ipairs(options) do
      local values, text = get(view, o[2]), o[3]
      if #values > 0 then
        text = o[2] == "paths" and "-- " .. table.concat(values, " ") or o[3] .. table.concat(values, " " .. o[3])
      end
      add(o[1], o[4], text, #values > 0, function()
        ask(view, o, draw)
      end)
    end
    vim.b[buf].weld_ready = true
    if api.nvim_buf_is_valid(buf) then
      ui.draw(buf, rows)
    end
  end
  draw()
  local function state()
    return vim.deepcopy({ view.opts, view.lines_traced, view.paths })
  end
  local before = state()
  view.option_win = ui.panel_window(buf, "below", math.min(#rows + 1, vim.o.lines - 6), true)
  -- It starts as deep as the history is high.
  api.nvim_win_set_cursor(0, { math.max(5, math.min(16, api.nvim_win_get_height(view.panel.win))), 0 })
  vim.keymap.set("n", "<tab>", function()
    local run = rows[api.nvim_win_get_cursor(0)[1]].item
    if run then
      run()
    end
  end, { buffer = buf, nowait = true, desc = "Change the current option" })
  vim.keymap.set("n", "q", function()
    ui.previous_window()
    api.nvim_win_close(view.option_win, true)
  end, { buffer = buf, nowait = true, desc = "Close the panel" })
  vim.keymap.set("n", "g?", function()
    ui.help({ { "OPTION-PANEL", {
      { "n", "<tab>", nil, "Change the current option" }, { "n", "q", nil, "Close the panel" }, { "n", "g?", nil, "Open the help panel" },
    } } })
  end, { buffer = buf, nowait = true, desc = "Open the help panel" })
  api.nvim_create_autocmd("WinClosed", {
    buffer = buf,
    once = true,
    callback = vim.schedule_wrap(function()
      if not vim.deep_equal(before, state()) then
        view:refresh()
      end
    end),
  })
end

-- Keys ---------------------------------------------------------------------------------------

local function fold(folded)
  return function(view)
    local item = view:item()
    local commit = item and (item.commit or item)
    if commit then
      if folded == nil then
        set_fold(view, commit, not commit.folded)
      elseif commit.folded ~= folded then
        set_fold(view, commit, folded)
      end
    end
  end
end

local function fold_all(folded)
  return function(view)
    for _, c in ipairs(view.commits) do
      c.folded = folded
    end
    view:render()
    view:walk(0)
  end
end

local keys = vim.iter({
  {
    { "n", "g!", option_panel, "Open the option panel" },
    { "n", "<C-A-d>", function(view)
      local file = view:file()
      if file and file.path then
        local commit = file.commit
        local left, right = commit.oid .. "^", file.sides.b and file.sides.b.rev or commit.oid
        async(function()
          local Repo = require("weld.git.repo")
          local repo = Repo.get(view.repo.toplevel)
          left = dv.revisions(repo, commit.oid .. "^!", {})
          require("weld.diffview.files").open({
            repo = repo, left = left, right = right, paths = {}, selected = file.path,
            shown_rev = left:sub(1, 11) .. (right ~= "LOCAL" and ".." .. right:sub(1, 11) or ""),
          })
        end)
      end
    end, "Open the entry under the cursor in a diffview" },
    { "n", "y", function(view)
      local item = view:item()
      if item then
        local oid = item.oid or item.commit.oid
        vim.fn.setreg("+", oid)
        dv.notify(("Copied '%s' to the clipboard."):format(oid))
      end
    end, "Copy the commit hash of the entry under the cursor" },
    { "n", "L", ui.commit_log, "Show commit details" },
    { "n", "X", function(view)
      local file = view:file()
      if file and file.path then
        async(dv.restore, view.repo, file.path, "working", file.commit.oid)
      end
    end, "Restore file to the state from the selected entry" },
    { "n", "zo", fold(false), "Expand fold" },
    { "n", "zc", fold(true), "Collapse fold" },
    { "n", "h", fold(true), "Collapse fold" },
    { "n", "za", fold(nil), "Toggle fold" },
    { "n", "zR", fold_all(false), "Expand all folds" },
    { "n", "zM", fold_all(true), "Collapse all folds" },
  },
  ui.panel_keys,
}):flatten(1):totable()

--- flag(...) gives the value of a flag of the command, "" when it has none.
function M.open(repo, paths, lines, flag)
  local opts = {
    follow = #lines == 0 or nil, diff_merges = "first-parent", max_count = "256", rev_range = flag("range"), base = flag("base"),
  }
  for _, s in ipairs(switches) do
    local name = s[2]:gsub("%-", "_")
    opts[name] = flag(s[2], s[2] == "walk-reflogs" and "g" or nil) ~= nil or opts[name]
  end
  for name, names in pairs({
    max_count = { "max-count", "n" }, diff_merges = { "diff-merges" }, author = { "author" }, grep = { "grep" },
    G = { "G" }, S = { "S" }, after = { "after", "since" }, before = { "before", "until" },
  }) do
    opts[name] = flag(unpack(names)) or opts[name]
  end
  if opts.rev_range and not dv.valid_rev(repo, opts.rev_range) then
    dv.error(("Bad revision: %q"):format(opts.rev_range))
    return repo:unref()
  end
  local view = { repo = repo, paths = paths, opts = opts, lines_traced = lines }
  if #lines == 0 then
    view.single = is_single(view)
    local args = log_args(view)
    local found = repo:git(vim.iter({ "log", "--format=%H", args, "-n1", opts.rev_range or {}, "--", paths }):flatten():totable())
    if found == "" then
      none_found(view, args)
      return repo:unref()
    end
  end
  return ui.open(History, vim.tbl_extend("error", view, {
    commits = {}, side = "below", title = "FILE-HISTORY-PANEL", own_keys = keys,
    buffer_name = "DiffviewFileHistoryPanel", filetype = "DiffviewFileHistory",
  }))
end

return M
