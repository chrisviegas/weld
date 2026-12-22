local M = {}
local api = vim.api
local ns = api.nvim_create_namespace("weld_git_signs")
local states = {}

local function buffer(buf)
  return buf and buf ~= 0 and buf or api.nvim_get_current_buf()
end

local function valid(s, generation)
  return api.nvim_buf_is_valid(s.buf) and api.nvim_buf_is_loaded(s.buf)
    and states[s.buf] == s and s.generation == generation and api.nvim_buf_get_name(s.buf) == s.name
end

local function git(s, args, callback, stdin)
  local generation = s.generation
  local cmd = vim.list_extend({ "git", "-C", s.root }, args)
  vim.system(cmd, { stdin = stdin }, vim.schedule_wrap(function(result)
    if valid(s, generation) then callback(result) end
  end))
end

local function split(text)
  if text == "" then return {} end
  return vim.split((text:gsub("\n$", "")), "\n", { plain = true })
end

-- In a zero-length range Git records the line preceding the insertion.
local function range(h)
  local first = math.max(1, h[3])
  return first, first + math.max(0, h[4] - 1)
end

local function render(s)
  if not s.base then return end
  local buf = s.buf
  s.tick = api.nvim_buf_get_changedtick(buf)
  s.lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local text = table.concat(s.lines, "\n")
  -- The buffer API returns { "" } for both an empty file and one blank line.
  if text == "" and vim.bo[buf].endofline then
    local stat = not vim.bo[buf].modified and vim.uv.fs_stat(s.name)
    local bytes = stat and stat.size or api.nvim_buf_call(buf, function() return vim.fn.wordcount().bytes end)
    if bytes > 0 then text = "\n" end
  elseif vim.bo[buf].endofline then
    text = text .. "\n"
  end
  s.text = text
  s.hunks = vim.text.diff(s.base, text, { result_type = "indices" })
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, h in ipairs(s.hunks) do
    local first, last = range(h)
    for line = first, last do
      local kind = h[4] == 0 and "Delete" or (line - first >= h[2] and "Add" or "Change")
      api.nvim_buf_set_extmark(buf, ns, line - 1, 0, {
        sign_text = kind == "Delete" and "" or "▎",
        sign_hl_group = "WeldGit" .. kind,
        priority = 6,
      })
    end
  end
end

function M.refresh(buf)
  buf = buffer(buf)
  if not api.nvim_buf_is_valid(buf) or not api.nvim_buf_is_loaded(buf) then return end
  local name = api.nvim_buf_get_name(buf)
  local s = states[buf]
  if s and s.name ~= name then
    states[buf], s = nil, nil
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  end
  if name == "" or vim.bo[buf].buftype ~= "" or vim.bo[buf].binary or vim.fn.executable("git") == 0 then return end
  if not s then
    local root = vim.fs.root(buf, ".git")
    if not root then return end
    s = { buf = buf, name = name, root = root, path = vim.fs.relpath(root, name), generation = 0, hunks = {} }
    if not s.path then return end
    states[buf] = s
  end
  if s.writing then return end
  s.generation = s.generation + 1
  local function load(result)
    if result.code ~= 0 or result.stdout:find("\0", 1, true) then
      s.base, s.hunks = nil, {}
      api.nvim_buf_clear_namespace(buf, ns, 0, -1)
      return
    end
    s.crlf = result.stdout:find("\r\n", 1, true) ~= nil
    s.base = result.stdout:gsub("\r\n", "\n")
    s.original = split(s.base)
    render(s)
  end
  git(s, { "show", ":0:" .. s.path }, function(result)
    if result.code == 0 then load(result)
    else git(s, { "show", "HEAD:" .. s.path }, load) end
  end)
end

function M.hunks(buf)
  local s = states[buffer(buf)]
  if not s or not valid(s, s.generation) then return {} end
  if s.tick ~= api.nvim_buf_get_changedtick(s.buf) then render(s) end
  return s.hunks
end

local function current()
  local line = api.nvim_win_get_cursor(0)[1]
  for _, h in ipairs(M.hunks()) do
    local first, last = range(h)
    if line >= first and line <= last then return states[buffer()], h end
  end
end

local function jump(direction, edge)
  local hunks = M.hunks()
  if #hunks == 0 then return end
  local line = api.nvim_win_get_cursor(0)[1]
  local start = direction == 1 and 1 or #hunks
  local target = range(hunks[start])
  if not edge then
    for i = start, direction == 1 and #hunks or 1, direction do
      local first, last = range(hunks[i])
      if direction == 1 and first > line or direction == -1 and last < line then
        target = first
        break
      end
    end
  end
  vim.cmd("normal! m'")
  api.nvim_win_set_cursor(0, { target, 0 })
  vim.cmd("normal! zv")
end

function M.next_hunk() jump(1) end
function M.prev_hunk() jump(-1) end

local function patch(s, h, preview)
  local function quote(prefix)
    return '"' .. prefix .. s.path:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\t", "\\t") .. '"'
  end
  -- An isolated patch excludes line shifts from all earlier unstaged hunks.
  local new_start = h[1] + (h[2] == 0 and 1 or 0) - (h[4] == 0 and 1 or 0)
  local lines = {
    "--- " .. quote("a/"), "+++ " .. quote("b/"),
    ("@@ -%d,%d +%d,%d @@"):format(h[1], h[2], preview and h[3] or new_start, h[4]),
  }
  local function append(prefix, source, text, start, count)
    for i = start, start + count - 1 do
      local no_eol = i == #source and text:sub(-1) ~= "\n"
      local cr = s.crlf and not preview and not no_eol and "\r" or ""
      lines[#lines + 1] = prefix .. source[i] .. cr
      if no_eol then lines[#lines + 1] = "\\ No newline at end of file" end
    end
  end
  append("-", s.original, s.base, h[1], h[2])
  append("+", s.lines, s.text, h[3], h[4])
  return lines
end

local function float(lines, ft, title)
  local buf = vim.lsp.util.open_floating_preview(lines, ft, {
    title = " " .. title .. " ", border = "rounded", focus_id = title,
    max_width = math.floor(vim.o.columns * 0.85), max_height = math.floor(vim.o.lines * 0.7),
  })
  if buf then vim.bo[buf].syntax = ft end
end

function M.preview_hunk()
  local s, h = current()
  if s then float(patch(s, h, true), "diff", "Git hunk") end
end

local function write(s, args, stdin)
  if not s or s.writing then return end
  s.writing = true
  s.generation = s.generation + 1
  git(s, args, function(result)
    s.writing = false
    if result.code ~= 0 then vim.notify(vim.trim(result.stderr), vim.log.levels.ERROR) end
    M.refresh(s.buf)
  end, stdin)
end

function M.stage_hunk()
  local s, h = current()
  if s then
    write(s, { "apply", "--cached", "--unidiff-zero", "-" }, table.concat(patch(s, h), "\n") .. "\n")
  end
end

local function reset(all)
  local s, h = current()
  if all then s = states[buffer()] end
  if not s or not s.base or s.writing or not vim.bo[s.buf].modifiable then return end
  local start, finish, lines = 0, #s.lines, s.original
  if not all then
    start = h[4] == 0 and h[3] or h[3] - 1
    finish = start + h[4]
    if s.text == "" then finish = 1 end
    lines = h[2] == 0 and {} or vim.list_slice(s.original, h[1], h[1] + h[2] - 1)
  end
  if finish == #s.lines then vim.bo[s.buf].endofline = s.base:sub(-1) == "\n" end
  api.nvim_buf_set_lines(s.buf, start, finish, false, lines)
  render(s)
end

function M.reset_hunk() reset(false) end

local function scratch(lines, ft)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  api.nvim_open_win(buf, true, { split = "left" })
  vim.bo[buf].filetype = ft
  vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, silent = true })
  return buf
end

local function blame(full)
  local s = states[buffer()]
  if not s then return end
  local line = api.nvim_win_get_cursor(0)[1]
  local args = full and { "blame" } or { "blame", "--porcelain", "-L", line .. "," .. line }
  git(s, vim.list_extend(args, { "--", s.path }), function(result)
    if buffer() ~= s.buf or (not full and api.nvim_win_get_cursor(0)[1] ~= line) then return end
    if result.code ~= 0 then
      vim.notify(vim.trim(result.stderr), vim.log.levels.WARN)
    elseif full then
      scratch(split(result.stdout), "git")
    else
      local out = result.stdout
      local time = tonumber(out:match("\nauthor%-time (%d+)"))
      float({
        (out:match("\nauthor ([^\n]+)") or "?") .. " · " .. (time and os.date("%Y-%m-%d", time) or "?"),
        out:sub(1, 8) .. "  " .. (out:match("\nsummary ([^\n]+)") or ""),
      }, "git", "Git blame")
    end
  end)
end

function M.blame_line() blame(false) end

function M.diff_this()
  local s = states[buffer()]
  if not s or not s.base then return end
  local win = api.nvim_get_current_win()
  local was_diff = vim.wo[win].diff
  vim.cmd.diffthis()
  local buf = scratch(s.original, vim.bo[s.buf].filetype)
  vim.cmd.diffthis()
  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf, once = true,
    callback = function()
      if not was_diff and api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == s.buf then
        api.nvim_win_call(win, function() vim.cmd.diffoff() end)
      end
    end,
  })
end

local function select_hunk()
  local _, h = current()
  if not h then return end
  local first, last = range(h)
  if vim.fn.mode():match("[vV\22]") then vim.cmd("normal! " .. string.char(27)) end
  api.nvim_win_set_cursor(0, { first, 0 })
  vim.cmd("normal! V")
  api.nvim_win_set_cursor(0, { last, 0 })
end

local function highlights()
  for kind, link in pairs({ Add = "@diff.plus", Change = "@diff.delta", Delete = "@diff.minus" }) do
    api.nvim_set_hl(0, "WeldGit" .. kind, { link = link, default = true })
  end
end

function M.setup()
  local group = api.nvim_create_augroup("WeldGit", { clear = true })
  highlights()
  api.nvim_create_autocmd("ColorScheme", { group = group, callback = highlights })
  api.nvim_create_autocmd({ "BufEnter", "BufWritePost", "FocusGained", "BufFilePost" }, {
    group = group, callback = function(ev) M.refresh(ev.buf) end,
  })
  api.nvim_create_autocmd("BufUnload", {
    group = group, callback = function(ev) states[ev.buf] = nil end,
  })
  api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = group,
    callback = function(ev)
      local s = states[ev.buf]
      if not s then return end
      s.edit = (s.edit or 0) + 1
      local edit, generation = s.edit, s.generation
      vim.defer_fn(function()
        if valid(s, generation) and edit == s.edit then render(s) end
      end, 150)
    end,
  })

  local function map(lhs, action, desc)
    vim.keymap.set("n", lhs, action, { desc = desc, silent = true })
  end
  map("]h", M.next_hunk, "Next hunk")
  map("[h", M.prev_hunk, "Previous hunk")
  map("]H", function() jump(-1, true) end, "Last hunk")
  map("[H", function() jump(1, true) end, "First hunk")
  map("<leader>ghp", M.preview_hunk, "Preview hunk")
  map("<leader>ghs", M.stage_hunk, "Stage hunk")
  map("<leader>ghr", M.reset_hunk, "Reset hunk")
  map("<leader>ghS", function()
    local s = states[buffer()]
    if s and vim.bo[s.buf].modified then
      return vim.notify("Save buffer before staging entire file", vim.log.levels.WARN)
    end
    if s then write(s, { "--literal-pathspecs", "add", "--", s.path }) end
  end, "Stage file")
  map("<leader>ghu", function()
    local s = states[buffer()]
    if s then write(s, { "--literal-pathspecs", "reset", "HEAD", "--", s.path }) end
  end, "Unstage file")
  map("<leader>ghR", function() reset(true) end, "Reset buffer to index")
  map("<leader>ghb", M.blame_line, "Blame line")
  map("<leader>ghB", function() blame(true) end, "Blame file")
  map("<leader>ghd", M.diff_this, "Diff against index")
  vim.keymap.set({ "o", "x" }, "ih", select_hunk, { desc = "Inner hunk" })
  M.refresh()
end

return M
