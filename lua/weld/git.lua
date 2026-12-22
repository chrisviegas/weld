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
--- of staged hunks), file_mode (compare with the file on disk instead of the index).
local cache = {}

--- What the toggle_* actions switch.
M.config = {
  signcolumn = true,
  numhl = false,
  linehl = false,
  word_diff = false,
  show_deleted = false,
  current_line_blame = false,
}

--- Buffers with hunks that are not attached: {ranges = fn(target, greedy), reveal = fn(lnum, foldopen)},
--- ranges being shaped like hunks.
M.nav_sources = {}

local global_base -- what new buffers compare with, when not the index
local log = {} -- {time, message} of reported errors, for :Gitsigns debug_messages

local function warn(msg)
  api.nvim_echo({ { msg, "WarningMsg" } }, false, {})
end

function M.notify_error(msg)
  log[#log + 1] = { vim.uv.hrtime() / 1e6, msg }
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
function M.file_lines(buf, fileformat)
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
  return Repo.iconv(table.concat(M.file_lines(buf, fileformat), "\n"), "utf-8", M.encoding(buf))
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

--- Text as the index would have it. `mode` is the `crlf` of repo:index_info.
function M.normalize_crlf(lines, encoding, mode)
  -- Git converts bytes, so utf-16 line endings are not converted.
  if mode and Repo.iconv("\r\n", "utf-8", encoding) == "\r\n" and (mode == "text" or not is_binary(table.concat(lines, "\n"))) then
    return strip_cr(lines, lines[#lines] ~= "")
  end
  return lines
end

--- Buffer text as git would compare it with the index.
local function buffer_lines(s)
  -- A buffer of a revision shows stored bytes; bring back only the CRs hidden by fileformat=dos.
  local lines = M.file_lines(s.buf)
  if s.filter or s.is_revision_buf or s.file_mode then
    return lines
  end
  return M.normalize_crlf(lines, s.encoding, s.crlf)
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

--- Place a sign of the kind unless the config leaves nothing to show.
function M.place_sign(buf, staged, kind, lnum)
  local config = M.config
  if not (config.signcolumn or config.numhl or config.linehl) then
    return
  end
  local name = (staged and "GitSignsStaged" or "GitSigns") .. HL[kind]
  pcall(api.nvim_buf_set_extmark, buf, staged and ns_staged or ns, lnum - 1, 0, {
    sign_text = config.signcolumn and GLYPH[kind] or "",
    priority = SIGN_PRIORITY,
    sign_hl_group = name,
    cursorline_hl_group = name .. "Cul",
    number_hl_group = config.numhl and name .. "Nr" or nil,
    line_hl_group = config.linehl and name .. "Ln" or nil,
    -- Drop the sign with its line until the next update.
    invalidate = true,
    undo_restore = false,
  })
end

--- Place the signs of lines top..bot that were not placed since the last update.
local function draw(s, top, bot)
  if not s.hunks or s.tick ~= api.nvim_buf_get_changedtick(s.buf) then
    return
  end
  for _, layer in ipairs({ { false, s.hunks, s.oid == nil }, { true, s.staged, false } }) do
    local hunks = layer[2]
    for i, hunk in ipairs(hunks) do
      if hunk.added.start > bot + 1 then
        break
      elseif hunk.vend >= top - 1 then
        for _, sign in ipairs(Hunks.calc_signs(hunks[i - 1], hunk, hunks[i + 1], top, bot, layer[3])) do
          if not s.drawn[sign.lnum] then
            s.drawn[sign.lnum] = true
            M.place_sign(s.buf, layer[1], sign.type, sign.lnum)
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
  return M.config.signcolumn
end

for _, name in ipairs({ "signs", "numhl", "linehl", "word_diff", "current_line_blame", "deleted" }) do
  local key = name == "signs" and "signcolumn" or name == "deleted" and "show_deleted" or name
  M["toggle_" .. name] = function(value)
    if value == nil then
      value = not M.config[key]
    end
    M.config[key] = value
    if key == "current_line_blame" then
      require("weld.git.lineblame").configure()
    else
      for _, s in pairs(cache) do
        for _, hunk in ipairs(s.hunks or {}) do
          hunk.removed_lines = nil
        end
        redraw_signs(s)
      end
      api.nvim__redraw({ valid = false })
    end
    return value
  end
end

-- Diffing ------------------------------------------------------------------------------------

function M.run_diff(old, new, greedy)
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
  if s.file_mode then
    return
  end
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
    if s.file_mode then
      local file = io.open(s.file, "rb")
      s.base = file and vim.split(Repo.iconv(file:read("*a"), s.encoding, "utf-8"), "\n", { plain = true })
      if file then
        file:close()
      end
    elseif s.oid then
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
    if not s.file_mode and (tree or not s.revision or vim.startswith(s.revision, ":")) then
      s.base_head = s.repo:revision_text(tree and s.revision .. "^" or "HEAD", s.relpath, s.encoding, s.filter) or { "" }
    end
    if not alive(s) then
      return
    end
  end
  local base, base_head = s.base, s.base_head
  local text = buffer_lines(s)
  local hunks = M.run_diff(base, text)
  local staged = base_head and Hunks.filter_common(M.run_diff(base_head, text), hunks) or {}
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
--- Without a buffer it does so for all attached ones.
function M.refresh(buf)
  if not buf then
    M.highlights()
    if M.config.current_line_blame then
      require("weld.git.lineblame").configure()
    end
    return vim.tbl_map(M.refresh, vim.tbl_keys(cache))
  end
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
  buf = (buf or 0) == 0 and api.nvim_get_current_buf() or buf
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

M.detach = detach

function M.detach_all()
  vim.tbl_map(M.detach, vim.tbl_keys(cache))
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
--- `force` attaches to untracked files and files with -diff too.
local function attach(buf, force)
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
    revision = revision or (not gitdir and global_base ~= "FILE" and global_base or nil),
    file_mode = not gitdir and global_base == "FILE",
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
    or (not force and not info.oid and not info.missing and not info.conflict)
    or (not force and repo:check_attr("diff", relpath) == "unset")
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

function M.attach(buf, force)
  Repo.async(attach, (buf or 0) == 0 and api.nvim_get_current_buf() or buf, force)
end

-- Hunks at the cursor or in a range ----------------------------------------------------------

--- The unstaged hunk on line lnum, or the part of the hunks within {first, last}.
local function unstaged_hunk(s, lnum, range)
  local hunks = Hunks.diff_opts().linematch and M.run_diff(s.base, s.text, true) or s.hunks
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
  local hunks = M.run_diff(s.base_head, s.base, true)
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
    err = select(2, s.repo:git({ "add", "--intent-to-add", "--", s.relpath }))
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

--- Tell others that the index changed for a file.
function M.emit_changed(file)
  vim.schedule(function()
    api.nvim_exec_autocmds("User", { pattern = "GitSignsChanged", modeline = false, data = { file = file } })
  end)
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
    err = select(2, s.repo:git(
      { "apply", "--whitespace=nowarn", "--cached", "--unidiff-zero", "-" },
      Repo.iconv(patch, "utf-8", s.encoding)
    ))
  end
  refresh_info(s)
  invalidate(s)
  if not err then
    M.emit_changed(s.file)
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

--- The hunks of the target "unstaged", "staged" or "all" in buffer coordinates.
local function target_hunks(s, target, greedy)
  local function get(base, hunks)
    return greedy and Hunks.diff_opts().linematch and M.run_diff(base, s.text, true) or hunks
  end
  local hunks = get(s.base, s.hunks)
  if target == "unstaged" then
    return hunks
  end
  local staged = s.base_head and Hunks.filter_common(get(s.base_head, s.staged), hunks) or {}
  if target == "staged" then
    return staged
  end
  local all = vim.list_extend(vim.list_slice(hunks), staged)
  table.sort(all, function(a, b)
    return a.added.start < b.added.start
  end)
  return all
end

--- Move the cursor `opts.count` hunks; returns what the message says, or nil when it did not move.
local function go_to_hunk(hunks, direction, opts)
  local function message(text, hl)
    if opts.navigation_message then
      api.nvim_echo({ { text, hl } }, false, {})
    end
  end
  if #hunks == 0 then
    return message("No hunks", "WarningMsg")
  end
  local line_count = api.nvim_buf_line_count(0)
  local line = api.nvim_win_get_cursor(0)[1]
  local function move()
    api.nvim_win_set_cursor(0, { line, #vim.fn.getline(line):match("^%s*") })
  end
  local index
  for _ = 1, opts.count do
    index = Hunks.find_nearest(line, hunks, direction, opts.wrap, line_count)
    if not index then
      message("No more hunks", "WarningMsg")
      return move()
    end
    line = (direction == "next" or direction == "last") and hunks[index].added.start or hunks[index].vend
    line = math.max(math.min(line, line_count), 1)
  end
  vim.cmd("normal! m'")
  move()
  return function()
    message(("Hunk %d of %d"):format(index, #hunks))
  end
end

--- opts: wrap, foldopen, navigation_message, greedy, preview, count, target.
function M.nav_hunk(direction, opts)
  local buf = api.nvim_get_current_buf()
  local source = M.nav_sources[buf]
  opts = vim.tbl_extend("keep", opts or {}, {
    count = vim.v.count1,
    wrap = vim.o.wrapscan,
    foldopen = vim.tbl_contains(vim.split(vim.o.foldopen, ","), "search"),
    navigation_message = not vim.o.shortmess:find("S"),
    greedy = true,
    target = source and "all" or "unstaged",
  })
  if source then
    local done = go_to_hunk(source.ranges(opts.target, opts.greedy), direction, opts)
    if done then
      source.reveal(api.nvim_win_get_cursor(0)[1], opts.foldopen)
      done()
    end
    return
  end
  local unified = package.loaded["weld.git.unified"]
  local view = unified and unified.get_view()
  local function go(s, hunks)
    local preview = require("weld.git.preview")
    local show_popup = opts.preview or preview.popup_win("hunk") ~= nil
    local done = go_to_hunk(hunks, direction, opts)
    if not done then
      return
    end
    if opts.foldopen then
      vim.cmd("silent! foldopen!")
    end
    if view then
      unified.reveal()
    end
    -- Let CursorMoved clear the old preview first.
    vim.schedule(function()
      if s and show_popup then
        preview.close_popup("hunk")
        M.preview_hunk()
      elseif s and preview.inline_open(buf) then
        M.preview_hunk_inline()
      end
    end)
    done()
  end
  if view then
    return go(cache[buf], view.hunks or {})
  end
  with_hunks(function(s)
    go(s, target_hunks(s, opts.target, opts.greedy))
  end)()
end

function M.next_hunk(opts)
  M.nav_hunk("next", opts)
end

function M.prev_hunk(opts)
  M.nav_hunk("prev", opts)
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

--- opts: ignore_whitespace.
M.blame = with_hunks(function(s, opts)
  require("weld.git.blame").buffer(s, opts)
end)

--- Compare the buffer with a revision, by default the index. opts: vertical, split, unified.
M.diffthis = with_hunks(function(s, base, opts)
  require("weld.git.diffthis").diffthis(s, base and tostring(base), opts or {})
end)

--- Show a commit, or a file at a revision for "REV:path" (path "%" is this file).
--- opts.open is the command that opens it.
M.show = with_hunks(function(s, revision, opts)
  revision = revision or "HEAD"
  local open = opts and opts.open or "edit"
  local base, path = revision:match("^(:[0-3]):(.+)$")
  if not base then
    base, path = revision:match("^([^:]*):(.+)$")
  end
  local diffthis = require("weld.git.diffthis")
  if path and not (base == "" and vim.startswith(path, "/")) then
    diffthis.show(s, base == "" and ":0" or base, { path = path ~= "%" and path or nil, open = open })
  else
    diffthis.show_commit(s, revision, open)
  end
end)

--- Review a comparison in its own tab. opts: commit, diff ("split"|"unified"|"none"), patch.
function M.diff(revision, paths, opts)
  Repo.async(require("weld.git.panel").open, revision, paths or {}, opts or {})
end

--- Hunks of a target (buffer number, "attached" or "all") in the quickfix list.
--- opts: use_location_list, nr, open.
function M.setqflist(target, opts)
  Repo.async(require("weld.git.qflist").set, target, opts or {})
end

function M.setloclist(nr, target)
  M.setqflist(target, { nr = nr, use_location_list = true })
end

local function change_base(s, base)
  s.file_mode = base == "FILE"
  if not s.file_mode then
    s.revision = base
    refresh_info(s)
  end
  invalidate(s)
  update_in_view(s)
end

--- Compare with another revision than the index, or with the file on disk ("FILE"); nil goes back
--- to the index. `global` changes it for all buffers, also later ones.
function M.change_base(base, global)
  base = base and (tostring(base):gsub("^([~^])", "HEAD%1"))
  base = base ~= ":0" and base or nil
  if global then
    global_base = base
  end
  for _, s in pairs(global and cache or { M.attached() }) do
    Repo.async(change_base, s, base)
  end
end

function M.reset_base(global)
  M.change_base(nil, global)
end

--- The unstaged hunks of a buffer: {head, lines, type, added, removed}.
function M.get_hunks(buf)
  local s = M.attached(buf)
  return s and vim.tbl_map(function(h)
    local lines = {}
    for _, side in ipairs({ { "-", h.removed }, { "+", h.added } }) do
      for _, l in ipairs(to_buffer(s, side[2].lines, side[2].no_nl_at_eof)) do
        lines[#lines + 1] = side[1] .. l
      end
    end
    return { head = h.head, lines = lines, type = h.type, added = h.added, removed = h.removed }
  end, s.hunks or {})
end

--- What can be done at the cursor, by name.
function M.get_actions()
  local s = M.attached()
  if not s then
    return
  end
  local hunk = Hunks.find(
    api.nvim_win_get_cursor(0)[1],
    vim.list_extend(vim.list_slice(s.hunks or {}), s.staged or {}),
    api.nvim_buf_line_count(s.buf)
  )
  local names = hunk and { "stage_hunk", "reset_hunk", "preview_hunk", "select_hunk" } or { "blame_line" }
  if #s.undo > 0 then
    names[#names + 1] = "undo_stage_hunk"
  end
  local ret = {}
  for _, name in ipairs(names) do
    ret[name] = M[name]
  end
  return ret
end

function M.dump_cache()
  api.nvim_echo({ { vim.inspect(cache, {
    process = function(item, path)
      local key = path[#path]
      if key == vim.inspect.METATABLE or type(item) == "function" then
        return
      elseif vim.tbl_contains({ "base", "base_head", "text", "hunks", "staged", "undo", "blame", "drawn" }, key) then
        return type(item) == "table" and { "...", length = vim.tbl_count(item) } or item
      end
      return item
    end,
  }) } }, false, {})
end

function M.debug_messages()
  for _, m in ipairs(log) do
    api.nvim_echo({ { ("%.2f "):format(m[1]), "Comment" }, { m[2], "ErrorMsg" } }, false, {})
  end
end

function M.clear_debug()
  log = {}
end

function M.browse(opts)
  return require("weld.git.browse").open(opts)
end

function M.build_remote_url(...)
  return require("weld.git.browse").build_remote_url(...)
end

-- Setup --------------------------------------------------------------------------------------

--- Blend a colour with white (255) or black (0).
local function mix(color, target, amount)
  local ret = 0
  for _, shift in ipairs({ 16, 8, 0 }) do
    local c = bit.band(bit.rshift(color, shift), 0xff)
    ret = bit.bor(ret, bit.lshift(math.floor(c + (target - c) * amount), shift))
  end
  return ret
end

function M.highlights()
  local function get(group)
    return api.nvim_get_hl(0, { name = group, link = false })
  end
  local function is_set(group)
    local hl = get(group)
    return hl.fg or hl.bg or hl.reverse or hl.ctermfg or hl.ctermbg or hl.cterm and hl.cterm.reverse
  end
  -- A link to the first candidate that has colours.
  local function derive(name, ...)
    if not is_set(name) then
      api.nvim_set_hl(0, name, { link = vim.iter({ ... }):find(is_set) or (...), default = true })
    end
  end
  -- The same colour with less strength.
  local function dim(name, source, amount)
    if not is_set(name) then
      local hl = get(source)
      local target = vim.o.background == "light" and 255 or 0
      api.nvim_set_hl(0, name, { fg = hl.fg and mix(hl.fg, target, amount), bg = hl.bg, default = true })
    end
  end
  derive("GitSignsAdd", "GitGutterAdd", "SignifySignAdd", "DiffAddedGutter", "Added", "DiffAdd")
  derive("GitSignsChange", "GitGutterChange", "SignifySignChange", "DiffModifiedGutter", "Changed", "DiffChange")
  derive("GitSignsDelete", "GitGutterDelete", "SignifySignDelete", "DiffRemovedGutter", "Removed", "DiffDelete")
  for _, kind in ipairs({ "Add", "Change", "Delete" }) do
    derive("GitSigns" .. kind .. "Nr", "GitGutter" .. kind .. "LineNr", "GitSigns" .. kind)
    derive("GitSigns" .. kind .. "Cul", "GitSigns" .. kind)
    if kind ~= "Delete" then
      derive("GitSigns" .. kind .. "Ln", "GitGutter" .. kind .. "Line", "SignifyLine" .. kind, "Diff" .. kind)
    end
  end
  for kind, like in pairs({ Changedelete = "Change", Topdelete = "Delete", Untracked = "Add" }) do
    for _, column in ipairs({ "", "Nr", "Cul", like ~= "Delete" and "Ln" or nil }) do
      derive("GitSigns" .. kind .. column, "GitSigns" .. like .. column)
    end
  end
  for _, kind in pairs(HL) do
    for _, column in ipairs({ "", "Nr", "Cul", kind ~= "Delete" and kind ~= "Topdelete" and "Ln" or nil }) do
      dim("GitSignsStaged" .. kind .. column, "GitSigns" .. kind .. column, 0.5)
    end
  end
  dim("GitSignsDiffStaged", "Normal", 0.15)
  derive("GitSignsCurrentLineBlame", "NonText")
  derive("GitSignsAddPreview", "GitGutterAddLine", "SignifyLineAdd", "DiffAdd")
  derive("GitSignsDeletePreview", "GitGutterDeleteLine", "SignifyLineDelete", "DiffDelete")
  derive("GitSignsNoEOLPreview", "DiffNoEOL", "Constant")
  for _, kind in ipairs({ "Add", "Delete", "Change" }) do
    derive("GitSigns" .. kind .. "Inline", "TermCursor")
    derive("GitSigns" .. kind .. "LnInline", "GitSigns" .. kind .. "Inline")
  end
  derive("GitSignsDeleteVirtLn", "GitGutterDeleteLine", "SignifyLineDelete", "DiffDelete")
  derive("GitSignsDeleteVirtLnInLine", "GitSignsDeleteLnInline")
  derive("GitSignsVirtLnum", "GitSignsDeleteVirtLn")
end

function M.setup()
  M.highlights()
  local function on(event, callback, pattern)
    api.nvim_create_autocmd(event, { group = group, callback = callback, pattern = pattern })
  end
  on("ColorScheme", M.highlights)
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
    on_win = function(_, win, buf, top, bot)
      local s = cache[buf]
      if s then
        draw(s, top + 1, bot + 1)
      end
      if M.config.show_deleted or package.loaded["weld.git.deleted"] then
        require("weld.git.deleted").draw(s, win, buf, top, bot)
      end
      return M.config.word_diff and s ~= nil and s.hunks ~= nil
    end,
    on_line = function(_, _, buf, row)
      require("weld.git.preview").word_diff_line(cache[buf], ns, row)
    end,
  })

  api.nvim_create_user_command("Gitsigns", function(args)
    require("weld.git.command").run(args)
  end, {
    nargs = "*",
    range = true,
    desc = "Gitsigns subcommands",
    complete = function(lead, line)
      return require("weld.git.command").complete(lead, line)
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
