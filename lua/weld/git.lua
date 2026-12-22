local M = {}
local api = vim.api
local ns = api.nvim_create_namespace("weld_git_signs")
local states = {}
local signs_enabled = true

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
  if not signs_enabled then return end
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

function M.signs_enabled()
  return signs_enabled
end

function M.toggle_signs(state)
  if type(state) == "boolean" then
    signs_enabled = state
  else
    signs_enabled = not signs_enabled
  end
  for buf, s in pairs(states) do
    if api.nvim_buf_is_valid(buf) then
      if not signs_enabled then
        api.nvim_buf_clear_namespace(buf, ns, 0, -1)
      elseif valid(s, s.generation) then
        render(s)
      end
    end
  end
  if signs_enabled then
    local cur = buffer()
    if not states[cur] then
      M.refresh(cur)
    end
  end
  return signs_enabled
end

local function encode_path_segments(path)
  local parts = vim.split(path, "/", { plain = true })
  for i, part in ipairs(parts) do
    parts[i] = part:gsub("([^%w%-%._~])", function(c)
      return string.format("%%%02X", c:byte())
    end)
  end
  return table.concat(parts, "/")
end

function M.build_remote_url(remote, rev, relpath, line_start, line_end)
  if type(remote) ~= "string" then
    return nil
  end
  local r = vim.trim(remote)
  if r == "" then
    return nil
  end

  local scheme = "https"
  local host, repo_path

  local http_scheme, http_rest = r:match("^(https?)://(.+)$")
  if http_scheme and http_rest then
    scheme = http_scheme
    http_rest = http_rest:gsub("^[^/@]+@", "")
    host, repo_path = http_rest:match("^([^/]+)/(.+)$")
  else
    local ssh_rest = r:match("^ssh://(.+)$") or r:match("^git://(.+)$")
    if ssh_rest then
      ssh_rest = ssh_rest:gsub("^[^/@]+@", "")
      local host_port, p = ssh_rest:match("^([^/]+)/(.+)$")
      if host_port and p then
        host = host_port:gsub(":%d+$", "")
        repo_path = p
      end
    else
      local scp_host, scp_path = r:match("^[^@:/]+@([^:]+):(.+)$")
      if scp_host and scp_path then
        host = scp_host
        repo_path = scp_path
      end
    end
  end

  if not host or not repo_path then
    return nil
  end

  repo_path = repo_path:gsub("^/+", ""):gsub("/+$", ""):gsub("%.git$", "")
  if repo_path == "" then
    return nil
  end

  local host_lower = host:lower()
  if host_lower == "ssh.github.com" then
    host = "github.com"
    host_lower = "github.com"
  end
  local base = scheme .. "://" .. host .. "/" .. repo_path
  if not relpath or relpath == "" then
    return base
  end

  local clean_rel = relpath:gsub("^%./", ""):gsub("^/+", "")
  local encoded_rel = encode_path_segments(clean_rel)
  local target_rev = (rev and rev ~= "") and rev or "HEAD"

  local ls = tonumber(line_start)
  local le = tonumber(line_end)
  if ls and le and ls > le then
    ls, le = le, ls
  end
  if ls and le and ls == le then
    le = nil
  end

  local file_url
  local anchor = ""

  if host_lower:find("gitlab", 1, true) then
    file_url = base .. "/-/blob/" .. target_rev .. "/" .. encoded_rel
    if ls and le then
      anchor = string.format("#L%d-%d", ls, le)
    elseif ls then
      anchor = string.format("#L%d", ls)
    end
  elseif host_lower:find("bitbucket", 1, true) then
    file_url = base .. "/src/" .. target_rev .. "/" .. encoded_rel
    if ls and le then
      anchor = string.format("#lines-%d:%d", ls, le)
    elseif ls then
      anchor = string.format("#lines-%d", ls)
    end
  elseif host_lower == "codeberg.org" or host_lower:find("gitea", 1, true) or host_lower:find("forgejo", 1, true) then
    local ref_kind = (target_rev:match("^%x+$") and #target_rev >= 7 and #target_rev <= 40) and "commit" or "branch"
    file_url = base .. "/src/" .. ref_kind .. "/" .. target_rev .. "/" .. encoded_rel
    if ls and le then
      anchor = string.format("#L%d-L%d", ls, le)
    elseif ls then
      anchor = string.format("#L%d", ls)
    end
  else
    -- GitHub (github.com, enterprise github.*) and default Git forge convention
    file_url = base .. "/blob/" .. target_rev .. "/" .. encoded_rel
    if ls and le then
      anchor = string.format("#L%d-L%d", ls, le)
    elseif ls then
      anchor = string.format("#L%d", ls)
    end
  end

  return file_url .. anchor
end

local function resolve_git_url(opts, callback)
  opts = opts or {}
  local buf = buffer(opts.buf)
  local line_start = opts.line_start
  local line_end = opts.line_end

  if not line_start then
    local mode = vim.fn.mode()
    if mode == "v" or mode == "V" or mode == "\22" then
      local l1 = vim.fn.line("v")
      local l2 = vim.fn.line(".")
      line_start = math.min(l1, l2)
      line_end = math.max(l1, l2)
      local esc = api.nvim_replace_termcodes("<Esc>", true, false, true)
      api.nvim_feedkeys(esc, "nx", false)
    else
      line_start = api.nvim_win_get_cursor(0)[1]
    end
  end

  local name = api.nvim_buf_is_valid(buf) and api.nvim_buf_get_name(buf) or ""
  local root = opts.root
    or (name ~= "" and vim.fs.root(buf, ".git"))
    or vim.fs.root(vim.uv.cwd() or vim.fn.getcwd(), ".git")
  if not root then
    vim.notify("weld git: not inside a git repository", vim.log.levels.WARN, { title = "weld" })
    return
  end

  local relpath = nil
  if name ~= "" and vim.bo[buf].buftype == "" then
    relpath = vim.fs.relpath(root, name)
  end

  local function finish_with_remote(remote_url)
    remote_url = vim.trim(remote_url or "")
    if remote_url == "" then
      vim.notify("weld git: no git remote configured", vim.log.levels.WARN, { title = "weld" })
      return
    end
    local function finish_with_rev(rev)
      rev = vim.trim(rev or "")
      if rev == "" then
        rev = "HEAD"
      end
      local url = M.build_remote_url(remote_url, rev, relpath, line_start, line_end)
      if not url then
        vim.notify("weld git: unsupported remote URL: " .. remote_url, vim.log.levels.WARN, { title = "weld" })
        return
      end
      callback(url)
    end

    if opts.rev and opts.rev ~= "" then
      finish_with_rev(opts.rev)
      return
    end

    vim.system(
      { "git", "-C", root, "symbolic-ref", "--short", "HEAD" },
      { text = true },
      vim.schedule_wrap(function(res)
        if res.code == 0 and vim.trim(res.stdout or "") ~= "" then
          finish_with_rev(res.stdout)
        else
          vim.system(
            { "git", "-C", root, "rev-parse", "HEAD" },
            { text = true },
            vim.schedule_wrap(function(res2)
              finish_with_rev(res2.code == 0 and res2.stdout or "HEAD")
            end)
          )
        end
      end)
    )
  end

  local remote_name = opts.remote or "origin"
  vim.system(
    { "git", "-C", root, "config", "--get", "remote." .. remote_name .. ".url" },
    { text = true },
    vim.schedule_wrap(function(res)
      if res.code == 0 and vim.trim(res.stdout or "") ~= "" then
        finish_with_remote(res.stdout)
      else
        vim.system(
          { "git", "-C", root, "remote" },
          { text = true },
          vim.schedule_wrap(function(res_list)
            local first = vim.split(vim.trim(res_list.stdout or ""), "\n", { plain = true })[1]
            if res_list.code ~= 0 or not first or first == "" then
              finish_with_remote("")
              return
            end
            vim.system(
              { "git", "-C", root, "config", "--get", "remote." .. first .. ".url" },
              { text = true },
              vim.schedule_wrap(function(res_url)
                finish_with_remote(res_url.code == 0 and res_url.stdout or "")
              end)
            )
          end)
        )
      end
    end)
  )
end

function M.browse(opts)
  resolve_git_url(opts, function(url)
    vim.ui.open(url)
    vim.notify("Opened " .. url, vim.log.levels.INFO, { title = "weld" })
  end)
end

function M.yank_url(opts)
  resolve_git_url(opts, function(url)
    pcall(vim.fn.setreg, "+", url)
    pcall(vim.fn.setreg, '"', url)
    vim.notify("Yanked " .. url, vim.log.levels.INFO, { title = "weld" })
  end)
end

local function git_log_dir(opts)
  if opts.root and opts.root ~= "" then
    return vim.fs.normalize(opts.root)
  end
  if opts.cwd and opts.cwd ~= "" then
    return vim.fs.normalize(opts.cwd)
  end
  local ok_root, root_mod = pcall(require, "weld.root")
  if ok_root and type(root_mod.git) == "function" then
    return vim.fs.normalize(root_mod.git())
  end
  return vim.fs.normalize(vim.fs.root(0, ".git") or vim.uv.cwd() or vim.fn.getcwd())
end

function M.log(opts)
  opts = opts or {}
  local ui = require("weld.picker.ui")
  local ok_icons, icons_mod = pcall(require, "weld.icons")
  if ok_icons and type(icons_mod.setup) == "function" then
    icons_mod.setup()
  end

  local dir = git_log_dir(opts)
  local file = opts.file
  local limit = opts.limit or 200
  local title = opts.title or (file and ("Git File History: " .. file) or "Git Log")
  local diff_cache = {}
  local inflight = {}
  local MAX_DIFF_LINES = 3000

  local function format_commit_lines(stdout)
    local lines = split(stdout or "")
    if #lines > MAX_DIFF_LINES then
      local trimmed = vim.list_slice(lines, 1, MAX_DIFF_LINES)
      trimmed[#trimmed + 1] = string.format("[... truncated %d more lines ...]", #lines - MAX_DIFF_LINES)
      return trimmed
    end
    return #lines > 0 and lines or { "(empty commit diff)" }
  end

  local function open_commit_diff(hash)
    if diff_cache[hash] then
      scratch(diff_cache[hash], "diff")
      return
    end
    local cmd = { "git", "-C", dir, "show", "--stat", "--patch", hash }
    if file and file ~= "" then
      cmd[#cmd + 1] = "--"
      cmd[#cmd + 1] = file
    end
    vim.system(cmd, { text = true }, vim.schedule_wrap(function(res)
      if res.code ~= 0 then
        vim.notify(vim.trim(res.stderr or "Failed to load commit diff"), vim.log.levels.ERROR, { title = "weld" })
        return
      end
      local lines = format_commit_lines(res.stdout)
      diff_cache[hash] = lines
      scratch(lines, "diff")
    end))
  end

  local spec = {
    title = title,
    root = dir,
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      session:set_loading(true)
      local gen = session.gen

      local orig_render = session.render_preview_now
      session.render_preview_now = function(self)
        local item = self:get_selected()
        if not item or not item.data or not item.data.hash then
          orig_render(self)
          return
        end
        local hash = item.data.hash
        local subject = item.data.subject or ""
        local short_subject = #subject > 36 and (subject:sub(1, 35) .. "…") or subject
        local preview_title = short_subject ~= "" and (hash .. " · " .. short_subject) or hash
        if diff_cache[hash] then
          item.preview_lines = diff_cache[hash]
          item.preview_ft = "diff"
          item.preview_title = preview_title
          orig_render(self)
          return
        end

        item.preview_lines = { "Loading commit " .. hash .. "..." }
        item.preview_ft = nil
        item.preview_title = hash
        orig_render(self)

        if inflight[hash] then
          return
        end
        inflight[hash] = true
        local cmd = { "git", "-C", dir, "show", "--stat", "--patch", hash }
        if file and file ~= "" then
          cmd[#cmd + 1] = "--"
          cmd[#cmd + 1] = file
        end
        vim.system(cmd, { text = true }, vim.schedule_wrap(function(res)
          inflight[hash] = nil
          if res.code == 0 then
            diff_cache[hash] = format_commit_lines(res.stdout)
          else
            diff_cache[hash] = { vim.trim(res.stderr or ("Failed to load commit " .. hash)) }
          end
          if self.closed then
            return
          end
          local cur = self:get_selected()
          if cur and cur.data and cur.data.hash == hash then
            cur.preview_lines = diff_cache[hash]
            cur.preview_ft = "diff"
            local cur_subj = cur.data.subject or ""
            local cur_short = #cur_subj > 36 and (cur_subj:sub(1, 35) .. "…") or cur_subj
            cur.preview_title = cur_short ~= "" and (hash .. " · " .. cur_short) or hash
            orig_render(self)
          end
        end))
      end

      local cmd = {
        "git",
        "-C",
        dir,
        "log",
        "-n",
        tostring(limit),
        "--pretty=format:%h%x09%ad%x09%an%x09%s",
        "--date=short",
      }
      if file and file ~= "" then
        cmd[#cmd + 1] = "--"
        cmd[#cmd + 1] = file
      end

      vim.system(cmd, { text = true }, vim.schedule_wrap(function(res)
        if not session:is_valid(gen) then
          return
        end
        if res.code ~= 0 then
          session:set_loading(false)
          session:set_status(vim.trim(res.stderr or "git log failed"))
          session:set_items({})
          return
        end

        local items = {}
        local icon_prefix = " "
        for _, line in ipairs(split(res.stdout or "")) do
          local hash, date, author, subject = line:match("^([^\t]+)\t([^\t]+)\t([^\t]+)\t(.*)$")
          if hash then
            local hash_part = hash .. "  "
            local date_part = date .. "  "
            local author_part = author .. "  "
            local body = hash_part .. date_part .. author_part .. subject
            local display = icon_prefix .. body

            local off_hash = #icon_prefix
            local off_date = off_hash + #hash_part
            local off_subj = off_date + #date_part + #author_part

            items[#items + 1] = {
              text = body,
              display = display,
              match_offset = #icon_prefix,
              highlights = {
                { 0, #icon_prefix, "WeldIconRed" },
                { off_hash, off_hash + #hash, "FloatTitle" },
                { off_date, off_subj, "Comment" },
                { off_subj, #display, "Normal" },
              },
              preview_title = hash,
              data = { hash = hash, date = date, author = author, subject = subject },
            }
          end
        end

        session:set_items(items)
      end))
    end,
    on_confirm = function(item)
      if not item or not item.data or not item.data.hash then
        return
      end
      open_commit_diff(item.data.hash)
    end,
    actions = {
      ["<C-y>"] = {
        modes = { "i", "n" },
        fn = function(session, item)
          if not item or not item.data or not item.data.hash then
            return
          end
          local hash = item.data.hash
          pcall(vim.fn.setreg, "+", hash)
          pcall(vim.fn.setreg, '"', hash)
          session:close()
          vim.notify("Yanked commit " .. hash, vim.log.levels.INFO, { title = "weld" })
        end,
      },
    },
  }

  return ui.open(spec, {
    opts = vim.deepcopy(opts),
    resume_fn = function(resume_opts)
      return M.log(resume_opts)
    end,
  })
end

function M.file_history(opts)
  opts = opts or {}
  local buf = buffer(opts.buf)
  local name = api.nvim_buf_is_valid(buf) and api.nvim_buf_get_name(buf) or ""
  if name == "" or vim.bo[buf].buftype ~= "" then
    vim.notify("weld git: current buffer has no file on disk", vim.log.levels.WARN, { title = "weld" })
    return nil
  end
  local root = vim.fs.root(buf, ".git")
  if not root then
    vim.notify("weld git: file is not inside a git repository", vim.log.levels.WARN, { title = "weld" })
    return nil
  end
  local rel = vim.fs.relpath(root, name)
  if not rel or rel == "" then
    vim.notify("weld git: unable to resolve file path relative to git root", vim.log.levels.WARN, { title = "weld" })
    return nil
  end
  return M.log(vim.tbl_extend("force", opts, {
    root = root,
    file = rel,
    title = opts.title or ("Git File History: " .. rel),
  }))
end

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
  map("<leader>gb", M.blame_line, "Git Blame Line")
  map("<leader>gl", function() M.log() end, "Git Log (Root)")
  map("<leader>gL", function() M.log({ cwd = vim.uv.cwd() or vim.fn.getcwd(), title = "Git Log (cwd)" }) end, "Git Log (cwd)")
  map("<leader>gf", function() M.file_history() end, "Git File History")
  vim.keymap.set({ "n", "x" }, "<leader>gB", function() M.browse() end, { desc = "Git Browse", silent = true })
  vim.keymap.set({ "n", "x" }, "<leader>gY", function() M.yank_url() end, { desc = "Git Yank URL", silent = true })
  vim.keymap.set({ "o", "x" }, "ih", select_hunk, { desc = "Inner hunk" })
  M.refresh()
end

return M
