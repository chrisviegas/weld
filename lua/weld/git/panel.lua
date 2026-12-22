-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- :Gitsigns diff: reviews a comparison in a tab, with a panel of files next to the diff of one.
local M = {}

local api = vim.api
local fn = vim.fn
local buffers = require("weld.git.buffers")
local compare = require("weld.git.compare")
local diffthis = require("weld.git.diffthis")
local git = require("weld.git")
local Repo = require("weld.git.repo")
local Tree = require("weld.git.tree")
local unified = require("weld.git.unified")

local file_entry = Tree.entry
local GITLINK = "160000"

local DiffPanel = {}
DiffPanel.__index = DiffPanel

local function target_mode(entry)
  return entry.worktree_mode or entry.after.mode
end

--- Open the panel's preview without changing the comparison endpoints.
--- A staged row previews the live working file. Unstaged bases are immutable
--- index blobs, so a later staging operation cannot rewrite an existing view.
function DiffPanel:file_buffer(entry, side, section)
  local source = side == "base" and entry.before or entry.after
  if side == "target" and section == "staged" then
    local mode = target_mode(entry)
    source = {
      kind = mode == "000000" and "missing" or "worktree",
      path = entry.path,
      mode = mode,
      oid = entry.after.mode == GITLINK and entry.after.oid or "(unknown)",
    }
  end
  return buffers.open(self.repo, source, not (side == "base" and section == "unstaged"))
end

--- Show a commit message or file diff beside the panel, recreating closed splits.
--- Disable the previous diff before switching buffers and update window IDs in place.
function DiffPanel:show_buffers(preview, jump, keep_focus)
  local base_buf = self.diff ~= "none" and preview.base_buf or nil
  local split = base_buf ~= nil and self.diff == "split"
  unified.close(self.right_win, base_buf)
  self.file = base_buf ~= nil
  -- Stop cursor/scroll binding before either window switches buffers, so the
  -- previous file cannot move the next file's restored cursor.
  for _, win in ipairs({ self.right_win, self.left_win }) do
    if api.nvim_win_is_valid(win) then
      api.nvim_win_call(win, function()
        vim.cmd.diffoff()
      end)
    end
  end

  -- Messages and single-buffer views use only the right pane.
  if not split then
    if self.left_win and api.nvim_win_is_valid(self.left_win) then
      api.nvim_win_close(self.left_win, false)
    end
    self.left_win = nil
  end

  -- Switch recreated windows from the panel buffer to trigger deferred updates.
  if not api.nvim_win_is_valid(self.right_win) then
    self.right_win = api.nvim_open_win(self.tree.buf, false, { split = "right", win = -1 })
  end

  if split and (not self.left_win or not api.nvim_win_is_valid(self.left_win)) then
    self.left_win =
      api.nvim_open_win(self.tree.buf, false, { split = "left", win = self.right_win })
  end

  if not keep_focus then
    api.nvim_set_current_win(self.right_win)
  end
  api.nvim_win_set_buf(self.right_win, preview.right_buf)

  if split then
    -- Re-enable diff binding only after both windows show the new buffers.
    api.nvim_win_set_buf(self.left_win, base_buf)
    for _, win in ipairs({ self.left_win, self.right_win }) do
      api.nvim_win_call(win, function()
        vim.cmd.diffthis()
      end)
    end

    api.nvim_win_call(self.right_win, function()
      vim.cmd.diffupdate()
      if jump then
        vim.cmd("normal! gg")
        -- Do not skip a change or deletion at the first line.
        if fn.diff_hlID(1, 1) == 0 and fn.diff_filler(1) == 0 then
          vim.cmd("silent! normal! ]c")
        end
      end
    end)
  elseif base_buf then
    preview.unified = unified.show(self.right_win, base_buf)
  end

  if not api.nvim_win_is_valid(self.tree.win) or not api.nvim_win_is_valid(self.right_win) then
    return
  end

  local previous = self.preview
  self.preview = preview
  local old_row = previous and previous.node
  if previous and old_row then
    if old_row.section == "unstaged" then
      self:release_preview_buffer(previous.base_buf, preview)
    end
    if buffers.is_special(target_mode(file_entry(old_row)), not self.target) then
      self:release_preview_buffer(previous.right_buf, preview)
    end
  end
  return true
end

--- Keep one reference per buffer for the lifetime of this panel.
function DiffPanel:retain(ref)
  if self.retained[ref.buf] then
    ref:release()
  else
    self.retained[ref.buf] = ref
  end
end

--- Release a previous preview buffer when neither side still uses it.
function DiffPanel:release_preview_buffer(buf, preview)
  if buf and buf ~= preview.base_buf and buf ~= preview.right_buf then
    local ref = self.retained[buf]
    if ref then
      self.retained[buf] = nil
      ref:release()
    end
  end
end

function DiffPanel:release()
  for _, ref in pairs(self.retained) do
    ref:release()
  end
  self.retained = {}
end

--- Compare the file data that determines which buffers the diff displays.
local function file_versions_changed(prev, current)
  local mode = target_mode(current)
  return prev.before.oid ~= current.before.oid
    or prev.before.mode ~= current.before.mode
    or target_mode(prev) ~= mode
    or prev.before.path ~= current.before.path
    or (mode == GITLINK and prev.after.oid ~= current.after.oid)
end

--- Check whether the preview we opened is still active in its panes.
function DiffPanel:active_preview()
  local preview = self.preview
  local tree = self.tree
  local left, right = self.left_win, self.right_win
  if
    not preview
    or not api.nvim_win_is_valid(tree.win)
    or api.nvim_win_get_buf(tree.win) ~= tree.buf
    or not api.nvim_win_is_valid(right)
    or api.nvim_win_get_buf(right) ~= preview.right_buf
    or unified.get_view(right) ~= preview.unified
    or vim.wo[right].diff ~= (left ~= nil)
  then
    return
  end

  if
    left
    and (
      not api.nvim_win_is_valid(left)
      or api.nvim_win_get_buf(left) ~= preview.base_buf
      or not vim.wo[left].diff
    )
  then
    return
  end
  return preview
end

--- Return the index path for a split that can be refreshed in place.
function DiffPanel:index_path(node)
  local entry = file_entry(node)
  if
    self.diff == "split"
    and node.section == "unstaged"
    and not buffers.is_special(entry.before.mode, false)
    and not buffers.is_special(target_mode(entry), true)
  then
    return entry.before.path
  end
end

function DiffPanel:find_index_preview_buf(oid, path)
  local preview = self.preview
  if
    preview
    and preview.index_path == path
    and preview.node
    and file_entry(preview.node).before.oid == oid
    and preview.base_buf
    and api.nvim_buf_is_loaded(preview.base_buf)
  then
    return preview.base_buf
  end
end

function DiffPanel:refresh_file(preview, current)
  local prev = preview.node
  local old_entry, entry = file_entry(prev), file_entry(current)
  local path = self:index_path(current)
  local buf = preview.base_buf
  if
    not path
    or preview.index_path ~= path
    or not buf
    or prev.key ~= current.key
    or old_entry.before.mode ~= entry.before.mode
    or target_mode(old_entry) ~= target_mode(entry)
  then
    self:open_file("diff", current, true, true)
    return
  end

  local oid = entry.before.oid
  local bo = vim.bo[buf]
  if not bo.modifiable and not bo.modified and #fn.win_findbuf(buf) == 1 then
    if buffers.update_index_preview(self.repo, buf, oid, path) then
      preview.node = current
      if self:active_preview() == preview then
        api.nvim_win_call(self.right_win, vim.cmd.diffupdate)
      end
    end
    return
  end
  -- Something else shows the old index; leave that buffer to it.
  local replacement = buffers.index_preview(self.repo, oid, path)
  if not replacement then
    return
  elseif self:active_preview() ~= preview then
    return replacement:release()
  end
  self:retain(replacement)
  self:show_buffers({
    right_buf = preview.right_buf,
    base_buf = replacement.buf,
    node = current,
    base = self.base,
    index_path = path,
  }, nil, true)
end

function DiffPanel:refresh()
  self.pending_refresh = nil
  local comparison = compare.read(self.repo, self.revision, self.paths, self.cwd, self.show_commit)
  local base, target = comparison.base, comparison.target
  local sections, commit = comparison.sections, comparison.commit
  if not api.nvim_win_is_valid(self.tree.win) then
    return
  end

  local preview = self:active_preview()
  local prev = preview and preview.node

  self.base, self.target = base, target
  local current = self.tree:update(sections, commit, prev)

  if not preview or not prev or self:active_preview() ~= preview then
    return
  end

  if not current then
    local empty = api.nvim_create_buf(false, true)
    vim.bo[empty].bufhidden = "wipe"
    vim.bo[empty].modifiable = false
    self:show_buffers({ right_buf = empty }, nil, true)
    return
  end

  local prev_section = prev.section
  local entry = file_entry(current)
  if
    (prev_section ~= "unstaged" and preview.base ~= base)
    or prev_section ~= current.section
    or file_versions_changed(file_entry(prev), entry)
  then
    self:refresh_file(preview, current)
    return
  end

  if target_mode(entry) == "120000" then
    -- Git can report the same zero OID after the working link target changes.
    self:open_file("diff", current, true, true)
  end
  preview.node = current
end

--- Stage or unstage the selected file or directory, then refresh the panel.
function DiffPanel:stage_files(how, node)
  if not node or self.target or #node.entries == 0 then
    return
  end

  -- Only what is listed, so that a directory respects the pathspecs of the review.
  local files = M.stage(self.repo, node.entries, how, node.section)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local s = git.attached(buf)
    if s and s.repo == self.repo and vim.tbl_contains(files, s.file) then
      git.refresh(buf)
    end
  end
end

function DiffPanel:can_open_file(refresh)
  local tree = self.tree
  if not api.nvim_win_is_valid(tree.win) or api.nvim_win_get_buf(tree.win) ~= tree.buf then
    return false
  end

  if refresh then
    return self:active_preview() ~= nil
  end

  return api.nvim_get_current_tabpage() == self.tab
end

--- Open the selected commit message, file diff, or one side in a new tab.
function DiffPanel:open_file(how, node, keep_focus, refresh)
  local comparing = how == "diff" or how == "navigate"
  local tree = self.tree
  if how == "diff" and tree.commit and api.nvim_win_get_cursor(tree.win)[1] <= 2 then
    local buf, loaded = diffthis.commit_buf(self.repo, self.target, tree.commit)
    self:retain(buffers.hold(buf, not loaded, loaded))
    if self:show_buffers({ right_buf = buf }, nil, keep_focus) then
      tree:mark()
    end
    return
  end

  if not node or node.directory then
    return
  end

  local entry = file_entry(node)
  local section = node.section

  -- Read the requested sides before changing windows; either read may yield to the user.
  local show_diff = comparing and self.diff ~= "none"
  local ref = self:file_buffer(entry, how == "base" and "base" or "target", section)
  local buf, loaded = ref and ref.buf, ref and ref.loaded
  local old_ref, old_buf

  local index_path = comparing and self:index_path(node) or nil

  -- After staging the last hunk, resume review at the first change even
  -- when the next unstaged file has a saved cursor.
  local current = tree.current_file
  local resume = how == "navigate" and current and current.just_staged and section == "unstaged"
  local jump = not refresh and (not loaded or resume)
  local read_base = comparing and (show_diff or jump)
  if buf and read_base then
    local ok, result = pcall(function()
      if not index_path then
        return self:file_buffer(entry, "base", section)
      end
      old_buf = self:find_index_preview_buf(entry.before.oid, index_path)
      return not old_buf and buffers.index_preview(self.repo, entry.before.oid, index_path) or nil
    end)
    if not ok then
      ref:release()
      error(result, 0)
    end
    old_ref = result
    old_buf = old_ref and old_ref.buf or old_buf
  end

  -- Discard newly created buffers when a read or its destination is invalid.
  if
    not buf
    or not api.nvim_buf_is_valid(buf)
    or (read_base and (not old_buf or not api.nvim_buf_is_valid(old_buf)))
    or not self:can_open_file(refresh)
  then
    if ref then
      ref:release()
    end
    if old_ref then
      old_ref:release()
    end
    return
  end

  self:retain(ref)
  if not comparing then
    vim.cmd.tabnew()
    api.nvim_win_set_buf(0, buf)
    return
  end

  if old_ref then
    self:retain(old_ref)
  end

  local first_hunk
  if jump and self.diff ~= "split" and old_buf then
    first_hunk = git.run_diff(git.file_lines(old_buf), git.file_lines(buf), true)[1]
    if not self:can_open_file(refresh) then
      return
    end
  end

  local preview = {
    right_buf = buf,
    base_buf = old_buf,
    node = node,
    base = self.base,
    index_path = index_path,
  }

  if not self:show_buffers(preview, jump, keep_focus) then
    return
  end

  if first_hunk then
    local line = math.max(1, math.min(first_hunk.added.start, api.nvim_buf_line_count(buf)))
    api.nvim_win_set_cursor(self.right_win, { line, 0 })
    api.nvim_win_call(self.right_win, function()
      vim.cmd("normal! zv")
    end)
    unified.reveal(self.right_win)
  end

  if current and current.just_staged and current.key ~= node.key then
    -- Drop the temporary row only after the new comparison has opened.
    preview.node = tree:redraw(node)
  else
    tree:mark(node)
  end
end

--- Serialize panel actions, retaining the repository until each action finishes.
function DiffPanel:run_action(how, keep_focus, selected)
  if how == "refresh" then
    self.pending_refresh = true
  end
  if not api.nvim_win_is_valid(self.tree.win) then
    return
  end

  local node = selected or self.tree.rows[api.nvim_win_get_cursor(self.tree.win)[1]]
  local comparing = how == "diff" or how == "navigate"
  if self.active_action then
    -- Background refreshes must not swallow a file selection or staging command.
    if self.active_action ~= "refresh" or how == "refresh" or not node then
      return
    end
    local request = { how = how, keep_focus = keep_focus, node = node }
    if comparing then
      self.pending_preview = request
    else
      self.pending_action = request
    end
    return
  end

  self.active_action = comparing and keep_focus and "diff_keep_focus" or how
  local focus_win = api.nvim_get_current_win()

  -- Keep the repository alive if the panel is closed while Git is reading a file.
  self.repo:ref()
  local opened, open_err = pcall(function()
    if how == "refresh" then
      self:refresh()
      return
    end

    if selected then
      -- A temporary row keeps its key but now acts on Staged. Do not let a
      -- toggle queued on the Unstaged row undo the change that just completed.
      node = self.tree.nodes[selected.key]
      if not node or node.section ~= selected.section then
        return
      end
    end

    if how == "stage" or how == "unstage" or how == "toggle" then
      self:stage_files(how, node)
    else
      self:open_file(how, node, keep_focus)
    end
  end)

  -- Release action state even when a read or index update failed.
  self.repo:unref()
  self.active_action = nil

  if
    keep_focus
    and api.nvim_win_is_valid(focus_win)
    and api.nvim_get_current_tabpage() == self.tab
  then
    api.nvim_set_current_win(focus_win)
  end

  if not opened then
    git.notify_error(open_err)
  end

  -- Run queued actions and refreshes before opening a preview so it uses
  -- the comparison left after any staging commands.
  local pending = self.pending_action
  self.pending_action = nil
  if pending then
    self:run_action(pending.how, pending.keep_focus, pending.node)
  elseif self.pending_refresh then
    self:run_action("refresh")
  elseif self.pending_preview then
    local request = self.pending_preview
    self.pending_preview = nil
    self:run_action(request.how, request.keep_focus, request.node)
  end
end

--- Bind file navigation while a diff window is current, restoring mappings on leave.
--- Shared buffers then use their normal mappings in every other window or panel.
function DiffPanel:setup_navigation(group)
  local restore = {}
  local mapped_win
  local mappings = {
    ["]f"] = { direction = 1, desc = "Next file" },
    ["[f"] = { direction = -1, desc = "Previous file" },
    ["]c"] = { direction = 1, desc = "Next change", unified = true },
    ["[c"] = { direction = -1, desc = "Previous change", unified = true },
  }

  --- Restore mappings, keeping the window while its buffer changes.
  local function unmap(keep_window)
    for _, undo in ipairs(restore) do
      undo()
    end

    restore = {}
    if not keep_window then
      mapped_win = nil
    end
  end

  api.nvim_create_autocmd({ "BufLeave", "WinLeave" }, {
    group = group,
    callback = function(args)
      local win = api.nvim_get_current_win()
      -- Buffer operations in another window must not remove the current mappings.
      if win == mapped_win then
        unmap(args.event == "BufLeave" and self.active_action == "diff_keep_focus")
      end
    end,
  })

  -- BufEnter can run in a non-current window when its buffer is replaced.
  api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, {
    group = group,
    callback = function(args)
      local win = api.nvim_get_current_win()
      if
        #restore > 0
        or (args.event == "BufEnter" and self.active_action == "diff_keep_focus" and win ~= mapped_win)
        or (self.diff == "split" and (not self.left_win or not api.nvim_win_is_valid(self.left_win)))
        or (win ~= self.left_win and win ~= self.right_win)
      then
        return
      end

      mapped_win = win
      for key, mapping in pairs(mappings) do
        if not mapping.unified or (self.diff == "unified" and self.file) then
          local callback = function()
            if mapping.unified then
              git.nav_hunk(mapping.direction == 1 and "next" or "prev")
            else
              self.tree:navigate(mapping.direction * vim.v.count1)
            end
          end

          restore[#restore + 1] =
            Tree.temporary_map(key, callback, mapping.desc)
        end
      end
    end,
  })

  return unmap
end

local function close_panel(panel, group, unmap)
  api.nvim_del_augroup_by_id(group)
  if panel.on_close then
    panel.on_close()
  end
  unmap()
  unified.close(panel.right_win)
  panel.repo:unref()
  vim.schedule(function()
    panel:release()
  end)
end

local function toggle_unified(panel)
  local tree = panel.tree
  local file = tree.current_file
  if panel.active_action or not file then
    return
  end
  panel.diff = panel.diff == "unified" and "split" or "unified"
  tree.changes = true
  api.nvim_win_set_cursor(tree.win, { file.lnum, 0 })
  Repo.async(panel.run_action, panel, "diff", true)
end

--- Create a per-file controller. It owns repo, watchers, previews, and handles.
--- The file tree owns only its UI resources.
local function create_panel(context, comparison)
  local tab = api.nvim_get_current_tabpage()
  local right_win = api.nvim_get_current_win()
  vim.bo.bufhidden = "wipe"
  local self = setmetatable({
    repo = context.repo,
    revision = context.revision,
    paths = context.paths,
    cwd = context.cwd,
    show_commit = context.show_commit,
    diff = context.diff,
    base = comparison.base,
    target = comparison.target,
    on_close = context.on_close,
    tab = tab,
    right_win = right_win,
    retained = {},
  }, DiffPanel)
  self.tree = Tree.open({
    name = ("gitsigns-diff://%s//%d"):format(context.repo.gitdir, tab),
    revision = context.revision,
    sections = comparison.sections,
    commit = comparison.commit,
    changes = context.diff ~= "none",
    open_desc = "Open file, show commit message, or toggle directory fold",
    can_navigate = function()
      return not self.active_action or self.active_action == "refresh"
    end,
    on_select = function(node, keep_focus, navigate)
      local how = navigate and "navigate" or "diff"
      Repo.async(self.run_action, self, how, keep_focus, node)
    end,
  })
  local tree = self.tree
  local group = api.nvim_create_augroup("gitsigns_diff_" .. tree.buf, {})
  local unmap = self:setup_navigation(group)
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = tree.buf,
    once = true,
    callback = function()
      close_panel(self, group, unmap)
    end,
  })
  tree:map("o", "View target file (tab)", function()
    Repo.async(self.run_action, self, "target")
  end)
  tree:map("O", "View base file (tab)", function()
    Repo.async(self.run_action, self, "base")
  end)
  tree:map("gu", "Toggle unified diff", function()
    toggle_unified(self)
  end)
  if not self.target then
    local descriptions = {
      stage = "Stage file or directory",
      unstage = "Unstage file or directory",
      toggle = "Toggle file or directory staging",
    }
    for key, action in pairs({ s = "stage", u = "unstage", ["<Space>"] = "toggle" }) do
      tree:map(key, descriptions[action], function()
        Repo.async(self.run_action, self, action, true)
      end)
    end
  end
  return self, group
end

--- Find the current buffer's repository, falling back to its directory or cwd.
--- The caller owns the returned reference and must release it with unref().
local function get_repo()
  local s = git.attached()
  if s then
    return s.repo:ref()
  end

  local name = api.nvim_buf_get_name(0)
  local dir = vim.bo.buftype == "" and name ~= "" and vim.fs.dirname(name) or nil
  return Repo.get(dir or fn.getcwd())
end

--- Stage or unstage entries, as compare.lua gives them for a section; "toggle" stages when anything
--- is unstaged. Returns the files that changed in the index. Raises git's message.
function M.stage(repo, entries, how, section)
  local to_stage, to_unstage = {}, {}
  for _, entry in ipairs(entries) do
    if section then
      vim.list_extend(section == "staged" and to_unstage or to_stage, { entry.path, entry.oldpath })
    else
      local in_index, in_worktree = entry.status:match("(.)(.)")
      if in_worktree ~= " " then
        vim.list_extend(to_stage, entry.worktree_paths or { entry.path })
      end
      if in_index ~= " " and in_index ~= "?" then
        vim.list_extend(to_unstage, entry.index_paths or { entry.path })
      end
    end
  end
  local staging = how == "stage" or (how == "toggle" and #to_stage > 0)
  local paths = staging and to_stage or to_unstage
  if #paths == 0 then
    return {}
  end
  repo:lock(function()
    local args = { "--literal-pathspecs" }
    vim.list_extend(args, staging and { "add", "--" } or { "reset", "-q", "--" })
    local _, err = repo:git(vim.list_extend(args, paths))
    if err then
      error(err, 0)
    end
  end)
  return vim.tbl_map(function(path)
    git.emit_changed(repo.toplevel .. "/" .. path)
    return repo.toplevel .. "/" .. path
  end, paths)
end

--- See weld.git.diff. Must run in a task.
function M.open(revision, paths, opts)
  local patch, show_commit = opts.patch, opts.commit
  local diff = opts.diff or ((opts.unified or patch) and "unified" or "split")
  if diff ~= "none" and diff ~= "split" and diff ~= "unified" then
    return git.notify_error(("Invalid diff mode: %s (expected none, split, or unified)"):format(diff))
  end
  if patch and diff == "none" then
    return git.notify_error("Invalid patch layout: none (expected split or unified)")
  end

  local source_win = api.nvim_get_current_win()
  local source_buf = api.nvim_get_current_buf()
  local cwd = fn.getcwd()
  local repo = get_repo()
  if not repo then
    return git.notify_error("Not in a Git repository")
  end

  if patch then
    local ok, patch_err = pcall(
      require("weld.git.patch").open,
      repo,
      revision,
      paths,
      cwd,
      show_commit,
      source_win,
      source_buf,
      diff == "split"
    )
    repo:unref()
    if not ok then
      git.notify_error(patch_err)
    end
    return
  end

  local ready_panel
  local refresh_on_open = false
  local function refresh()
    if ready_panel then
      Repo.async(ready_panel.run_action, ready_panel, "refresh")
    else
      refresh_on_open = true
    end
  end

  -- Queue updates that arrive while the initial comparison is being read.
  local deregister_watcher = repo:on_update(refresh)
  local function stop_watching()
    if deregister_watcher then
      deregister_watcher()
      deregister_watcher = nil
    end
  end

  -- Read the comparison before creating any review windows.
  local ok, comparison = pcall(compare.read, repo, revision, paths, cwd, show_commit)

  if not ok or api.nvim_get_current_win() ~= source_win then
    stop_watching()
    repo:unref()
    if not ok then
      git.notify_error(comparison)
    end
    return
  end

  if comparison.target then
    stop_watching()
  end

  -- Reuse only a pristine startup window; existing work keeps its own tab.
  if
    #api.nvim_list_tabpages() > 1
    or fn.winlayout()[1] ~= "leaf" -- Floating UI does not count as an existing split.
    or api.nvim_buf_get_name(0) ~= ""
    or vim.bo.buftype ~= ""
    or vim.bo.modified
    or api.nvim_buf_line_count(0) > 1
    or fn.getline(1) ~= ""
  then
    vim.cmd.tabnew()
  end

  local self, group = create_panel({
    repo = repo,
    revision = revision,
    paths = paths,
    cwd = cwd,
    show_commit = show_commit,
    diff = diff,
    on_close = stop_watching,
  }, comparison)

  if not self.target then
    local prefix = self.repo.toplevel:gsub("/$", "") .. "/"

    api.nvim_create_autocmd("BufWritePost", {
      group = group,
      callback = function(args)
        local file = vim.fs.normalize(api.nvim_buf_get_name(args.buf))
        if vim.bo[args.buf].buftype == "" and vim.startswith(file, prefix) then
          refresh()
        end
      end,
    })

    api.nvim_create_autocmd("User", {
      group = group,
      pattern = "GitSignsChanged",
      callback = function(args)
        local file = args.data and args.data.file
        if file and vim.startswith(file, prefix) then
          refresh()
        end
      end,
    })
    ready_panel = self
    if refresh_on_open then
      self:run_action("refresh")
    end
  end

  if not self.tree.current_file and #self.tree.files > 0 then
    self:run_action("diff", true)
  end
end

return M
