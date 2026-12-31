-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- Blame of the current line (popup) and of the buffer (scroll-bound side window).
local M = {}

local api = vim.api
local git = require("weld.git")
local Hunks = require("weld.git.hunks")
local Repo = require("weld.git.repo")

local ns = api.nvim_create_namespace("gitsigns_blame_win")
local ns_hl = api.nvim_create_namespace("gitsigns_blame_win_hl")

local NOT_COMMITTED = ("0"):rep(40)

local function nobody(path, lnum)
  local time = os.time()
  return {
    sha = NOT_COMMITTED,
    abbrev_sha = NOT_COMMITTED:sub(1, 8),
    author = "Not Committed Yet",
    author_mail = "<not.committed.yet>",
    author_time = time,
    author_tz = "+0000",
    committer = "Not Committed Yet",
    committer_mail = "<not.committed.yet>",
    committer_time = time,
    committer_tz = "+0000",
    summary = "Version of " .. path,
    filename = path,
    orig_lnum = 0,
    final_lnum = lnum,
  }
end

--- Blame entries by line: what `git blame --incremental` prints for the commit, and orig_lnum,
--- final_lnum, filename, previous_sha and previous_filename. `text` replaces what is on disk.
--- opts: revision, lnum (only this line), ignore_whitespace.
function M.run(repo, path, text, opts)
  local args = { "blame", "--incremental" }
  if text then
    vim.list_extend(args, { "--no-textconv", "--contents", "-" })
  end
  if opts.ignore_whitespace then
    args[#args + 1] = "-w"
  end
  if opts.lnum then
    vim.list_extend(args, { "-L", opts.lnum .. ",+1" })
  end
  local ignore = repo.toplevel .. "/.git-blame-ignore-revs"
  if vim.uv.fs_stat(ignore) then
    vim.list_extend(args, { "--ignore-revs-file", ignore })
  end
  args[#args + 1] = opts.revision
  vim.list_extend(args, { "--", path })

  local out, err = repo:git(args, text)
  local entries, commits = {}, {}
  if err then
    -- A path without commits (new file, unborn branch) has nobody to blame.
    if not err:find("no such path") and repo.head ~= "" then
      git.notify_error("Error running git-blame: " .. err)
    end
    for i = 1, #vim.split(text or "", "\n") do
      entries[i] = nobody(path, i)
    end
    return entries
  end
  local entry, commit, first, size
  for _, line in ipairs(Repo.lines(out)) do
    if not entry then
      local sha, orig, final, count = line:match("^(%x+) (%d+) (%d+) (%d+)$")
      first, size = tonumber(final), tonumber(count)
      commits[sha] = commits[sha] or { sha = sha, abbrev_sha = sha:sub(1, 8) }
      commit, entry = commits[sha], { orig_lnum = tonumber(orig) }
    else
      local key, value = line:match("^(%S+) (.*)$")
      if key == "previous" then
        entry.previous = value
        entry.previous_sha, entry.previous_filename = value:match("^(%x+) (.*)$")
      elseif key == "filename" then
        if commit.sha == NOT_COMMITTED then
          local none = nobody(path)
          commit.author, commit.author_mail = none.author, none.author_mail
          commit.committer, commit.committer_mail = none.committer, none.committer_mail
        end
        entry.filename = value
        for i = 0, size - 1 do
          local line_entry = {} -- vim.tbl_extend for every line is most of the time in long files
          for k, v in pairs(commit) do
            line_entry[k] = v
          end
          for k, v in pairs(entry) do
            line_entry[k] = v
          end
          line_entry.orig_lnum, line_entry.final_lnum = entry.orig_lnum + i, first + i
          entries[first + i] = line_entry
        end
        entry = nil
      else
        key = (key or line):gsub("%-", "_")
        commit[key] = value == nil and true or vim.endswith(key, "_time") and tonumber(value) or value
      end
    end
  end
  return entries
end

--- Blame what an attached buffer shows.
local function run(s, opts)
  local revision = s.revision and not vim.startswith(s.revision, ":") and s.revision or nil
  local text = (vim.bo[s.buf].buftype == "" or not revision) and git.buf_text(s.buf) or nil
  return M.run(s.repo, s.relpath, text, vim.tbl_extend("force", opts or {}, { revision = revision }))
end

--- The blame entry of a line of an attached buffer, kept until the buffer or the repository changes.
function M.info(s, lnum, opts)
  if Hunks.find(lnum, s.hunks or {}) then
    return nobody(s.relpath, lnum)
  end
  local known = s.blame or {}
  s.blame = known
  if not known[lnum] or opts then
    known[lnum] = run(s, vim.tbl_extend("force", opts or {}, { lnum = lnum }))[lnum]
  end
  return known[lnum]
end

-- Line ---------------------------------------------------------------------------------------

--- The hunk of the blamed commit that wrote the line, as popup lines.
local function commit_hunk(s, info)
  if not info.previous_sha then
    return { { text = "File added in commit", line_hl = "Title" } }
  end
  local old = s.repo:blob(info.previous_sha .. ":" .. info.previous_filename, info.previous_filename) or { "" }
  local new = s.repo:blob(info.sha .. ":" .. info.filename, info.filename) or { "" }
  local opts = Hunks.diff_opts()
  opts.linematch = nil
  local hunks = Hunks.from_indices(old, new, Repo.diff_indices(old, new, opts))
  local hunk, i = Hunks.find(info.orig_lnum, hunks)
  local guess = ""
  if not hunk then
    -- git blame is not always exact; take the closest one.
    for j, h in ipairs(hunks) do
      if not hunk or math.abs(h.added.start - info.orig_lnum) < math.abs(hunk.added.start - info.orig_lnum) then
        hunk, i = h, j
      end
    end
    if not hunk then
      return {}
    end
    guess = (" (guessed: %+d offset from original line)"):format(hunk.added.start - info.orig_lnum)
  end
  local title = ("Hunk %d of %d"):format(i, #hunks)
  local head = title .. " " .. hunk.head
  return vim.list_extend({
    {
      text = head .. guess,
      marks = { { 0, #title, "Title" }, { #title, #head, "LineNr" }, { #head, #head + #guess, "WarningMsg" } },
    },
  }, require("weld.git.preview").hunk_lines(hunk, old, new, vim.bo[s.buf].filetype))
end

function M.line(s, opts)
  local preview = require("weld.git.preview")
  local open = preview.popup_win("blame")
  if open then
    return api.nvim_set_current_win(open)
  end
  if s.filter then
    return git.notify_error("Blame is not supported for files with Git filters")
  end
  local lnum = api.nvim_win_get_cursor(0)[1]
  local function stale()
    return api.nvim_get_current_buf() ~= s.buf or api.nvim_win_get_cursor(0)[1] ~= lnum
  end
  local loading_win
  local loading = vim.defer_fn(function()
    if not stale() then
      loading_win = preview.popup({ { text = "Loading...", line_hl = "Title" } }, "loading")
    end
  end, 1000)
  local lines
  local info = M.info(s, lnum, { ignore_whitespace = opts.ignore_whitespace })
  if not info or info.sha == NOT_COMMITTED then
    lines = { { text = "Not Committed Yet", marks = { { 0, 17, "Label" } } } }
  else
    local author = info.author .. " "
    local date = os.date("(%Y-%m-%d %H:%M)", info.author_time)
    local at = #info.abbrev_sha + 1
    lines = {
      {
        text = info.abbrev_sha .. " " .. author .. date .. ":",
        marks = {
          { 0, at - 1, "Directory" },
          { at, at + #author, "MoreMsg" },
          { at + #author, at + #author + #date, "Label" },
        },
      },
    }
    if opts.full then
      for _, l in ipairs(Repo.lines((s.repo:git({ "show", "-s", "--format=%B", info.sha })))) do
        lines[#lines + 1] = { text = l }
      end
      vim.list_extend(lines, commit_hunk(s, info))
    else
      lines[2] = { text = info.summary }
    end
  end
  if not loading:is_closing() then
    loading:close()
  end
  if loading_win then
    pcall(api.nvim_win_close, loading_win, true)
  end
  if not stale() then
    preview.popup(lines, "blame")
  end
end

-- Buffer -------------------------------------------------------------------------------------

local function hash_hl(sha)
  local color, name = 0, ""
  for _, at in ipairs({ 1, 3, 5 }) do
    local digit = sha:sub(at, at)
    local y = tonumber(digit, 16)
    color = color * 0x100 + math.min(0xdf, 0x20 + math.floor((y * 0x10 + (15 - y)) * 0.75))
    name = name .. digit
  end
  name = "GitSignsBlameColor." .. name
  api.nvim_set_hl(0, name, { fg = color })
  return name
end

--- Recent lines are yellow, then red, and the oldest blue; blended into the background.
local function heat_hl(min_time, max_time, time)
  local range = math.max(max_time, time) - min_time
  local t = range ~= 0 and math.max(0, time - min_time) / range or 0
  local stops = { { 0, 0, 255 }, { 255, 0, 0 }, { 255, 255, 0 } }
  local i = math.min(math.floor(t / 0.5), 1)
  local from, to, at = stops[i + 1], stops[i + 2], (t - i * 0.5) / 0.5
  local bg = api.nvim_get_hl(0, { name = "Normal" }).bg or (vim.o.background == "light" and 0xffffff or 0)
  local color = 0
  for c = 1, 3 do
    local value = math.floor(from[c] + (to[c] - from[c]) * at)
    local base = bit.band(bit.rshift(bg, 24 - c * 8), 0xff)
    color = color * 0x100 + math.floor(value + (base - value) * 0.5)
  end
  local name = ("GitSignsColorTemp.fg.%d"):format(color)
  api.nvim_set_hl(0, name, { fg = color })
  return name
end

local function hl_line(buf, space, lnum, hl)
  if api.nvim_buf_is_valid(buf) and lnum <= api.nvim_buf_line_count(buf) then
    api.nvim_buf_set_extmark(buf, space, lnum - 1, 0, { end_row = lnum, hl_eol = true, hl_group = hl, strict = false })
  end
end

local function render(s, entries, buf, win)
  local author_width = 0
  for _, e in ipairs(entries) do
    author_width = math.max(author_width, vim.fn.strdisplaywidth(e.author))
  end
  local lines, marks, heads, width, run_length = {}, {}, {}, 0, 0
  local hls = {} -- by commit: a call to Neovim for every line is what takes time in long files
  for i, e in ipairs(entries) do
    local before, after = entries[i - 1], entries[i + 1]
    local more = after and after.sha == e.sha
    hls[e.sha] = hls[e.sha] or hash_hl(e.sha)
    local hl = hls[e.sha]
    if before and before.sha == e.sha then
      run_length = run_length + 1
      lines[i] = more and "│" or "┕"
      marks[i] = { { 0, #lines[i], hl } }
      if run_length == 1 then
        marks[i][2] = { #lines[i] + 1, #lines[i] + 1 + #e.summary, "Comment" }
        lines[i] = lines[i] .. " " .. e.summary
      end
    else
      run_length = 0
      heads[i] = true
      local graph = more and "┍" or "╺"
      lines[i] = ("%s %s %s%s %s"):format(
        graph, e.abbrev_sha, e.author, (" "):rep(author_width - vim.fn.strdisplaywidth(e.author)),
        os.date("%Y-%m-%d", e.author_time)
      )
      marks[i] = { { 0, #graph, hl }, { #graph + 1, #graph + 1 + #e.abbrev_sha, hl } }
      width = math.max(width, vim.fn.strdisplaywidth(lines[i]))
    end
  end
  api.nvim_win_set_width(win, width + 1)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  for i, line_marks in ipairs(marks) do
    for _, m in ipairs(line_marks) do
      api.nvim_buf_set_extmark(buf, ns, i - 1, m[1], { end_col = m[2], hl_group = m[3] })
    end
    if s.revision and vim.startswith(entries[i].sha, s.revision) then
      hl_line(buf, ns, i, "@markup.italic")
    end
  end
  return heads
end

local function draw_heat(buf, win, entries, ids)
  local min_time, max_time = math.huge, 0
  for _, e in ipairs(entries) do
    min_time, max_time = math.min(min_time, e.author_time), math.max(max_time, e.author_time)
  end
  max_time = ids.live and os.time() or max_time
  local width, hls = api.nvim_win_get_width(win), {}
  for i, e in ipairs(entries) do
    hls[e.author_time] = hls[e.author_time] or heat_hl(min_time, max_time, e.author_time)
    ids[i] = api.nvim_buf_set_extmark(buf, ns, i - 1, 0, {
      id = ids[i],
      virt_text_win_col = width - 1,
      virt_text = { { "┃", hls[e.author_time] } },
    })
  end
end

function M.buffer(s, opts)
  if s.filter then
    return git.notify_error("Blame is not supported for files with Git filters")
  end
  local diffthis = require("weld.git.diffthis")
  local win, buf = api.nvim_get_current_win(), s.buf
  local entries = run(s, opts)
  if api.nvim_get_current_win() ~= win or api.nvim_win_get_buf(win) ~= buf then
    return
  end
  for i = 1, api.nvim_buf_line_count(buf) do
    entries[i] = entries[i] or entries[i - 1]
  end

  local top, current = vim.fn.line("w0") + vim.wo.scrolloff, vim.fn.line(".")
  vim.cmd.vsplit({ mods = { keepalt = true, split = "aboveleft" } })
  local bwin, bbuf = api.nvim_get_current_win(), api.nvim_create_buf(false, true)
  api.nvim_win_set_buf(bwin, bbuf)
  pcall(api.nvim_buf_set_name, bbuf, ("gitsigns-blame://%s//%s:%s"):format(s.repo.gitdir, s.revision or ":0", s.relpath))
  local heads = render(s, entries, bbuf, bwin)
  local heat = { live = vim.bo[buf].modifiable }
  draw_heat(bbuf, bwin, entries, heat)
  local bo, wo = vim.bo[bbuf], vim.wo[bwin][0]
  bo.buftype, bo.bufhidden, bo.modifiable = "nofile", "wipe", false
  bo.filetype = "gitsigns-blame"
  wo.foldcolumn, wo.signcolumn, wo.statuscolumn = "0", "no", ""
  wo.foldenable, wo.number, wo.relativenumber, wo.spell, wo.wrap, wo.list = false, false, false, false, false, false
  wo.scrollbind, wo.winfixwidth = true, true
  if vim.wo[win].winbar ~= "" and wo.winbar == "" then
    -- Keep the lines of both windows level.
    wo.winbar = vim.fn.fnamemodify(api.nvim_buf_get_name(buf), ":."):gsub("%%", "%%%%")
  end
  wo.winfixbuf = true
  vim.cmd(tostring(top))
  vim.cmd("normal! zt")
  vim.cmd(tostring(current))
  vim.cmd("normal! 0")
  local main = vim.wo[win][0]
  local saved = { main.foldenable, main.scrollbind, main.wrap }
  main.foldenable, main.scrollbind, main.wrap = false, true, false
  vim.cmd.redraw()
  vim.cmd.syncbind()

  local function map(lhs, desc, fn)
    vim.keymap.set("n", lhs, function()
      Repo.async(fn, entries[api.nvim_win_get_cursor(bwin)[1]])
    end, { desc = desc, buffer = bbuf, nowait = true })
  end
  local function reblame(info, parent)
    local lnum = api.nvim_win_get_cursor(bwin)[1]
    local revision = info.sha .. (parent and "^" or "")
    if revision == s.revision or info.sha == NOT_COMMITTED then
      return
    end
    vim.cmd.quit()
    api.nvim_set_current_win(win)
    local shown = diffthis.show(s, revision, { path = not parent and info.filename or nil })
    if shown then
      api.nvim_win_set_cursor(win, { math.min(lnum, api.nvim_buf_line_count(shown.buf)), 0 })
      M.buffer(shown, opts)
    end
  end
  local function show_commit(open)
    return function(info)
      api.nvim_set_current_win(win)
      diffthis.show_commit(s, info.sha, open)
    end
  end
  local actions = {
    { "r", "Reblame at commit", reblame },
    { "R", "Reblame at commit parent", function(info) reblame(info, true) end },
    {
      "d", "Diff (tab)", function(info)
        vim.cmd("tab sbuffer " .. buf)
        local shown = diffthis.show(s, info.sha, { path = info.filename })
        if shown and info.previous_sha then
          diffthis.diffthis(shown, info.previous_sha)
        end
      end,
    },
    {
      "D", "Diff commit (tab)", function(info)
        api.nvim_set_current_win(win)
        git.diff(info.sha, nil, { commit = true })
      end,
    },
    { "s", "Show commit (vsplit)", show_commit("vsplit") },
    { "S", "            (tab)", show_commit("tabnew") },
    { "e", "            (current window)", show_commit("edit") },
  }
  pcall(vim.cmd, "nunmenu ]GitsignsBlame")
  for _, a in ipairs(actions) do
    map(a[1], vim.trim(a[2]), a[3])
    vim.cmd(("nmenu <silent> ]GitsignsBlame.%s %s"):format(("%-28s(%s)"):format(a[2], a[1]):gsub(" ", "\\ "), a[1]))
  end
  vim.keymap.set("n", "<CR>", function()
    vim.cmd.popup("]GitsignsBlame")
  end, { desc = "Open blame context menu", buffer = bbuf })

  local group = api.nvim_create_augroup("GitsignsBlame", {})
  local function on(event, b, callback, once)
    api.nvim_create_autocmd(event, { group = group, buffer = b, callback = callback, once = once })
  end
  on({ "BufHidden", "QuitPre" }, buf, function()
    if api.nvim_win_is_valid(bwin) then
      api.nvim_win_close(bwin, true)
    end
  end, true)
  local function clear()
    api.nvim_buf_clear_namespace(bbuf, ns_hl, 0, -1)
    if api.nvim_buf_is_valid(buf) then
      api.nvim_buf_clear_namespace(buf, ns_hl, 0, -1)
    end
  end
  on("BufLeave", bbuf, clear)
  on("CursorMoved", bbuf, function()
    clear()
    local lnum = api.nvim_win_get_cursor(bwin)[1]
    local info = entries[lnum]
    for i, e in ipairs(entries) do
      if e.sha == info.sha then
        hl_line(bbuf, ns_hl, i, "CursorLine")
        hl_line(bbuf, ns_hl, i, "@markup.strong")
        hl_line(buf, ns_hl, i, "CursorLine")
      end
    end
    -- A commit of one line has no second line for its summary; make room for it.
    if heads[lnum] and heads[lnum + 1] then
      local hl = hash_hl(info.sha)
      api.nvim_buf_set_extmark(bbuf, ns_hl, lnum - 1, 0, {
        virt_text = { { "┍", hl } },
        virt_text_pos = "overlay",
        virt_lines = { { { "┕", hl }, { " " }, { info.summary, "Comment" } } },
      })
      api.nvim_buf_set_extmark(buf, ns_hl, lnum - 1, 0, {
        virt_lines = { { { (vim.opt.fillchars:get().diff or "-"):rep(1000), "Comment" } } },
        virt_lines_leftcol = true,
      })
    end
  end)
  api.nvim_create_autocmd("WinResized", {
    group = group,
    callback = function()
      if api.nvim_win_is_valid(bwin) then
        draw_heat(bbuf, bwin, entries, heat)
      end
    end,
  })
  api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = tostring(bwin),
    callback = function()
      clear()
      if api.nvim_win_is_valid(win) then
        main.foldenable, main.scrollbind, main.wrap = unpack(saved)
      end
      api.nvim_create_augroup("GitsignsBlame", {})
    end,
  })
  -- Entering one window goes to the line the other one was on.
  local cursor
  for _, w in ipairs({ win, bwin }) do
    local b = api.nvim_win_get_buf(w)
    on("BufLeave", b, function()
      if api.nvim_win_is_valid(w) then
        cursor = api.nvim_win_get_cursor(w)[1]
      end
    end)
    on("BufEnter", b, function()
      if api.nvim_win_is_valid(w) and cursor and cursor ~= api.nvim_win_get_cursor(w)[1] then
        local col = vim.o.startofline and 0 or api.nvim_win_get_cursor(w)[2]
        pcall(api.nvim_win_set_cursor, w, { cursor, col })
      end
    end)
  end
end

return M
