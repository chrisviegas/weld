-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- The panel of changed files of a review: directories as folds, counts at the right.
--
-- The tree owns its buffer; opening files and staging is up to its user, through on_select.
local M = {}

local api = vim.api
local fn = vim.fn
local compare_entries = require("weld.git.compare").compare_entries
local icons = require("weld.icons")
local look = require("weld.git.look")
local preview = require("weld.git.preview")

--- Virtual text for added and removed line counts; without counts the file is binary.
function M.diffstat(added, removed, binary)
  local stats = {}
  if added and added > 0 then
    stats[1] = { "+" .. added, "GitSignsAdd" }
  end
  if removed and removed > 0 then
    stats[#stats + 1] = { (#stats > 0 and " -" or "-") .. removed, "GitSignsDelete" }
  end
  if not added or binary then
    stats[#stats + 1] = { (#stats > 0 and " " or "") .. "Bin", "Comment" }
  end
  return stats
end

local ns = api.nvim_create_namespace("gitsigns_diff_selection")

local function file_entry(node)
  return node.entries[1]
end

--- The counts of a row of the panel, quieter than those of diffstat().
local function counts(node)
  local text = table.concat(vim.tbl_map(function(chunk)
    return chunk[1]
  end, M.diffstat(node.added, node.removed, node.binary)))
  return { text ~= "" and text .. "  " or "", "WeldFaint" }
end

--- The marks of a status as the explorer shows them: a check for what is staged, a letter for what is not.
local function marks(status)
  if #status < 2 or status == "??" then
    status = status:sub(1, 1)
    return { status, look.status(status) }
  end
  local staged, changed = status:sub(1, 1), status:sub(2, 2)
  return { staged ~= " " and "✓" or "", "WeldGitAdded" }, { changed ~= " " and changed or "", look.status(changed) }
end

function M.key(path, section)
  return section and section .. "/" .. path or path
end

--- Map a key in the current buffer; returns the function that puts back what it was before.
function M.temporary_map(key, callback, desc)
  local buf = api.nvim_get_current_buf()
  local previous = fn.maparg(key, "n", false, true)
  vim.keymap.set("n", key, callback, { buffer = buf, desc = desc })
  return function()
    if not api.nvim_buf_is_valid(buf) then
      return
    end
    api.nvim_buf_call(buf, function()
      if fn.maparg(key, "n", false, true).callback == callback then
        vim.keymap.del("n", key, { buffer = buf })
        if previous.buffer == 1 then
          fn.mapset("n", false, previous)
        end
      end
    end)
  end
end

--- Show a buffer's mappings in a focused popup, with the `extra` {key, text} of the files after them.
function M.show_help(buf, title, extra)
  preview.close_popup("diff_help")
  local lines = {}
  local function add(key, text)
    lines[#lines + 1] = {
      text = ("%-14s %s"):format(key, text), marks = { { 0, #key, "WeldAccent" }, { math.max(14, #key), math.max(14, #key) + 1 + #text, "WeldMuted" } },
    }
  end
  for _, map in ipairs(api.nvim_buf_get_keymap(buf, "n")) do
    if not (map.desc or ""):find("^which%-key%-trigger") then -- keys that only wait for others
      add(map.lhs == " " and "<Space>" or map.lhs, map.desc or map.rhs or "")
    end
  end
  if extra then
    vim.list_extend(lines, { { text = "" }, { text = "In the files", line_hl = "WeldGitTitle" } })
    for _, key in ipairs(extra) do
      add(key[1], key[2])
    end
  end
  local win, help = preview.popup(lines, "diff_help", { title = title, hints = { { "esc", "close" } }, at = "top", pill = function()
    return false
  end })
  for _, key in ipairs({ "<Esc>", "g?" }) do
    vim.keymap.set("n", key, "<cmd>close<CR>", { buffer = help, silent = true })
  end
  api.nvim_set_current_win(win)
end

--- Panel of the files in `sections` (see compare.lua). Rows, files, dirs and nodes hold the same
--- nodes: {key, lnum, section, entries, directory, just_staged, file_index}.
local Tree = {}
Tree.__index = Tree

--- Keep the displayed row in Unstaged until another comparison opens. Use the
--- live Staged entry so the preview and file actions follow the index on refresh.
local function just_staged_entry(sections, displayed)
  if not displayed or (displayed.section ~= "unstaged" and not displayed.just_staged) then
    return
  end

  local path = file_entry(displayed).path
  for _, section in ipairs(sections) do
    for _, entry in ipairs(section.entries) do
      if entry.path == path then
        -- Unstaged comes first. A partial stage still has its own row there.
        return section.kind == "staged" and entry or nil
      end
    end
  end
end

--- Append the file tree for one section to the panel.
function Tree:append_section(section, lines, folds, staged)
  local entries = section.entries
  if staged then
    entries = vim.list_slice(entries)
    entries[#entries + 1] = staged
    table.sort(entries, compare_entries)
  end

  for _, entry in ipairs(entries) do
    local just_staged = entry == staged
    local parts = vim.split(entry.path, "/", { plain = true })
    local dir = ""

    -- Emit each ancestor once, then accumulate this file into its directory totals.
    for depth = 1, #parts - 1 do
      local name = parts[depth]
      dir = dir .. name .. "/"
      local key = M.key(dir, section.kind)

      if not self.dirs[key] then
        -- Keep leading spaces in directory names visible.
        name = fn.strtrans(name):gsub("^ ", "\\ ")
        lines[#lines + 1] = {
          { string.rep("  ", depth - 1) }, { look.OPEN .. " ", "WeldAccent" }, { name, cut = "tail" },
        }

        local node = {
          key = key,
          lnum = #lines,
          section = section.kind,
          entries = {},
          directory = true,
          depth = depth,
          name = name,
          added = 0,
          removed = 0,
          binary = false,
        }
        self.dirs[key] = node
        self.rows[#lines] = node
        self.nodes[key] = node
        folds[#lines] = ">" .. depth
      end

      -- Keep the path visible even if the last file in this directory was
      -- staged. Only real descendants count towards totals and bulk actions.
      if not just_staged then
        local stats = self.dirs[key]
        stats.entries[#stats.entries + 1] = entry
        stats.added = stats.added + (entry.added or 0)
        stats.removed = stats.removed + (entry.removed or 0)
        stats.binary = stats.binary or not entry.added
      end
    end

    -- Display rename origins in the label, but index the node by its destination.
    local path = fn.strtrans(parts[#parts])
    local icon, icon_hl = icons.file(entry.path)
    local letter = vim.trim(entry.status):sub(-1)
    local line = {
      { string.rep("  ", #parts - 1) }, { icon .. " ", icon_hl },
      { path, just_staged and "WeldFaint" or look.status(letter), cut = "tail" },
      { entry.oldpath and "  ← " .. fn.strtrans(entry.oldpath) or "", "WeldFaint", cut = "tail" },
    }
    if just_staged then
      line.right = { { "staged ", "WeldFaint" }, { "✓", "WeldGitAdded" } }
    else
      line.right = { counts({ added = entry.added, removed = entry.removed, binary = not entry.added }), marks(entry.status) }
    end
    lines[#lines + 1] = line

    -- A temporary row stays under its Unstaged key but opens the Staged comparison.
    local key = M.key(entry.path, section.kind)
    local node = {
      key = key,
      lnum = #lines,
      section = just_staged and "staged" or section.kind,
      entries = { entry },
      just_staged = just_staged,
      file_index = #self.files + 1,
    }
    self.files[#self.files + 1] = node
    self.rows[#lines] = node
    self.nodes[key] = node
    folds[#lines] = tostring(#parts - 1)
  end
end

--- Build panel lines and fold levels, updating the file and directory lookup tables.
function Tree:build_tree(displayed)
  -- Keep the commit metadata outside the file folds.
  local lines = {}
  if self.commit then
    local sha, summary = self.commit[1]:match("^(%S+) (.*)$")
    lines[1] = { { sha, "WeldFaint" } }
    lines[2] = { { fn.strtrans(summary), "WeldGitTitle", cut = "tail" } }
  else
    lines[1] = { { fn.strtrans(self.revision or "working tree"), "WeldMuted", cut = "tail" } }
  end
  lines[1].right = { { "g?", "WeldMuted" }, { " help", "WeldFaint" } }
  self.header_lines = #lines
  lines[#lines + 1] = {}

  local folds = {}
  for i = 1, #lines do
    folds[i] = "0"
  end

  -- Every lookup must refer to the same nodes after a render.
  self.dirs = {}
  self.files = {}
  self.rows = {}
  self.nodes = {}

  local headings = 0
  local staged = just_staged_entry(self.sections, displayed)
  for _, section in ipairs(self.sections) do
    local extra = section.kind == "unstaged" and staged or nil
    if #section.entries > 0 or extra then
      if section.kind then
        if headings > 0 then
          lines[#lines + 1] = {}
          folds[#lines] = "0"
        end

        local count = #section.entries > 0 and "  " .. #section.entries or ""
        lines[#lines + 1] = { { section.kind == "unstaged" and "Unstaged" or "Staged", "WeldGitTitle" }, { count, "WeldFaint" } }
        folds[#lines] = "0"
        headings = headings + 1
      end

      self:append_section(section, lines, folds, extra)
    end
  end

  -- What a closed directory shows.
  for _, dir in pairs(self.dirs) do
    lines[dir.lnum].closed = {
      { string.rep("  ", dir.depth - 1) }, { look.CLOSED .. " ", "WeldAccent" }, { dir.name, cut = "tail" },
      { "  " .. #dir.entries, "WeldFaint" }, right = { counts(dir), { "   " } }, -- no mark, but the counts in their column
    }
  end

  -- The empty-state message also stays outside the tree folds.
  if #self.files == 0 then
    lines[#lines + 1] = { { "No changes", "WeldFaint" } }
  end

  for i = #folds + 1, #lines do
    folds[i] = "0"
  end

  return lines, folds
end

--- Render the panel and configure its window.
function Tree:render(displayed)
  local panel, panel_win = self.buf, self.win
  local initial = vim.bo[panel].filetype ~= "gitsigns-diff"

  -- Replace the text, lookup tables, and decorations as one render.
  local lines, folds = self:build_tree(displayed)
  vim.b[panel].gitsigns_diff_folds = folds

  if initial then
    api.nvim_win_set_width(panel_win, look.WIDTH)
    look.dress(self.sheet, panel_win)
  end
  look.draw(self.sheet, lines)
  vim.bo[panel].bufhidden = "wipe"
  if initial then
    vim.bo[panel].filetype = "gitsigns-diff"
  end

  -- Use tree depth for folding, independent of status text.
  local wo = vim.wo[panel_win][0]
  wo.foldexpr = "get(b:gitsigns_diff_folds, v:lnum - 1, 0)"
  wo.foldtext = "v:lua.require'weld.git.look'.foldtext()"
  wo.foldmethod = "expr"
  wo.foldminlines = 0

  wo.winfixbuf = true

  -- Begin with all files visible; refresh restores closed directories.
  wo.foldenable = true
  vim.cmd("normal! zR")
  local first = self.files[1]
  api.nvim_win_set_cursor(
    panel_win,
    { first and first.lnum or 1, 0 }
  )
end

--- Mark the displayed file without moving the panel cursor.
function Tree:mark(node)
  self.current_file = node
  local row = node and self.sheet.rows[node.lnum]
  api.nvim_buf_clear_namespace(self.buf, ns, 0, -1)
  if row then
    api.nvim_buf_set_extmark(self.buf, ns, node.lnum - 1, row.from, { end_col = row.to, hl_group = "WeldGitOpen", priority = 50 })
  end
end

--- Find a row after a refresh. A file can move to the other section.
local function find_node(nodes, previous)
  local node = nodes[previous.key]
  if node or previous.directory or not previous.section then
    return node
  end

  -- The temporary Unstaged row uses the Staged comparison. When its key
  -- disappears, either section can still contain the file.
  local entry = file_entry(previous)
  return nodes[M.key(entry.path, "unstaged")] or nodes[M.key(entry.path, "staged")]
end

--- Refresh the current tree window while preserving selection and closed folds.
function Tree:redraw_in_window(prev)
  local view = fn.winsaveview()
  local node = self.rows[view.lnum]

  -- Open parents while collecting folds so closed children are remembered too.
  local closed = {}
  for lnum = self.header_lines + 1, api.nvim_buf_line_count(self.buf) do
    local row = self.rows[lnum]
    if row and row.directory and fn.foldclosed(lnum) == lnum then
      closed[#closed + 1] = row.key
      vim.cmd.foldopen({ range = { lnum } })
    end
  end

  self:render(prev)

  -- The displayed diff and the panel cursor can refer to different files.
  local displayed = prev and find_node(self.nodes, prev)
  self:mark(displayed)

  -- Keep the selected path when it survives; otherwise select a nearby file.
  if #self.files > 0 then
    local selected = node and find_node(self.nodes, node)
    local index = math.min(node and node.file_index or 1, #self.files)
    api.nvim_win_set_cursor(self.win, {
      selected and selected.lnum or self.files[index].lnum,
      selected and view.col or 0,
    })
  end

  -- Restore children before their parents, using paths because rows can move.
  for i = #closed, 1, -1 do
    local dir = self.dirs[closed[i]]
    if dir then
      vim.cmd.foldclose({ range = { dir.lnum } })
    end
  end
  -- Keep the scroll position while allowing a reload to move the selected row.
  view.lnum, view.col = unpack(api.nvim_win_get_cursor(self.win))
  fn.winrestview(view)
  return displayed
end

function Tree:update(sections, commit, displayed)
  self.sections, self.commit = sections, commit
  return self:redraw(displayed)
end

function Tree:redraw(displayed)
  -- Update panels in other windows or tabs without taking focus.
  return api.nvim_win_call(self.win, function()
    return self:redraw_in_window(displayed)
  end)
end

function Tree:map(key, desc, callback)
  vim.keymap.set("n", key, callback, { buffer = self.buf, desc = desc })
end

function Tree:select(keep_focus)
  local node = self.rows[api.nvim_win_get_cursor(self.win)[1]]
  if node and node.directory and not keep_focus then
    vim.cmd("normal! za")
  else
    self.on_select(node, keep_focus)
  end
end

function Tree:navigate(count)
  if #self.files == 0 or (self.can_navigate and not self.can_navigate()) then
    return
  end
  local current = self.current_file and self.current_file.file_index or 0
  local index = math.max(1, math.min(#self.files, current + count))
  if index == current then
    return
  end
  local file = self.files[index]

  -- Move the cursor now so another key can act on the row during a refresh.
  api.nvim_win_call(self.win, function()
    api.nvim_win_set_cursor(self.win, { file.lnum, 0 })
    vim.cmd("normal! zv")
  end)
  self.on_select(file, true, true)
end

--- Mark a displayed file without moving an established tree selection.
function Tree:mark_key(key)
  local node = self.nodes[key]
  if node and node ~= self.current_file and api.nvim_buf_is_valid(self.buf) then
    if not self.current_file then
      api.nvim_win_set_cursor(self.win, { node.lnum, 0 })
    end
    self:mark(node)
  end
end

function Tree:show_navigation_help()
  local keys = { { "]f  [f", "Next / previous file (accepts count)" } }
  if self.changes then
    keys[2] = { "]c  [c", "Next / previous change" }
  end
  M.show_help(self.buf, "File panel", keys)
end

local function close_diff_tab()
  if #api.nvim_list_tabpages() == 1 then
    vim.cmd.tabnew()
    vim.cmd.tabprevious()
  end
  vim.cmd.tabclose()
end

function Tree:setup_keymaps()
  self:map("<CR>", self.open_desc, function()
    self:select(false)
  end)
  self:map("<LeftRelease>", "Open clicked entry or toggle directory fold", function()
    local mouse = fn.getmousepos()
    if mouse.winid == self.win and mouse.line > 0 then
      self:select(false)
    end
  end)
  self:map("<S-CR>", "Show file and keep focus in the panel", function()
    self:select(true)
  end)
  self:map("]f", "Next file", function()
    self:navigate(vim.v.count1)
  end)
  self:map("[f", "Previous file", function()
    self:navigate(-vim.v.count1)
  end)
  self:map("g?", "Show available keys", function()
    self:show_navigation_help()
  end)
  self:map("q", "Close diff", close_diff_tab)
end

--- Open the panel at the left. opts: name, revision, sections, commit (message lines), changes
--- (whether ]c works in the files), open_desc, can_navigate(), on_select(node, keep_focus, navigate).
function M.open(opts)
  vim.cmd.vsplit({ mods = { split = "topleft", keepalt = true } })
  local win = api.nvim_get_current_win()
  local buf = api.nvim_create_buf(false, true)
  api.nvim_win_set_buf(win, buf)
  api.nvim_buf_set_name(buf, opts.name)
  local self = setmetatable(
    vim.tbl_extend("force", opts, {
      buf = buf,
      win = win,
      files = {},
      rows = {},
      nodes = {},
      dirs = {},
      header_lines = 0,
    }),
    Tree
  )
  self.sheet = look.sheet(buf, "left", function()
    self:redraw(self.current_file)
  end)
  self:render()
  self:setup_keymaps()
  return self
end

M.entry = file_entry
return M
