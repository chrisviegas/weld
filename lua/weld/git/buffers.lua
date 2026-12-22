-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- Buffers that show one side of a comparison, kept while a review needs them.
--
-- A source is a side of a compare.lua entry: {kind, path, mode, oid, revision}.
local M = {}

local api = vim.api
local diffthis = require("weld.git.diffthis")
local git = require("weld.git")
local Repo = require("weld.git.repo")

local MISSING, SYMLINK, GITLINK = "000000", "120000", "160000"

local held = {} -- by buffer: {refs, bufhidden, created, loaded}

--- Keep a buffer loaded until every handle of it is released. Afterwards a buffer that this created
--- is deleted, and one that was not loaded unloaded, unless it is displayed or modified.
function M.hold(buf, created, loaded)
  local h = held[buf]
  if not h then
    h = { refs = 0, bufhidden = vim.bo[buf].bufhidden, created = created, loaded = loaded }
    held[buf] = h
  end
  h.refs = h.refs + 1
  vim.bo[buf].bufhidden = "hide"
  local released = false
  return {
    buf = buf,
    loaded = loaded or false,
    release = function(_, keep)
      if released then
        return
      end
      released = true
      h.refs = h.refs - 1
      if h.refs > 0 then
        return
      end
      held[buf] = nil
      if not api.nvim_buf_is_valid(buf) then
        return
      end
      if vim.bo[buf].bufhidden == "hide" then
        vim.bo[buf].bufhidden = h.bufhidden
      end
      if not keep and not h.loaded and not vim.bo[buf].modified and #vim.fn.win_findbuf(buf) == 0 then
        api.nvim_buf_delete(buf, { force = true, unload = not h.created })
      end
    end,
  }
end

local function find(name)
  return vim.fn.bufexists(name) == 1 and vim.fn.bufnr("^" .. vim.fn.escape(name, "*?,{}\\[]") .. "$") or nil
end

function M.set_filetype(buf, path)
  vim.bo[buf].filetype = vim.filetype.match({ buf = buf, filename = path }) or ""
end

--- A read-only buffer named `name`; fill() gives it its text when it is new.
local function readonly(name, path, fill)
  local buf = find(name)
  if buf and api.nvim_buf_is_loaded(buf) then
    return M.hold(buf, false, true)
  end
  local created = not buf
  buf = buf or api.nvim_create_buf(false, true)
  vim.bo[buf].modifiable = true
  fill(buf)
  M.set_filetype(buf, path)
  local bo = vim.bo[buf]
  bo.bufhidden, bo.buftype, bo.modifiable, bo.modified = "wipe", "nowrite", false, false
  api.nvim_buf_set_name(buf, name)
  return M.hold(buf, created, false)
end

--- Whether a side is not plain file content: nothing, a submodule, or a link on disk.
function M.is_special(mode, worktree)
  return mode == MISSING or mode == GITLINK or (worktree and mode == SYMLINK)
end

local function submodule_commit(repo, path, oid)
  local out = repo:git({ "diff", "--submodule=short", "--unified=0", "--no-ext-diff", "--no-textconv", "--", path })
  local commit = out:match("\n%+Subproject commit (%S+)")
  if commit then
    return commit
  end
  -- Untracked repositories do not show up in that diff.
  local dir = repo.toplevel .. "/" .. path
  local sub = Repo.get(dir)
  if sub then
    if sub.toplevel == dir then
      oid = sub.head_oid or "(unborn)"
    end
    sub:unref()
  end
  return oid
end

--- Lines standing for a special side; nil for one with file content.
local function special_lines(repo, source, worktree)
  if source.mode == MISSING then
    return {}
  elseif source.mode == GITLINK then
    return { "Subproject commit " .. (worktree and submodule_commit(repo, source.path, source.oid) or source.oid) }
  elseif worktree and source.mode == SYMLINK then
    -- Git compares where a link points, not the file there.
    local link = vim.uv.fs_readlink(repo.toplevel .. "/" .. source.path)
    return link and vim.split(link, "\n", { plain = true })
  end
end

--- The bytes of a side as lines, with the filter driver they went through.
function M.read(repo, source)
  local worktree = source.kind == "worktree"
  local lines = special_lines(repo, source, worktree)
  if lines then
    if source.mode == GITLINK then
      lines[2] = ""
    end
    return lines
  end
  local filter = repo:filter(source.path)
  if worktree then
    return vim.fn.readfile(repo.toplevel .. "/" .. source.path, "b"), filter
  elseif source.oid:find("[^0]") then
    local text, err = repo:blob(source.oid, source.path, nil, filter)
    if not text then
      error(err, 0)
    end
    return text, filter
  end
  return {}
end

--- A handle for the buffer that shows a side, or nil. `follow_revision` shows index and commit
--- content in the buffers that `diffthis` uses, which have hunks of their own.
function M.open(repo, source, follow_revision)
  local worktree = source.kind == "worktree"
  if M.is_special(source.mode, worktree) then
    local lines = special_lines(repo, source, worktree)
    if lines then
      local name = ("gitsigns-snapshot://%s//%s:%s"):format(repo.gitdir, vim.fn.sha256(vim.inspect(lines)), source.path)
      return readonly(name, source.path, function(buf)
        api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      end)
    end
  end
  if worktree then
    local path = repo.toplevel .. "/" .. source.path
    if source.mode == SYMLINK then
      -- Without core.symlinks a link is checked out as a text file.
      local stat = vim.uv.fs_lstat(path)
      if not stat or stat.type ~= "file" then
        return
      end
    end
    local buf = vim.fn.bufadd(path)
    local loaded = api.nvim_buf_is_loaded(buf)
    vim.fn.bufload(buf)
    vim.bo[buf].buflisted = true
    return M.hold(buf, false, loaded)
  elseif follow_revision and source.revision then
    local buf, loaded = diffthis.revision_buf(repo, source.revision, source.path)
    return buf and M.hold(buf, not loaded, loaded)
  end
  local text, err = repo:blob(source.oid, source.path, nil, repo:filter(source.path))
  if not text then
    return git.notify_error(err)
  end
  return readonly(("gitsigns-blob://%s//%s:%s"):format(repo.gitdir, source.oid, source.path), source.path, function(buf)
    diffthis.populate(buf, text)
  end)
end

-- Index previews -----------------------------------------------------------------------------

--- The index side of a review: a buffer of its own that update_index_preview changes in place, so
--- that windows keep their position while hunks are staged.
function M.index_preview(repo, oid, path)
  local text, err = repo:blob(oid, path, nil, repo:filter(path))
  if not text then
    return git.notify_error(err)
  end
  local buf = api.nvim_create_buf(false, true)
  local bo = vim.bo[buf]
  bo.undolevels = -1
  diffthis.populate(buf, text)
  bo.buftype, bo.bufhidden, bo.modifiable = "nowrite", "wipe", false
  api.nvim_buf_set_name(buf, ("gitsigns-index://%s//%d:%s"):format(repo.gitdir, buf, path))
  M.set_filetype(buf, path)
  return M.hold(buf, true, false)
end

--- Change the lines of a preview that differ in another blob; false when it cannot be read.
function M.update_index_preview(repo, buf, oid, path)
  local text, err = repo:blob(oid, path, nil, repo:filter(path))
  if not text then
    git.notify_error(err)
    return false
  elseif not api.nvim_buf_is_valid(buf) then
    return false
  end
  local scratch = api.nvim_create_buf(false, true)
  diffthis.populate(scratch, text)
  local new, old = api.nvim_buf_get_lines(scratch, 0, -1, false), api.nvim_buf_get_lines(buf, 0, -1, false)
  local from, bo = vim.bo[scratch], vim.bo[buf]
  bo.modifiable = true
  for _, option in ipairs({ "fileencoding", "fileformat", "bomb", "endofline" }) do
    bo[option] = from[option]
  end
  api.nvim_buf_delete(scratch, { force = true })
  -- 'diffopt' must not hide a difference here.
  local edits = vim.text.diff(table.concat(old, "\n") .. "\n", table.concat(new, "\n") .. "\n", { result_type = "indices" })
  for i = #edits, 1, -1 do
    local old_start, old_count, new_start, new_count = unpack(edits[i])
    local first = old_count == 0 and old_start or old_start - 1
    api.nvim_buf_set_lines(buf, first, first + old_count, true, vim.list_slice(new, new_start, new_start + new_count - 1))
  end
  bo.modifiable, bo.modified = false, false
  return true
end

return M
