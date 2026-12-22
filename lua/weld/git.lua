-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- Hunk signs, staging and navigation on buffers of a git repository, configured like LazyVim.
local M = {}

local api = vim.api
local Hunks = require("weld.git.hunks")
local Repo = require("weld.git.repo")

local GLYPH = {
  add = "▎",
  change = "▎",
  delete = "",
  topdelete = "",
  changedelete = "▎",
  untracked = "▎",
}
local SIGN_PRIORITY = 6
local MAX_FILE_LENGTH = 40000
local UPDATE_DEBOUNCE = 100

local ns = api.nvim_create_namespace("gitsigns_signs_")
local ns_staged = api.nvim_create_namespace("gitsigns_signs_staged")
local group = api.nvim_create_augroup("WeldGit", { clear = true })

--- Attached buffers. Fields: buf, repo, relpath, file, encoding, revision, oid, mode, conflict, crlf,
--- base/base_head (index and HEAD text), hunks/staged, tick (changedtick they belong to), undo (stack
--- of staged hunks).
local cache = {}
local signs_enabled = true

local function warn(msg)
  api.nvim_echo({ { msg, "WarningMsg" } }, false, {})
end

function M.notify_error(msg)
  vim.notify(msg, vim.log.levels.ERROR, { title = "gitsigns" })
end

local function alive(s)
  return cache[s.buf] == s and api.nvim_buf_is_loaded(s.buf)
end

--- The state of an attached buffer.
function M.attached(buf)
  return cache[(buf or 0) == 0 and api.nvim_get_current_buf() or buf]
end

-- Buffer text --------------------------------------------------------------------------------

local function strip_cr(lines, last_is_content)
  local ret = {}
  for i, l in ipairs(lines) do
    ret[i] = (i == #lines and last_is_content) and l or (l:gsub("\r$", ""))
  end
  return ret
end

--- The bytes the buffer would be written as, split in lines and still in utf-8.
local function file_lines(buf, fileformat)
  local bo = vim.bo[buf]
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local eol = bo.endofline
  if eol and #lines == 1 and lines[1] == "" then
    -- Neovim shows one line for a zero-byte file too.
    eol = api.nvim_buf_call(buf, function()
      return vim.fn.wordcount().bytes > 0
    end)
  end
  if eol then
    lines[#lines + 1] = ""
  end
  if (fileformat or bo.fileformat) == "dos" then
    for i = 1, #lines - 1 do
      lines[i] = lines[i] .. "\r"
    end
  end
  if bo.bomb then
    lines[1] = "\239\187\191" .. lines[1]
  end
  return lines
end

--- The bytes the buffer would be written as.
function M.buf_text(buf, fileformat)
  return Repo.iconv(table.concat(file_lines(buf, fileformat), "\n"), "utf-8", M.encoding(buf))
end

function M.encoding(buf)
  local enc = vim.bo[buf].fileencoding
  return enc == "" and "utf-8" or enc
end

-- Git's heuristic: automatic line ending conversion leaves binary content alone.
local function is_binary(text)
  if text:find("\0", 1, true) or text:find("\r[^\n]") or text:sub(-1) == "\r" then
    return true
  end
  local _, odd = text:gsub("[\1-\7\11\14-\26\28-\31\127]", "")
  return odd > 0 and odd > math.floor((#text - odd) / 128)
end

--- Buffer text as git would compare it with the index.
local function buffer_lines(s)
  -- A buffer of a revision shows stored bytes; bring back only the CRs hidden by fileformat=dos.
  local lines = file_lines(s.buf)
  if s.crlf and not s.filter and not s.is_revision_buf then
    -- Git converts bytes, so utf-16 line endings are not converted.
    if Repo.iconv("\r\n", "utf-8", s.encoding) == "\r\n" and (s.crlf == "text" or not is_binary(table.concat(lines, "\n"))) then
      return strip_cr(lines, lines[#lines] ~= "")
    end
  end
  return lines
end

--- Lines of the base as they appear in the buffer.
local function to_buffer(s, lines, no_nl_at_eof)
  if vim.bo[s.buf].fileformat == "dos" and (s.filter or s.crlf ~= "text") then
    return strip_cr(lines, no_nl_at_eof)
  end
  return lines
end
M.to_buffer = to_buffer

-- Status -------------------------------------------------------------------------------------

local function set_status(buf, status)
  local old = vim.b[buf].gitsigns_status_dict
  if old then
    status = vim.tbl_extend("force", old, status)
  end
  if vim.deep_equal(old, status) then
    return
  end
  local text = {}
  for _, part in ipairs({ { "+", status.added }, { "~", status.changed }, { "-", status.removed } }) do
    if (part[2] or 0) > 0 then
      text[#text + 1] = part[1] .. part[2]
    end
  end
  vim.b[buf].gitsigns_head = status.head or ""
  vim.b[buf].gitsigns_status_dict = status
  vim.b[buf].gitsigns_status = table.concat(text, " ")
  api.nvim_exec_autocmds("User", { pattern = "GitSignsUpdate", modeline = false, data = { buffer = buf } })
end

-- Signs --------------------------------------------------------------------------------------

local HL = {
  add = "Add",
  change = "Change",
  delete = "Delete",
  topdelete = "Topdelete",
  changedelete = "Changedelete",
  untracked = "Untracked",
}

--- Place the signs of lines top..bot that were not placed since the last update.
local function draw(s, top, bot)
  if not signs_enabled or not s.hunks or s.tick ~= api.nvim_buf_get_changedtick(s.buf) then
    return
  end
  for _, layer in ipairs({ { ns, s.hunks, "", s.oid == nil }, { ns_staged, s.staged, "Staged", false } }) do
    local hunks = layer[2]
    for i, hunk in ipairs(hunks) do
      if hunk.added.start > bot + 1 then
        break
      elseif hunk.vend >= top - 1 then
        for _, sign in ipairs(Hunks.calc_signs(hunks[i - 1], hunk, hunks[i + 1], top, bot, layer[4])) do
          if not s.drawn[sign.lnum] then
            s.drawn[sign.lnum] = true
            local name = "GitSigns" .. layer[3] .. HL[sign.type]
            pcall(api.nvim_buf_set_extmark, s.buf, layer[1], sign.lnum - 1, 0, {
              sign_text = GLYPH[sign.type],
              priority = SIGN_PRIORITY,
              sign_hl_group = name,
              cursorline_hl_group = name .. "Cul",
              -- Drop the sign with its line until the next update.
              invalidate = true,
              undo_restore = false,
            })
          end
        end
      end
    end
  end
end

local function clear_signs(buf)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  api.nvim_buf_clear_namespace(buf, ns_staged, 0, -1)
end

local function redraw_signs(s)
  clear_signs(s.buf)
  s.drawn = {}
  for _, win in ipairs(vim.fn.win_findbuf(s.buf)) do
    draw(s, vim.fn.line("w0", win), vim.fn.line("w$", win))
  end
end

function M.signs_enabled()
  return signs_enabled
end

function M.toggle_signs(state)
  if state == nil then
    state = not signs_enabled
  end
  signs_enabled = state
  for _, s in pairs(cache) do
    redraw_signs(s)
  end
  return state
end

-- Diffing ------------------------------------------------------------------------------------

local function diff(old, new, greedy)
  local opts = Hunks.diff_opts()
  if greedy then
    opts.linematch = nil
  end
  return Hunks.from_indices(old, new, Repo.diff_indices(old, new, opts))
end

--- Forget the hunks and the git side they were computed from.
local function invalidate(s)
  s.tick, s.base, s.base_head, s.blame = nil, nil, nil, nil
end

local function refresh_info(s)
  local info = s.repo:index_info(s.relpath)
  if s.revision and not vim.startswith(s.revision, ":") then
    local out = s.repo:git({ "rev-parse", "--verify", "--quiet", s.revision .. ":" .. s.relpath })
    info.oid = out ~= "" and vim.trim(out) or nil
    info.missing = info.oid == nil
  end
  s.oid, s.mode, s.conflict, s.crlf, s.missing = info.oid, info.mode, info.conflict, info.crlf, info.missing
  return info
end

local function compute(s)
  local tick = api.nvim_buf_get_changedtick(s.buf)
  if s.base and s.tick == tick then
    return
  end
  if not s.base then
    s.filter = s.repo:filter(s.relpath)
    local err
    if s.oid then
      s.base, err = s.repo:blob(
        s.revision and not vim.startswith(s.revision, ":") and s.revision .. ":" .. s.relpath or s.oid,
        s.relpath,
        s.encoding,
        s.filter
      )
      if err and s.filter then
        vim.notify_once(err, vim.log.levels.ERROR, { title = "gitsigns" })
        return
      end
    end
    s.base = s.base or { "" }
    -- Staged signs compare with HEAD; a buffer of a commit compares with that commit's parent.
    local tree = s.is_revision_buf and s.revision and not vim.startswith(s.revision, ":")
    s.base_head = nil
    if tree or not s.revision or vim.startswith(s.revision, ":") then
      s.base_head = s.repo:revision_text(tree and s.revision .. "^" or "HEAD", s.relpath, s.encoding, s.filter) or { "" }
    end
    if not alive(s) then
      return
    end
  end
  local base, base_head = s.base, s.base_head
  local text = buffer_lines(s)
  local hunks = diff(base, text)
  local staged = base_head and Hunks.filter_common(diff(base_head, text), hunks) or {}
  if not alive(s) then
    return
  end
  if s.base ~= base or api.nvim_buf_get_changedtick(s.buf) ~= tick then
    s.again = true
    return
  end
  s.hunks, s.staged, s.tick, s.text = hunks, staged, tick, text
  redraw_signs(s)
  set_status(s.buf, vim.tbl_extend("force", Hunks.summary(hunks), { head = s.repo.head }))
end

--- Bring s.hunks up to date with the buffer and the index. Must run in a task.
local function update(s)
  if s.running then
    s.again = true
    Repo.await(function(resume)
      table.insert(s.waiters, resume)
    end)
    return
  end
  s.running = true
  local ok, err
  repeat
    s.again = false
    ok, err = pcall(compute, s)
  until not ok or not s.again or not alive(s)
  s.running = false
  local waiters = s.waiters
  s.waiters = {}
  for _, resume in ipairs(waiters) do
    vim.schedule(resume)
  end
  if not ok then
    error(err, 0)
  end
end

local function in_view(buf)
  return vim.iter(api.nvim_tabpage_list_wins(0)):any(function(win)
    return api.nvim_win_get_buf(win) == buf
  end)
end

local function update_in_view(s)
  if in_view(s.buf) then
    s.deferred = false
    update(s)
  else
    s.deferred = true
  end
end

local function update_debounced(s)
  s.timer = s.timer or assert(vim.uv.new_timer())
  s.timer:start(UPDATE_DEBOUNCE, 0, vim.schedule_wrap(function()
    if alive(s) then
      Repo.async(update_in_view, s)
    end
  end))
end

--- Re-read the index and diff again. Used after something outside the editor touched the files.
function M.refresh(buf)
  local s = M.attached(buf)
  if s then
    Repo.async(function()
      refresh_info(s)
      if alive(s) then
        invalidate(s)
        update_in_view(s)
      end
    end)
  else
    M.attach(buf)
  end
end

--- Run fn(s, ...) in a task on the current buffer, once its hunks are up to date.
local function with_hunks(fn)
  return function(...)
    local s, args, n = M.attached(), { ... }, select("#", ...)
    if s then
      Repo.async(function()
        if s.tick ~= api.nvim_buf_get_changedtick(s.buf) then
          update(s)
        end
        if alive(s) and s.hunks then
          fn(s, unpack(args, 1, n))
        end
      end)
    end
  end
end

--- Like with_hunks for an action on the index: fn(s, lnum, ...) runs after the previous one finished,
--- gets the cursor line it was called on, and returns an error message.
local function with_index(fn)
  return function(...)
    local s, args, n = M.attached(), { ... }, select("#", ...)
    if not s then
      return
    end
    local lnum = api.nvim_win_get_cursor(0)[1]
    Repo.async(function()
      local err = s.repo:lock(function()
        if not alive(s) then
          return
        end
        update(s)
        return alive(s) and fn(s, lnum, unpack(args, 1, n)) or nil
      end)
      if err then
        M.notify_error(err)
      end
      if alive(s) then
        update(s)
        require("weld.git.diffthis").update(s)
      end
    end)
  end
end
M.with_hunks = with_hunks

-- Attaching ----------------------------------------------------------------------------------

local function detach(buf, keep_signs)
  local s = cache[buf]
  if not s then
    return
  end
  cache[buf] = nil
  s.stop_watching()
  s.repo:unref()
  if s.timer then
    s.timer:close()
  end
  if api.nvim_buf_is_loaded(buf) and not keep_signs then
    clear_signs(buf)
    vim.b[buf].gitsigns_head = nil
    vim.b[buf].gitsigns_status_dict = nil
    vim.b[buf].gitsigns_status = nil
    api.nvim_exec_autocmds("User", { pattern = "GitSignsUpdate", modeline = false, data = { buffer = buf } })
  end
end

local function follow_rename(s)
  s.orig_relpath = s.orig_relpath or s.relpath
  local new = s.repo:renames("HEAD")[s.orig_relpath]
  if not new then
    if s.orig_relpath == s.relpath or not s.repo:index_info(s.orig_relpath).oid then
      return
    end
    new, s.orig_relpath = s.orig_relpath, nil
  end
  if not alive(s) then
    return
  end
  s.relpath, s.file = new, s.repo.toplevel .. "/" .. new
  if vim.fn.bufexists(s.file) == 0 then
    local ignored = vim.o.eventignore
    vim.o.eventignore = "BufFilePre,BufFilePost"
    local old = api.nvim_buf_get_name(s.buf)
    api.nvim_buf_set_name(s.buf, s.file)
    vim.o.eventignore = ignored
    -- Renaming leaves an unlisted buffer with the old name behind.
    local leftover = vim.fn.bufnr("^" .. vim.fn.escape(old, "*?,{}\\[]") .. "$")
    if leftover > 0 and leftover ~= s.buf then
      pcall(api.nvim_buf_delete, leftover, {})
    end
  end
  refresh_info(s)
end

local function repo_changed(s)
  if not alive(s) then
    return
  end
  set_status(s.buf, { head = s.repo.head })
  local oid, mode = s.oid, s.mode
  refresh_info(s)
  if not alive(s) then
    return
  end
  if s.oid ~= oid or s.mode ~= mode or s.head_oid ~= s.repo.head_oid then
    invalidate(s)
  end
  s.head_oid = s.repo.head_oid
  if oid and not s.oid and not s.is_revision_buf then
    follow_rename(s)
    if not alive(s) then
      return
    end
  end
  update_in_view(s)
end

local function set_keymaps(buf)
  local function map(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { buffer = buf, desc = desc, silent = true })
  end
  local function nav(direction, diff_key)
    return function()
      if vim.wo.diff then
        vim.cmd.normal({ diff_key, bang = true })
      else
        M.nav_hunk(direction)
      end
    end
  end
  map("n", "]h", nav("next", "]c"), "Next Hunk")
  map("n", "[h", nav("prev", "[c"), "Prev Hunk")
  map("n", "]H", function() M.nav_hunk("last") end, "Last Hunk")
  map("n", "[H", function() M.nav_hunk("first") end, "First Hunk")
  map({ "n", "x" }, "<leader>ghs", ":Gitsigns stage_hunk<CR>", "Stage Hunk")
  map({ "n", "x" }, "<leader>ghr", ":Gitsigns reset_hunk<CR>", "Reset Hunk")
  map("n", "<leader>ghS", M.stage_buffer, "Stage Buffer")
  map("n", "<leader>ghu", M.undo_stage_hunk, "Undo Stage Hunk")
  map("n", "<leader>ghR", M.reset_buffer, "Reset Buffer")
  map("n", "<leader>ghp", M.preview_hunk_inline, "Preview Hunk Inline")
  map("n", "<leader>ghb", function() M.blame_line({ full = true }) end, "Blame Line")
  map("n", "<leader>ghB", function() M.blame() end, "Blame Buffer")
  map("n", "<leader>ghd", function() M.diffthis() end, "Diff This")
  map("n", "<leader>ghD", function() M.diffthis("~") end, "Diff This ~")
  map({ "o", "x" }, "ih", ":<C-U>Gitsigns select_hunk<CR>", "GitSigns Select Hunk")
end

--- Attach in a task. Buffers named gitsigns://<gitdir>//<rev>:<path> show a revision.
local function attach(buf)
  if cache[buf] or not api.nvim_buf_is_loaded(buf) or api.nvim_buf_line_count(buf) > MAX_FILE_LENGTH then
    return
  end
  local name = api.nvim_buf_get_name(buf)
  local gitdir, revision, relpath = name:match("^gitsigns://(.-)//(:?[^:]+):(.+)$")
  local file, repo
  if gitdir then
    repo = Repo.get_open(gitdir)
    -- Conflict stages compare with the common ancestor.
    revision = revision:match("^:[1-3]") and ":1" or revision ~= ":0" and revision or nil
  else
    if name == "" or vim.bo[buf].buftype ~= "" then
      return
    end
    file = vim.uv.fs_realpath(name) or name
    if vim.fn.isdirectory(file) == 1 then
      return
    end
    repo = Repo.get(vim.fs.dirname(file))
    relpath = repo and vim.fs.relpath(repo.toplevel, file)
  end
  if not repo then
    return
  end
  local s = {
    buf = buf,
    repo = repo,
    revision = revision,
    is_revision_buf = gitdir ~= nil,
    waiters = {},
    undo = {},
    head_oid = repo.head_oid,
    drawn = {},
  }
  local info
  if relpath and not (file and vim.startswith(file, repo.gitdir .. "/")) then
    s.relpath = relpath
    info = refresh_info(s)
  end
  local usable = api.nvim_buf_is_loaded(buf) and not cache[buf] and api.nvim_buf_get_name(buf) == name
  if usable then
    set_status(buf, { head = repo.head, root = repo.toplevel, gitdir = repo.gitdir })
  end
  if
    not usable
    or not info
    -- Neither ignored nor untracked files get signs; `git add -N` makes them eligible.
    or (not info.oid and not info.missing and not info.conflict)
    or repo:check_attr("diff", relpath) == "unset"
    or not api.nvim_buf_is_loaded(buf)
    or cache[buf]
  then
    repo:unref()
    return
  end
  s.file = repo.toplevel .. "/" .. s.relpath
  s.encoding = M.encoding(buf)
  s.stop_watching = repo:on_update(function()
    repo_changed(s)
  end)
  set_keymaps(buf)
  cache[buf] = s
  api.nvim_buf_attach(buf, false, {
    on_lines = function(_, _, _, first, last_old, last_new, bytes)
      if cache[buf] ~= s then
        return true
      elseif first == last_old and last_old == last_new and bytes == 0 then
        return
      end
      s.blame = nil
      update_debounced(s)
    end,
    on_reload = function()
      if cache[buf] == s then
        s.tick, s.encoding, s.base = nil, M.encoding(buf), nil
        update_debounced(s)
      end
    end,
    on_detach = function()
      -- Keep the signs: a reload detaches and attaches again.
      if cache[buf] == s then
        detach(buf, true)
      end
    end,
  })
  update_in_view(s)
end

function M.attach(buf)
  Repo.async(attach, (buf or 0) == 0 and api.nvim_get_current_buf() or buf)
end

-- Hunks at the cursor or in a range ----------------------------------------------------------

--- The unstaged hunk on line lnum, or the part of the hunks within {first, last}.
local function unstaged_hunk(s, lnum, range)
  local hunks = Hunks.diff_opts().linematch and diff(s.base, s.text, true) or s.hunks
  local line_count = api.nvim_buf_line_count(s.buf)
  if not range then
    return Hunks.find(lnum, hunks, line_count)
  elseif #s.text == 1 and s.text[1] == "" then
    -- The only visible row stands for the deletion of everything.
    return hunks[1]
  end
  return Hunks.create_partial(hunks, range[1], range[2], s.base, s.text)
end

--- The staged hunk on line lnum or within the range, in index coordinates so that its reverse
--- applies to the index, and how many lines further down the buffer shows it.
local function staged_hunk(s, lnum, range)
  if not s.base_head then
    return
  end
  local hunks = diff(s.base_head, s.base, true)
  local function to_index(at)
    local ret = at
    for _, h in ipairs(s.hunks) do
      if at > h.vend then
        ret = ret - (h.added.count - h.removed.count)
      end
    end
    return ret
  end
  local line_count = #s.base - (s.base[#s.base] == "" and 1 or 0)
  if range then
    return Hunks.create_partial(hunks, to_index(range[1]), to_index(range[2]), s.base_head, s.base)
  end
  local index_lnum = to_index(lnum)
  return Hunks.find(index_lnum, hunks, line_count), lnum - index_lnum
end
M.unstaged_hunk, M.staged_hunk = unstaged_hunk, staged_hunk

-- Staging ------------------------------------------------------------------------------------

local function ensure_in_index(s)
  if s.oid and not s.conflict then
    return
  end
  local err
  if s.oid then
    -- Resolve to the common ancestor, which is what the hunks compare with.
    err = s.repo:update_index(s.mode, s.oid, s.relpath, true)
  else
    _, err = s.repo:git({ "add", "--intent-to-add", "--", s.relpath })
  end
  refresh_info(s)
  return err
end

--- A filtered file is staged whole: the hunks go into the checked out form of the index content.
local function stage_filtered(s, hunks)
  local function hash(lines)
    return s.repo:hash_object(Repo.iconv(table.concat(lines, "\n"), "utf-8", s.encoding), s.relpath)
  end
  local base, err = hash(s.base)
  if base ~= s.repo:index_info(s.relpath).oid then
    return err or "Index changed; refresh before staging"
  end
  local new
  new, err = hash(Hunks.apply_to_text(s.base, hunks))
  return err or s.repo:update_index(s.mode, new, s.relpath)
end

--- Apply hunks to the index; returns an error message. For with_index actions.
local function apply_to_index(s, hunks, invert)
  if s.filter and invert then
    return "Unstaging hunks is not supported for files with Git filters"
  end
  local err = ensure_in_index(s)
  if not err and s.filter then
    err = stage_filtered(s, hunks)
  elseif not err then
    local patch = table.concat(Hunks.create_patch(s.relpath, hunks, s.mode, invert), "\n") .. "\n"
    _, err = s.repo:git(
      { "apply", "--whitespace=nowarn", "--cached", "--unidiff-zero", "-" },
      Repo.iconv(patch, "utf-8", s.encoding)
    )
  end
  refresh_info(s)
  invalidate(s)
  if not err then
    vim.schedule(function()
      api.nvim_exec_autocmds("User", { pattern = "GitSignsChanged", modeline = false, data = { file = s.file } })
    end)
  end
  return err
end

--- Make an action repeatable with `.`
local function repeatable(fn)
  return function(...)
    local args, n = { ... }, select("#", ...)
    M._repeat_action = function()
      fn(unpack(args, 1, n))
    end
    vim.go.operatorfunc = "v:lua.require'weld.git'._repeat_action"
    vim.cmd("normal! g@l")
  end
end

--- Stage the hunk under the cursor or the lines {first, last}; on a staged hunk, unstage it.
M.stage_hunk = repeatable(with_index(function(s, lnum, range)
  local hunk = unstaged_hunk(s, lnum, range)
  local invert = hunk == nil
  hunk = hunk or staged_hunk(s, lnum, range)
  if not hunk then
    warn("No hunk to stage")
    return
  end
  local err = apply_to_index(s, { hunk }, invert)
  if err then
    return err
  elseif s.filter then
    s.undo = {}
  elseif invert then
    -- It is no longer there to be undone.
    s.undo = vim.tbl_filter(function(h)
      return not (vim.deep_equal(h.added.lines, hunk.added.lines) and vim.deep_equal(h.removed.lines, hunk.removed.lines))
    end, s.undo)
  else
    table.insert(s.undo, hunk)
  end
end))

M.undo_stage_hunk = with_index(function(s)
  local hunk = s.undo[#s.undo]
  if not hunk then
    print("No hunks to undo")
    return
  end
  local err = apply_to_index(s, { hunk }, true)
  if not err then
    table.remove(s.undo)
  end
  return err
end)

M.stage_buffer = with_index(function(s)
  local hunks = s.hunks
  if #hunks == 0 then
    print("No unstaged changes in file to stage")
    return
  end
  local err = apply_to_index(s, hunks)
  if not err then
    s.undo = s.filter and {} or vim.list_extend(s.undo, hunks)
  end
  return err
end)

M.reset_buffer_index = with_index(function(s)
  local _, err = s.repo:git({ "reset", "-q", "--", s.relpath })
  s.undo = {}
  refresh_info(s)
  invalidate(s)
  return err
end)

local function reset(s, hunk)
  local first = hunk.type == "delete" and hunk.added.start or hunk.added.start - 1
  if hunk.removed.no_nl_at_eof ~= hunk.added.no_nl_at_eof then
    local eol = hunk.added.no_nl_at_eof or false
    vim.bo[s.buf].endofline = eol
    vim.bo[s.buf].fixendofline = eol
  end
  api.nvim_buf_set_lines(
    s.buf, first, first + hunk.added.count, false,
    to_buffer(s, hunk.removed.lines, hunk.removed.no_nl_at_eof)
  )
end

M.reset_hunk = repeatable(with_hunks(function(s, range)
  local hunk = unstaged_hunk(s, api.nvim_win_get_cursor(0)[1], range)
  if not hunk then
    return warn("No hunk to reset")
  end
  reset(s, hunk)
end))

M.reset_buffer = with_hunks(function(s)
  if #s.hunks == 0 then
    return warn("No unstaged changes in the buffer to reset")
  end
  for i = #s.hunks, 1, -1 do
    reset(s, s.hunks[i])
  end
end)

-- Navigation ---------------------------------------------------------------------------------

M.nav_hunk = function(direction)
  local count = vim.v.count1
  with_hunks(function(s)
    local message = not vim.o.shortmess:find("S")
    local hunks = Hunks.diff_opts().linematch and diff(s.base, s.text, true) or s.hunks
    if #hunks == 0 then
      return message and warn("No hunks")
    end
    local line_count = api.nvim_buf_line_count(s.buf)
    local line = api.nvim_win_get_cursor(0)[1]
    local index
    for _ = 1, count do
      index = Hunks.find_nearest(line, hunks, direction, vim.o.wrapscan, line_count)
      if not index then
        return message and warn("No more hunks")
      end
      line = (direction == "next" or direction == "last") and hunks[index].added.start or hunks[index].vend
      line = math.max(math.min(line, line_count), 1)
    end
    local preview = require("weld.git.preview")
    local popup_open = preview.popup_win("hunk") ~= nil
    vim.cmd("normal! m'")
    api.nvim_win_set_cursor(0, { line, vim.fn.getline(line):find("%S") and vim.fn.getline(line):find("%S") - 1 or 0 })
    if vim.tbl_contains(vim.split(vim.o.foldopen, ","), "search") then
      vim.cmd("silent! foldopen!")
    end
    if popup_open then
      preview.close_popup("hunk")
      preview.hunk(s)
    elseif preview.inline_open(s.buf) then
      -- Let CursorMoved clear the old preview first.
      vim.schedule(M.preview_hunk_inline)
    end
    if message then
      api.nvim_echo({ { ("Hunk %d of %d"):format(index, #hunks) } }, false, {})
    end
  end)()
end

--- Operator-pending mode needs the selection now, so this one does not go through a task.
function M.select_hunk()
  local s = M.attached()
  if not s or not s.base then
    return
  end
  if s.tick ~= api.nvim_buf_get_changedtick(s.buf) then
    s.text = buffer_lines(s)
  end
  local opts = Hunks.diff_opts()
  opts.linematch = nil
  local hunks = Hunks.from_indices(s.base, s.text, Repo.diff_indices(s.base, s.text, opts))
  local hunk = Hunks.find(api.nvim_win_get_cursor(0)[1], hunks, api.nvim_buf_line_count(s.buf))
  if hunk then
    vim.cmd("normal! " .. hunk.added.start .. (vim.fn.mode():find("v") and "GoV" or "GV") .. hunk.vend .. "G")
  end
end

-- Views --------------------------------------------------------------------------------------

M.preview_hunk = with_hunks(function(s)
  require("weld.git.preview").hunk(s)
end)

M.preview_hunk_inline = with_hunks(function(s)
  require("weld.git.preview").inline(s)
end)

M.blame_line = with_hunks(function(s, opts)
  require("weld.git.blame").line(s, opts or {})
end)

M.blame = with_hunks(function(s)
  require("weld.git.blame").buffer(s)
end)

M.diffthis = with_hunks(function(s, base)
  require("weld.git.diffthis").diffthis(s, base)
end)

M.show = with_hunks(function(s, revision)
  require("weld.git.diffthis").show(s, revision or "HEAD")
end)

--- Compare with another revision than the index; nil goes back to the index.
M.change_base = with_hunks(function(s, revision)
  s.revision = revision and (revision:gsub("^~", "HEAD~"):gsub("^%^", "HEAD^"))
  refresh_info(s)
  invalidate(s)
  update(s)
end)

function M.browse(opts)
  return require("weld.git.browse").open(opts)
end

function M.build_remote_url(...)
  return require("weld.git.browse").build_remote_url(...)
end

-- Setup --------------------------------------------------------------------------------------

local COMMANDS = {
  "attach", "blame", "blame_line", "change_base", "detach", "diffthis", "nav_hunk", "preview_hunk",
  "preview_hunk_inline", "refresh", "reset_base", "reset_buffer", "reset_buffer_index", "reset_hunk",
  "select_hunk", "show", "stage_buffer", "stage_hunk", "toggle_signs", "undo_stage_hunk",
}

local function command(args)
  local name, arg = args.fargs[1], args.fargs[2]
  if not vim.tbl_contains(COMMANDS, name) then
    return M.notify_error(("%s is not a valid function or action"):format(name or ""))
  elseif name == "stage_hunk" or name == "reset_hunk" then
    M[name](args.range > 0 and { args.line1, args.line2 } or nil)
  elseif name == "blame_line" then
    M.blame_line({ full = arg == "full=true" or arg == "full" })
  elseif name == "detach" then
    detach(api.nvim_get_current_buf())
  elseif name == "reset_base" then
    M.change_base(nil)
  elseif name == "attach" or name == "refresh" or name == "toggle_signs" then
    M[name]()
  else
    M[name](arg)
  end
end

local function mix(color, target)
  local ret = 0
  for _, shift in ipairs({ 16, 8, 0 }) do
    local c = bit.band(bit.rshift(color, shift), 0xff)
    ret = bit.bor(ret, bit.lshift(math.floor(c + (target - c) * 0.5), shift))
  end
  return ret
end

local function highlights()
  -- A link to the first candidate that has colours.
  local function derive(name, ...)
    local function is_set(group)
      local hl = api.nvim_get_hl(0, { name = group, link = false })
      return hl.fg or hl.bg or hl.reverse or hl.ctermfg or hl.ctermbg or hl.cterm and hl.cterm.reverse
    end
    if not is_set(name) then
      api.nvim_set_hl(0, name, { link = vim.iter({ ... }):find(is_set) or (...), default = true })
    end
  end
  derive("GitSignsAdd", "GitGutterAdd", "SignifySignAdd", "DiffAddedGutter", "Added", "DiffAdd")
  derive("GitSignsChange", "GitGutterChange", "SignifySignChange", "DiffModifiedGutter", "Changed", "DiffChange")
  derive("GitSignsDelete", "GitGutterDelete", "SignifySignDelete", "DiffRemovedGutter", "Removed", "DiffDelete")
  derive("GitSignsChangedelete", "GitSignsChange")
  derive("GitSignsTopdelete", "GitSignsDelete")
  derive("GitSignsUntracked", "GitSignsAdd")
  for _, kind in pairs(HL) do
    derive("GitSigns" .. kind .. "Cul", "GitSigns" .. kind)
    -- Staged signs are the same colour at half strength.
    local hl = api.nvim_get_hl(0, { name = "GitSigns" .. kind, link = false })
    local target = vim.o.background == "light" and 255 or 0
    api.nvim_set_hl(0, "GitSignsStaged" .. kind, { fg = hl.fg and mix(hl.fg, target), bg = hl.bg, default = true })
    derive("GitSignsStaged" .. kind .. "Cul", "GitSignsStaged" .. kind)
  end
  derive("GitSignsAddPreview", "GitGutterAddLine", "SignifyLineAdd", "DiffAdd")
  derive("GitSignsDeletePreview", "GitGutterDeleteLine", "SignifyLineDelete", "DiffDelete")
  derive("GitSignsNoEOLPreview", "DiffNoEOL", "Constant")
  derive("GitSignsAddInline", "TermCursor")
  derive("GitSignsDeleteInline", "TermCursor")
  derive("GitSignsChangeInline", "TermCursor")
  derive("GitSignsDeleteLnInline", "GitSignsDeleteInline")
  derive("GitSignsDeleteVirtLn", "GitGutterDeleteLine", "SignifyLineDelete", "DiffDelete")
  derive("GitSignsDeleteVirtLnInLine", "GitSignsDeleteLnInline")
  derive("GitSignsVirtLnum", "GitSignsDeleteVirtLn")
end

function M.setup()
  highlights()
  local function on(event, callback, pattern)
    api.nvim_create_autocmd(event, { group = group, callback = callback, pattern = pattern })
  end
  on("ColorScheme", highlights)
  local paused = false
  on({ "QuickFixCmdPre", "QuickFixCmdPost" }, function(ev)
    paused = ev.event == "QuickFixCmdPre"
  end, "*vimgrep*")
  on({ "BufFilePost", "BufRead", "BufNewFile", "BufWritePost" }, function(ev)
    if not paused then
      M.attach(ev.buf)
    end
  end)
  on("BufFilePre", function(ev)
    detach(ev.buf)
  end)
  on({ "TabEnter", "BufEnter" }, function()
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      local s = cache[api.nvim_win_get_buf(win)]
      if s and s.deferred then
        Repo.async(update_in_view, s)
      end
    end
  end)
  on("OptionSet", function()
    local s = M.attached()
    if s then
      s.tick = nil
      update_debounced(s)
    end
  end, { "fileformat", "bomb", "eol", "diffopt" })
  on("BufWritePost", function(ev)
    if cache[ev.buf] then
      update_debounced(cache[ev.buf])
    end
  end)
  on("BufReadCmd", function(ev)
    require("weld.git.diffthis").read(ev.buf)
  end, "gitsigns://*")
  on("VimLeavePre", function()
    for buf in pairs(cache) do
      detach(buf, true)
    end
  end)

  api.nvim_set_decoration_provider(ns, {
    on_win = function(_, _, buf, top, bot)
      if cache[buf] then
        draw(cache[buf], top + 1, bot + 1)
      end
      return false
    end,
  })

  api.nvim_create_user_command("Gitsigns", command, {
    nargs = "+",
    range = true,
    desc = "Gitsigns subcommands",
    complete = function(lead)
      return vim.tbl_filter(function(name)
        return vim.startswith(name, lead)
      end, COMMANDS)
    end,
  })

  vim.keymap.set({ "n", "x" }, "<leader>gB", function() M.browse() end, { desc = "Git Browse (open)" })
  vim.keymap.set({ "n", "x" }, "<leader>gY", function()
    M.browse({ open = function(url) vim.fn.setreg("+", url) end, notify = false })
  end, { desc = "Git Browse (copy)" })

  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and api.nvim_buf_get_name(buf) ~= "" then
      M.attach(buf)
    end
  end
end

return M
