-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- Buffers that show a file at a revision, and diff mode against them.
local M = {}

local api = vim.api
local git = require("weld.git")
local Repo = require("weld.git.repo")

--- Put stored text in a buffer. CRLF text gets fileformat=dos so that writing restores its bytes.
local function populate(buf, text, encoding)
  local bo = vim.bo[buf]
  bo.modifiable = true
  local lines = vim.list_slice(text)
  bo.endofline = lines[#lines] == ""
  if bo.endofline then
    lines[#lines] = nil
  end
  local dos = #lines > 0
  for i, l in ipairs(lines) do
    dos = dos and (l:sub(-1) == "\r" or (i == #lines and not bo.endofline))
  end
  bo.fileformat = dos and "dos" or "unix"
  if dos then
    for i, l in ipairs(lines) do
      lines[i] = l:gsub("\r$", "")
    end
  end
  bo.fileencoding = encoding or "utf-8"
  bo.bomb = lines[1] ~= nil and vim.startswith(lines[1], "\239\187\191")
  if bo.bomb then
    lines[1] = lines[1]:sub(4)
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  bo.modified = false
end

--- Write an edited index buffer (":0") back to the index.
local function write_index(buf, repo, path)
  local s = git.attached(buf)
  local mode = s and s.mode or repo:index_info(path).mode or "100644"
  local filtered = repo:filter(path) ~= nil
  local text = git.buf_text(buf)
  local err = repo:lock(function()
    local oid, e = repo:hash_object(text, filtered and path or nil)
    return e or repo:update_index(mode, oid, path, true)
  end)
  if err then
    return git.notify_error(err)
  end
  if api.nvim_buf_is_valid(buf) then
    vim.bo[buf].modified = false
  end
end

--- The buffer that shows `path` at `revision` (":0" for the index). Must run in a task.
--- Returns nil after reporting when there is no such file.
function M.revision_buf(repo, revision, path, encoding, scheme)
  local name = ("%s://%s//%s:%s"):format(scheme or "gitsigns", repo.gitdir, revision, path)
  local function find()
    return vim.fn.bufexists(name) == 1 and vim.fn.bufnr("^" .. vim.fn.escape(name, "*?,{}\\[]") .. "$") or nil
  end
  local buf = find()
  if buf and api.nvim_buf_is_loaded(buf) and api.nvim_buf_line_count(buf) > 0 and vim.b[buf].weld_revision then
    return buf
  end
  local text = repo:revision_text(revision, path, encoding, repo:filter(path))
  if not text then
    git.notify_error(("%s does not exist in %s"):format(path, revision))
    return
  end
  buf = find() -- it may have come or gone while git ran
  if not buf then
    buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_name(buf, name)
    vim.bo[buf].bufhidden = "wipe"
    if revision == ":0" then
      api.nvim_create_autocmd("BufWriteCmd", {
        buffer = buf,
        callback = function()
          Repo.async(write_index, buf, repo, path)
        end,
      })
    end
  end
  vim.b[buf].weld_revision = revision
  vim.bo[buf].swapfile = false
  populate(buf, text, encoding)
  if revision == ":0" then
    vim.bo[buf].buftype = "acwrite"
  else
    vim.bo[buf].buftype = "nowrite"
    vim.bo[buf].modifiable = false
  end
  vim.bo[buf].filetype = vim.filetype.match({ buf = buf, filename = path }) or ""
  if not scheme then
    git.attach(buf)
  end
  return buf
end

--- BufReadCmd of gitsigns:// names: load or reload the revision.
function M.read(buf)
  local gitdir, revision, path = api.nvim_buf_get_name(buf):match("^gitsigns://(.-)//(:?[^:]+):(.+)$")
  if not gitdir then
    return
  end
  Repo.async(function()
    local repo = Repo.get_open(gitdir) or Repo.get(vim.fs.dirname(gitdir))
    if not repo then
      return
    end
    local s = git.attached(buf)
    local text = repo:revision_text(revision, path, s and s.encoding, repo:filter(path))
    if text and api.nvim_buf_is_valid(buf) then
      populate(buf, text, s and s.encoding)
      vim.bo[buf].modifiable = revision == ":0"
      if vim.bo[buf].filetype == "" then
        vim.bo[buf].filetype = vim.filetype.match({ buf = buf, filename = path }) or ""
      end
      git.attach(buf)
    end
    repo:unref()
  end)
end

--- Reload the index buffer shown in diff mode next to s, after staging.
function M.update(s)
  if s.is_revision_buf then
    return
  end
  local name = ("gitsigns://%s//%s:%s"):format(s.repo.gitdir, s.revision or ":0", s.relpath)
  for _, win in ipairs(api.nvim_list_wins()) do
    local buf = api.nvim_win_get_buf(win)
    if vim.wo[win].diff and api.nvim_buf_get_name(buf) == name then
      if vim.bo[buf].modified and vim.fn.confirm("The git index has changed and the buffer was changed as well.", "&OK\n&Load File", 1) ~= 2 then
        return
      end
      M.read(buf)
      vim.schedule(function()
        if api.nvim_win_is_valid(win) then
          api.nvim_win_call(win, vim.cmd.diffupdate)
        end
      end)
      return
    end
  end
end

local function norm(revision)
  return (revision:gsub("^([~^])", "HEAD%1"))
end

local function split_revision(s, revision, split)
  local win = api.nvim_get_current_win()
  local buf = M.revision_buf(s.repo, revision, s.relpath, s.encoding)
  if not buf then
    return
  end
  local vertical = not vim.o.diffopt:find("horizontal")
  vim.cmd.diffsplit({
    api.nvim_buf_get_name(buf),
    magic = { file = false, bar = false },
    mods = { vertical = vertical, split = split, keepalt = true },
  })
  api.nvim_set_current_win(win)
  api.nvim_create_autocmd("BufHidden", {
    buffer = buf,
    callback = function()
      if not api.nvim_win_is_valid(win) then
        return
      end
      for _, w in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(win))) do
        if w ~= win and vim.wo[w].diff and api.nvim_win_get_buf(w) ~= buf then
          return
        end
      end
      vim.wo[win].diff = false
    end,
  })
end

--- Diff the buffer against the index, or a revision. A conflicted file opens ours and theirs.
function M.diffthis(s, base)
  if vim.wo.diff then
    return
  end
  if not base and s.conflict then
    split_revision(s, ":2", "aboveleft")
    split_revision(s, ":3", "belowright")
  else
    split_revision(s, base and norm(base) or s.revision or ":0", "aboveleft")
  end
end

--- Show the file at a revision in the current window; returns the state of the new buffer.
function M.show(s, revision, opts)
  opts = opts or {}
  local rev, path = revision:match("^(:?[^:]+):(.+)$")
  local buf = M.revision_buf(s.repo, norm(rev or revision), path or opts.path or s.relpath, s.encoding)
  if not buf then
    return
  end
  vim.cmd("normal! m'")
  api.nvim_win_set_buf(0, buf)
  for _ = 1, 100 do
    local shown = git.attached(buf)
    if shown and shown.hunks then
      return shown
    end
    Repo.await(function(resume)
      vim.defer_fn(resume, 20)
    end)
  end
end

--- Open a commit with its message and diff. `open` is "edit", "vsplit" or "tabnew".
function M.show_commit(s, sha, open)
  local format = "commit %H%ntree %T%nparent %P%nauthor %an <%ae> %ad%ncommitter %cn <%ce> %cd%n%n%B"
  local out, err = s.repo:git({ "show", "--unified=0", "--no-show-signature", "--encoding=UTF-8", "--format=format:" .. format, sha, "--" })
  if err then
    return git.notify_error(err)
  end
  local name = ("gitsigns://%s//%s"):format(s.repo.gitdir, sha)
  local buf = vim.fn.bufexists(name) == 1 and vim.fn.bufnr("^" .. vim.fn.escape(name, "*?,{}\\[]") .. "$")
  if not buf then
    buf = api.nvim_create_buf(true, true)
    api.nvim_buf_set_name(buf, name)
    api.nvim_buf_set_lines(buf, 0, -1, false, Repo.lines(out))
    local bo = vim.bo[buf]
    bo.modifiable, bo.buftype, bo.filetype, bo.bufhidden = false, "nofile", "git", "wipe"
  end
  if open ~= "edit" then
    vim.cmd[open]({ mods = { keepalt = true } })
  end
  api.nvim_win_set_buf(0, buf)
end

return M
