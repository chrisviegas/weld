-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/util/init.lua and util/init.lua
local api, fn, uv = vim.api, vim.fn, vim.uv

local M = {}
local langs, roots = {}, {}

local function notifier(level)
  return function(msg)
    vim.notify(type(msg) == "table" and table.concat(msg, "\n") or msg, level, { title = "Picker" })
  end
end
M.info = notifier(vim.log.levels.INFO)
M.warn = notifier(vim.log.levels.WARN)
M.error = notifier(vim.log.levels.ERROR)

function M.keycode(keys)
  return api.nvim_replace_termcodes(keys, true, true, true)
end

function M.merge(...)
  return vim.tbl_deep_extend("force", ...)
end

function M.wo(win, opts)
  for k, v in pairs(opts) do
    api.nvim_set_option_value(k, v, { scope = "local", win = win })
  end
end

function M.is_float(win)
  return api.nvim_win_get_config(win or 0).relative ~= ""
end

function M.path_type(path)
  local stat = uv.fs_stat(path)
  return stat and stat.type or "file"
end

function M.path(item)
  if not (item and item.file) then
    return
  end
  if not item._path then
    local file = item.file
    if item.cwd and file:sub(1, 1) ~= "/" and not file:find("^%w+://") then
      file = item.cwd .. "/" .. file
    end
    item._path = vim.fs.normalize(file, { expand_env = false })
  end
  return item._path
end

-- The item's directory: itself when it is one, otherwise its parent.
function M.dir(item)
  local path = M.path(item)
  return M.path_type(path) == "directory" and path or vim.fs.dirname(path)
end

-- Git root of a path, or nil. `.git` may be a file (worktrees, submodules).
function M.git_root(path)
  path = vim.fs.normalize(path)
  local dir = path
  while dir and roots[dir] == nil do
    if uv.fs_stat(dir .. "/.git") then
      roots[dir] = dir
      break
    end
    local parent = vim.fs.dirname(dir)
    if parent == dir then
      roots[dir] = false
      break
    end
    dir = parent
  end
  -- Remember the whole chain: the file list asks for every visible row.
  local root = roots[dir] or false
  while path ~= dir do
    roots[path] = root
    path = vim.fs.dirname(path)
  end
  return root or nil
end

function M.confirm(prompt, cb)
  vim.ui.select({ "No", "Yes" }, { prompt = prompt }, function(_, idx)
    if idx == 2 then
      cb()
    end
  end)
end

-- Run a command; `cb(stdout)` on success, an error notification otherwise.
function M.cmd(cmd, cb, opts)
  opts = opts or {}
  vim.system(cmd, { cwd = opts.cwd, stdin = opts.input and opts.input .. "\n", text = true }, vim.schedule_wrap(function(res)
    if res.code ~= 0 then
      M.error(("Command failed: `%s`\n%s"):format(table.concat(cmd, " "), vim.trim(res.stderr .. res.stdout)))
      return
    end
    cb(res.stdout)
  end))
end

-- Join the item's fields that are set.
function M.text(item, keys)
  local parts = {}
  for _, key in ipairs(keys) do
    local v = item[key]
    if v then
      parts[#parts + 1] = (key == "pos" or key == "end_pos") and v[1] .. ":" .. v[2] or tostring(v)
    end
  end
  return table.concat(parts, " ")
end

function M.icon(name, cat, opts)
  local icons = require("weld.icons")
  if cat == "directory" then
    return opts and opts.fallback and opts.fallback.dir or "󰉋 ", "Directory"
  elseif cat == "filetype" then
    return icons.file("", name)
  end
  return icons.file(name)
end

function M.set_hl(groups, opts)
  for name, hl in pairs(groups) do
    hl = type(hl) == "string" and { link = hl } or vim.deepcopy(hl)
    hl.default = true
    api.nvim_set_hl(0, (opts and opts.prefix or "") .. name, hl)
  end
end

-- Leave visual mode and return what was selected.
function M.visual()
  local mode = fn.mode()
  if not mode:find("^[vV\22]") then
    return
  end
  local lines = fn.getregion(fn.getpos("v"), fn.getpos("."), { type = mode })
  vim.cmd("normal! " .. mode)
  return {
    buf = api.nvim_get_current_buf(),
    pos = api.nvim_buf_get_mark(0, "<"),
    end_pos = api.nvim_buf_get_mark(0, ">"),
    text = table.concat(lines, "\n"),
  }
end

-- Overlay a letter on every window of the tab and return the one the user picks.
function M.pick_win(main)
  local chars, overlays, wins = "asdfghjkl", {}, {}
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if not M.is_float(win) and not vim.bo[api.nvim_win_get_buf(win)].filetype:find("^weld_picker") then
      wins[#wins + 1] = win
    end
  end
  if #wins < 2 then
    return wins[1]
  end
  for i, win in ipairs(wins) do
    local c = chars:sub(i, i)
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    api.nvim_buf_set_lines(buf, 0, -1, false, { "", "   " .. c, "" })
    local overlay = api.nvim_open_win(buf, false, {
      relative = "win", win = win, width = 7, height = 3, style = "minimal", border = "none", focusable = false,
      row = math.max(0, math.floor((api.nvim_win_get_height(win) - 3) / 2)),
      col = math.max(0, math.floor((api.nvim_win_get_width(win) - 7) / 2)),
    })
    vim.wo[overlay].winhighlight = "NormalFloat:WeldPickerPickWin" .. (win == main and "Current" or "")
    overlays[c] = { win = win, overlay = overlay }
  end
  vim.cmd("redraw!")
  local ok, char = pcall(fn.getcharstr)
  for _, o in pairs(overlays) do
    api.nvim_win_close(o.overlay, true)
  end
  if ok and char == "\r" then
    return main
  end
  return ok and overlays[char] and overlays[char].win or nil
end

function M.truncpath(path, len, opts)
  opts = opts or {}
  local cwd = vim.fs.normalize(opts and opts.cwd or vim.fn.getcwd(0), { expand_env = false })
  local home = vim.fs.normalize("~")
  path = vim.fs.normalize(path, { expand_env = false })

  if path:find(cwd .. "/", 1, true) == 1 and #path > #cwd then
    path = path:sub(#cwd + 2)
  else
    local root = M.git_root(path)
    if root and root ~= "" and path:find(root, 1, true) == 1 then
      local tail = vim.fn.fnamemodify(root, ":t")
      path = "⋮" .. tail .. "/" .. path:sub(#root + 2)
    elseif path:find(home, 1, true) == 1 then
      path = "~" .. path:sub(#home + 1)
    end
  end
  path = path:gsub("/$", "")

  if opts.kind == "left" then
    return M.truncate(path, len, true)
  elseif opts.kind == "right" then
    return M.truncate(path, len, false)
  end

  if api.nvim_strwidth(path) <= len then
    return path
  end

  local parts = vim.split(path, "/")
  if #parts < 2 then
    return path
  end
  local ret = table.remove(parts)
  local first = table.remove(parts, 1)
  if first == "~" and #parts > 0 then
    first = "~/" .. table.remove(parts, 1)
  end
  local width = api.nvim_strwidth(ret) + api.nvim_strwidth(first) + 3
  if width > len then
    return first .. "/…/" .. M.truncate(ret, len - api.nvim_strwidth(first) - 3, true)
  end
  while width < len and #parts > 0 do
    local part = table.remove(parts) .. "/"
    local w = api.nvim_strwidth(part)
    if width + w > len then
      break
    end
    ret = part .. ret
    width = width + w
  end
  return first .. "/…/" .. ret
end

function M.align(text, width, opts)
  text = text or ""
  opts = opts or {}
  opts.align = opts.align or "left"
  local tw = api.nvim_strwidth(text)
  if tw > width then
    return opts.truncate and (vim.fn.strcharpart(text, 0, width - 1) .. "…") or text
  end
  local left = math.floor((width - tw) / 2)
  local right = width - tw - left
  if opts.align == "left" then
    left, right = 0, width - tw
  elseif opts.align == "right" then
    left, right = width - tw, 0
  end
  return (" "):rep(left) .. text .. (" "):rep(right)
end

function M.truncate(text, width, left)
  local tw = api.nvim_strwidth(text)
  if tw > width then
    return left and "…" .. vim.fn.strcharpart(text, tw - width + 1, width - 1)
      or vim.fn.strcharpart(text, 0, width - 1) .. "…"
  end
  return text
end

-- Expand `{key}` and `{key:default}` from data; unknown keys stay as they are.
function M.tpl(str, data)
  return (str:gsub("%b{}", function(w)
    local key, default = w:sub(2, -2):match("^(.-):(.*)$")
    local ret = data[key or w:sub(2, -2)]
    if ret == "" and default then
      return default
    end
    return ret or w
  end))
end

function M.title(str)
  return table.concat(
    vim.tbl_map(function(s)
      return s:sub(1, 1):upper() .. s:sub(2)
    end, vim.split(str, "_")),
    " "
  )
end

-- Split `pattern -- -g "*.lua" -t lua` into the pattern and its arguments.
function M.parse(str)
  local pattern, rest = str:match("^(.-)%s+%-%-%s*(.*)$")
  if not pattern then
    return str, {}
  end
  local args, cur, quote = {}, nil, nil
  for c in rest:gmatch(".") do
    if c == quote then
      quote = nil
    elseif not quote and (c == "'" or c == '"') then
      quote, cur = c, cur or ""
    elseif c:find("%s") and not quote then
      args[#args + 1], cur = cur, nil
    else
      cur = (cur or "") .. c
    end
  end
  args[#args + 1] = cur
  return vim.trim(pattern), args
end

-- Resolves the item if it has a resolve function
function M.resolve(item)
  if item and item.resolve then
    item.resolve(item)
    item.resolve = nil
  end
  return item
end

-- Reads the lines of a file.
-- This is about 8x faster than `vim.fn.readfile`
-- and 3x faster than `io.lines` using a
-- test files of 225KB and 8300 lines.
function M.lines(file)
  local fd = vim.uv.fs_open(file, "r", 438)
  if not fd then
    return {}
  end
  local stat = assert(vim.uv.fs_fstat(fd))
  local data = assert(vim.uv.fs_read(fd, stat.size, 0))
  vim.uv.fs_close(fd)

  local lines, from = {}, 1 --- @type string[], number
  while from <= #data do
    local nl = data:find("\n", from, true)
    if nl then
      local cr = data:byte(nl - 1, nl - 1) == 13 -- \r
      local line = data:sub(from, nl - (cr and 2 or 1))
      lines[#lines + 1] = line
      from = nl + 1
    else
      lines[#lines + 1] = data:sub(from)
      break
    end
  end
  return lines
end

-- Resolves the location of an item to byte positions
function M.resolve_loc(item, buf)
  if not item or not item.loc or item.loc.resolved then
    return item
  end

  local lines = {}
  if item.buf and api.nvim_buf_is_loaded(item.buf) then
    -- valid and loaded buffer
    lines = api.nvim_buf_get_lines(item.buf, 0, -1, false)
  elseif item.buf and vim.uri_from_bufnr(item.buf):sub(1, 4) ~= "file" then
    -- item buffer with a custom uri
    vim.fn.bufload(item.buf)
    lines = api.nvim_buf_get_lines(item.buf, 0, -1, false)
  elseif buf and api.nvim_buf_is_valid(buf) then
    -- custom buffer (typically for preview)
    lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  elseif item.file then
    -- last resort, read the file
    lines = M.lines(item.file)
  end

  local function resolve(pos)
    if not pos then
      return
    end
    local line = lines[pos.line + 1]
    local col = line and vim.str_byteindex(line, item.loc.encoding, pos.character, false) or pos.character
    return { pos.line + 1, col }
  end
  item.pos = resolve(item.loc.range["start"])
  item.end_pos = resolve(item.loc.range["end"]) or item.end_pos
  item.loc.resolved = true
  return item
end

-- Returns the relative time from a given time
-- as ... ago
function M.reltime(time)
  local delta = os.time() - time
  local tpl = {
    { 1, 60, "just now", "just now" },
    { 60, 3600, "a minute ago", "%d minutes ago" },
    { 3600, 3600 * 24, "an hour ago", "%d hours ago" },
    { 3600 * 24, 3600 * 24 * 7, "yesterday", "%d days ago" },
    { 3600 * 24 * 7, 3600 * 24 * 7 * 4, "a week ago", "%d weeks ago" },
  }
  for _, v in ipairs(tpl) do
    if delta < v[2] then
      local value = math.floor(delta / v[1] + 0.5)
      return value == 1 and v[3] or v[4]:format(value)
    end
  end
  if os.date("%Y", time) == os.date("%Y") then
    return os.date("%b %d", time)
  end
  return os.date("%b %d, %Y", time)
end

function M.modeline(buf)
  if not api.nvim_buf_is_valid(buf) then
    return
  end
  local lines = api.nvim_buf_get_lines(buf, 0, vim.o.modelines, false)
  vim.list_extend(lines, api.nvim_buf_get_lines(buf, -vim.o.modelines, -1, false))
  for _, line in ipairs(lines) do
    local m, options = line:match("%S*%s+(%w+):%s*(.-)%s*$")
    if vim.tbl_contains({ "vi", "vim", "ex" }, m) and options then
      local set = vim.split(options, "[:%s]+")
      local ret = {}
      for _, v in ipairs(set) do
        if v ~= "" then
          local k, val = v:match("([^=]+)=(.+)")
          if k then
            ret[k] = tonumber(val) or val
          else
            ret[v:gsub("^no", "")] = v:find("^no") and false or true
          end
        end
      end
      return ret
    end
  end
end

function M.color(group, prop)
  prop = prop or "fg"
  group = type(group) == "table" and group or { group }
  for _, g in ipairs(group) do
    local hl = api.nvim_get_hl(0, { name = g, link = false, create = false })
    if hl[prop] then
      return string.format("#%06x", hl[prop])
    end
  end
end

function M.blend(fg, bg, alpha)
  local bg_rgb = { tonumber(bg:sub(2, 3), 16), tonumber(bg:sub(4, 5), 16), tonumber(bg:sub(6, 7), 16) }
  local fg_rgb = { tonumber(fg:sub(2, 3), 16), tonumber(fg:sub(4, 5), 16), tonumber(fg:sub(6, 7), 16) }
  local blend = function(i)
    local ret = (alpha * fg_rgb[i] + ((1 - alpha) * bg_rgb[i]))
    return math.floor(math.min(math.max(0, ret), 255) + 0.5)
  end
  return string.format("#%02x%02x%02x", blend(1), blend(2), blend(3))
end

function M.normkey(key)
  return (fn.keytrans(M.keycode(key)):gsub("<lt>", "<"))
end

-- Call right away, then at most once every `ms`; the last call always runs.
function M.throttle(cb, ms)
  local waiting, again = false, false
  local function run()
    if waiting then
      again = true
      return
    end
    waiting, again = true, false
    vim.defer_fn(function()
      waiting = false
      if again then
        run()
      end
    end, ms)
    cb()
  end
  return run
end

function M.spinner()
  local spinner = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
  return spinner[math.floor(vim.uv.hrtime() / (1e6 * 80)) % #spinner + 1]
end

function M.get_lang(lang)
  lang = type(lang) == "number" and vim.bo[lang].filetype or lang
  lang = lang and vim.treesitter.language.get_lang(lang) or lang
  if lang and lang ~= "" and langs[lang] == nil then
    local ok, ret = pcall(vim.treesitter.language.add, lang)
    langs[lang] = ok and ret or false
  end
  return langs[lang] and lang or nil
end

return M
