-- File explorer: neo-tree.nvim behaviour (filesystem, buffers and git_status sources) on the Rust core.
-- Derived from neo-tree.nvim (MIT, nvim-neo-tree contributors).
local M = {}

local api, uv, fn = vim.api, vim.uv, vim.fn
local bridge = require("weld.bridge")
local round = require("weld.round")

local NS = api.nvim_create_namespace("weld_explorer")
local GROUP = api.nvim_create_augroup("WeldExplorer", { clear = true })
local FT = "weld_explorer"
local SOURCES = { "filesystem", "buffers", "git_status" }
local WIDTH, HEIGHT = 40, 15
local PAD = 3 -- cells between a side of the panel and what is in it: the edge, the end of the pill, one of air
-- Windows showing these filetypes/buftypes are never reused to open a file.
local KEEP_WINDOWS = { terminal = true, trouble = true, weld_trouble = true, qf = true, quickfix = true, Outline = true, [FT] = true }
local TIME_FORMAT = "%Y-%m-%d %I:%M %p"
local CONFLICTS = { DD = true, AU = true, UD = true, UA = true, DU = true, AA = true, UU = true }

local states = {} ---@type table<string, table>
local prior_windows = {} ---@type table<integer, integer[]>
local clipboard_actions = { copy = "Copied", cut = "Cut" }
local refresh, render, command ---@type function, function, table

local function notify(msg, level)
  vim.notify(msg, vim.log.levels[level or "INFO"], { title = "Neo-tree" })
end

local timers = {}
local function debounce(key, ms, callback)
  local timer = timers[key] or assert(uv.new_timer())
  timers[key] = timer
  timer:start(ms, 0, function()
    timer:stop()
    timer:close()
    timers[key] = nil
    vim.schedule(callback)
  end)
end

---------------------------------------------------------------------------------------------------
-- Paths
---------------------------------------------------------------------------------------------------

local function join(dir, name)
  return dir == "/" and "/" .. name or dir .. "/" .. name
end

local function is_sub(root, path)
  return path == root or root == "/" or vim.startswith(path, root .. "/")
end

local function normalize(path)
  path = vim.fs.normalize(vim.fs.abspath(path), { expand_env = false })
  return #path > 1 and (path:gsub("/+$", "")) or path
end

-- File names may contain newlines, which a one-line input cannot hold.
local function escape_name(name)
  return (name:gsub("\\", "\\\\"):gsub("\n", "\\n"))
end

local function unescape_name(name)
  return (name:gsub("\\([\\n])", { ["\\"] = "\\", n = "\n" }))
end

-- Bash-style `{a,b}` and `{1..3}` expansion, so `a` can create several files at once.
local function brace_expand(text)
  local start, stop = text:find("%b{}")
  if not start then
    return { text }
  end
  local body, parts = text:sub(start + 1, stop - 1), {}
  local from, to = body:match("^(-?%d+)%.%.(-?%d+)$")
  if from then
    local pad = (from:match("^-?0%d") or to:match("^-?0%d")) and "%0" .. math.max(#from, #to) .. "d" or "%d"
    local first, last = tonumber(from), tonumber(to)
    for i = first, last, first <= last and 1 or -1 do
      parts[#parts + 1] = pad:format(i)
    end
  else
    local depth, piece = 0, ""
    for char in (body .. ","):gmatch(".") do
      depth = depth + (char == "{" and 1 or char == "}" and -1 or 0)
      if char == "," and depth == 0 then
        parts[#parts + 1], piece = piece, ""
      else
        piece = piece .. char
      end
    end
    if #parts == 1 then
      parts[1] = "{" .. parts[1] .. "}"
      local out = {}
      for _, tail in ipairs(brace_expand(text:sub(stop + 1))) do
        out[#out + 1] = text:sub(1, start - 1) .. parts[1] .. tail
      end
      return out
    end
  end
  local out = {}
  for _, part in ipairs(parts) do
    for _, middle in ipairs(brace_expand(part)) do
      for _, tail in ipairs(brace_expand(text:sub(stop + 1))) do
        out[#out + 1] = text:sub(1, start - 1) .. middle .. tail
      end
    end
  end
  return out
end

---------------------------------------------------------------------------------------------------
-- Highlights
---------------------------------------------------------------------------------------------------

-- Only the first foreground found is taken: signs may bring the background of their column.
local COLORS = {
  Added = { "NeoTreeGitAdded", "GitSignsAdd", "Added" },
  Deleted = { "NeoTreeGitDeleted", "GitSignsDelete", "Removed" },
  Modified = { "NeoTreeGitModified", "GitSignsChange", "Changed" },
  Renamed = { "NeoTreeGitRenamed", "NeoTreeGitModified", "GitSignsChange", "Changed" },
  Untracked = { "NeoTreeGitUntracked", "NeoTreeGitAdded", "GitSignsAdd", "Added" },
  Conflict = { "NeoTreeGitConflict", "DiagnosticError" },
  Unsaved = { "NeoTreeModified", "DiagnosticWarn" },
  Error = { "DiagnosticSignError", "DiagnosticError" },
  Warn = { "DiagnosticSignWarn", "DiagnosticWarn" },
  Info = { "DiagnosticSignInfo", "DiagnosticInfo" },
  Hint = { "DiagnosticSignHint", "DiagnosticHint" },
}
local highlights_ready = false

-- Runs when the first tree opens and whenever the tones or the terminal change.
local function setup_highlights()
  highlights_ready = true
  local tones = round.colors()
  local calm = round.mix(tones.panel, tones.text, 0.08)
  local function set(name, spec)
    api.nvim_set_hl(0, "WeldTree" .. name, spec)
  end
  for name, groups in pairs(COLORS) do
    local color
    for _, group in ipairs(groups) do
      color = color or api.nvim_get_hl(0, { name = group, link = false }).fg
    end
    set(name, { fg = color or tones.text })
  end
  set("Pill", { bg = tones.pill, bold = true })
  set("Calm", { bg = calm }) -- the pill when another window has the focus
  set("CalmEdge", { fg = calm, bg = round.filled() and tones.panel or nil })
  set("Cursor", { blend = 100, nocombine = true })
  set("None", {})
end

local shown_cursor ---@type string? 'guicursor' while the tree hides the cursor

--- The pill is the cursor of the tree.
local function hide_cursor(hide)
  if hide and not shown_cursor then
    shown_cursor = vim.o.guicursor
    vim.o.guicursor = (shown_cursor ~= "" and shown_cursor .. "," or "") .. "n-v:WeldTreeCursor"
  elseif not hide and shown_cursor then
    vim.o.guicursor, shown_cursor = shown_cursor, nil
  end
end

---------------------------------------------------------------------------------------------------
-- Text
---------------------------------------------------------------------------------------------------

local function width_of(text)
  return text:find("[\128-\255]") and api.nvim_strwidth(text) or #text
end

--- `text` in at most `width` cells; `tail` keeps its end instead of its start.
local function fit(text, width, tail)
  if width_of(text) <= width then
    return text
  elseif width < 1 then
    return ""
  end
  local length = fn.strchars(text)
  local count, cut = math.min(length, width) + 1, nil
  repeat
    count = count - 1
    cut = tail and fn.strcharpart(text, length - count) or fn.strcharpart(text, 0, count)
  until width_of(cut) < width
  return tail and "…" .. cut or cut .. "…"
end

---------------------------------------------------------------------------------------------------
-- Popups
---------------------------------------------------------------------------------------------------

local states_side ---@type fun(): string?, integer?

--- A rounded panel beside the tree, its first line level with the cursor. Over the page it is filled as the tree;
--- where it has to cover the tree it is an outline on the tone of the page.
local function open_popup(title, width, height, opts)
  opts = opts or {}
  width = math.max(width, api.nvim_strwidth(title)) + 2 * (PAD - 1)
  local side, room = states_side()
  local outlined = side ~= nil and room < math.min(width + 2, 34)
  width = math.min(width, (side and not outlined and room or vim.o.columns) - 2)
  height = math.min(height + 1, vim.o.lines - vim.o.cmdheight - 3) -- one row for the title
  local config = {
    relative = outlined and "cursor" or "editor",
    row = 1,
    col = 0,
    width = width,
    height = height,
    style = "minimal",
    zindex = opts.zindex or 50,
  }
  if not outlined then
    local row, col = fn.screenrow() - 1, fn.screencol() - 1
    config.row = math.max(side and api.nvim_win_get_position(0)[1] or 0, math.min(row - 2, vim.o.lines - vim.o.cmdheight - height - 2))
    config.col = side == "right" and room - width - 2 or side == "left" and vim.o.columns - room or col
  end
  local border, normal = round.border(width, outlined)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "weld_explorer_popup"
  local win = api.nvim_open_win(buf, true, vim.tbl_extend("force", config, border))
  vim.wo[win].winhighlight = ("NormalFloat:%s,WinBar:%s,WinBarNC:%s,FoldColumn:%s,FloatBorder:WeldOutline"):gsub("%%s", normal)
  vim.wo[win].foldcolumn = tostring(PAD - 1) -- air at the left that stays when a long text scrolls
  vim.wo[win].winbar = "%#WeldMuted#" .. (" "):rep(PAD - 1) .. fit(title, width - 2 * (PAD - 1)):gsub("%%", "%%%%")
  local closed = false
  local function close()
    if closed then
      return
    end
    closed = true
    if api.nvim_win_is_valid(win) then
      api.nvim_win_close(win, true)
    end
    if opts.on_close then
      opts.on_close()
    end
  end
  api.nvim_create_autocmd("BufLeave", { buffer = buf, once = true, callback = vim.schedule_wrap(close) })
  return buf, win, close
end

--- One-line input. Returns buf, win and close; `submit(text)` runs after the float is gone.
local function input(title, default, submit, opts)
  opts = opts or {}
  local origin = api.nvim_get_current_win()
  local buf, win, close = (opts.open or open_popup)(title, opts.width or 28, 1, opts)
  api.nvim_buf_set_lines(buf, 0, -1, false, { default or "" })
  api.nvim_buf_set_extmark(buf, NS, 0, 0, {
    id = 2,
    virt_text = opts.prompt or { { "" } },
    virt_text_pos = "inline",
    right_gravity = false,
  })
  local function dismiss()
    vim.cmd.stopinsert()
    close()
    if api.nvim_win_is_valid(origin) then
      api.nvim_set_current_win(origin)
    end
  end
  local function map(mode, lhs, rhs)
    vim.keymap.set(mode, lhs, rhs, { buffer = buf, nowait = true })
  end
  map({ "i", "n" }, "<cr>", function()
    local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "")
    dismiss()
    submit(text)
  end)
  map({ "i", "n" }, "<esc>", dismiss)
  map("n", "q", dismiss)
  map("i", "<C-w>", "<C-S-w>")
  if opts.completion then
    vim.bo[buf].omnifunc = ""
    map("i", "<Tab>", function()
      if fn.pumvisible() == 1 then
        return api.nvim_feedkeys(vim.keycode("<C-n>"), "n", false)
      end
      local text = api.nvim_get_current_line():sub(1, api.nvim_win_get_cursor(win)[2])
      local found = fn.globpath((opts.completion:gsub(",", "\\,")), text .. "*", true, true)
      fn.complete(1, vim.tbl_map(function(path)
        return path:sub(#opts.completion + 2) .. (fn.isdirectory(path) == 1 and "/" or "")
      end, found))
    end)
  end
  vim.cmd("startinsert!")
  -- A prompt opened by another prompt's <cr> is still under that one's pending stopinsert.
  vim.schedule(function()
    if api.nvim_get_current_win() == win then
      vim.cmd("startinsert!")
    end
  end)
  return buf, win, dismiss
end

local function confirm(message, callback)
  input(message, "", function(text)
    callback(text == "y" or text == "Y")
  end, { prompt = { { "y/n: ", "WeldMuted" } } })
end

local function alert(title, lines)
  local hint = "Press <Escape> or <Enter> to close"
  local width = #hint
  for _, line in ipairs(lines) do
    width = math.max(width, api.nvim_strwidth(line))
  end
  lines = vim.list_extend(vim.deepcopy(lines), { "", hint })
  local buf, _, close = open_popup(title, width, #lines, { zindex = 60 })
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  api.nvim_buf_set_extmark(buf, NS, #lines - 1, 0, { end_row = #lines, hl_group = "WeldFaint", strict = false })
  for _, lhs in ipairs({ "<esc>", "<cr>" }) do
    vim.keymap.set("n", lhs, close, { buffer = buf })
  end
end

---------------------------------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------------------------------

local function get_state(source, win)
  local tab = api.nvim_get_current_tabpage()
  local key = win and "win" .. win or tab .. source
  if not states[key] then
    states[key] = {
      key = key,
      name = source,
      tab = tab,
      target_win = win,
      position = win and "current" or "right",
      dirs = {},
      dir_seq = {},
      seq = 0,
      expanded = {},
      explicit = {},
      seen = {},
      git_base = {}, -- worktree -> ref its files are compared with too
      clipboard = {},
      selected = {},
      undo = {},
      watchers = {},
      nodes = {},
      lines = {},
      width = WIDTH,
    }
  end
  return states[key]
end

local function is_visible(S)
  return S.win ~= nil and api.nvim_win_is_valid(S.win) and S.buf ~= nil and api.nvim_win_get_buf(S.win) == S.buf
end

--- Side of the current tree and the cells left beside it, for popups; nil outside a tree.
function states_side()
  local S = states[vim.b.weld_explorer_key or 0]
  if not S or not is_visible(S) then
    return
  end
  local col = api.nvim_win_get_position(S.win)[2]
  if S.position == "right" then
    return "right", col - 1
  elseif S.position == "left" then
    return "left", vim.o.columns - col - api.nvim_win_get_width(S.win) - 1
  end
  return S.position, 0
end

local function visible_states(source)
  local out = {}
  for _, S in pairs(states) do
    if (not source or S.name == source) and is_visible(S) then
      out[#out + 1] = S
    end
  end
  return out
end

local function is_float(win)
  return api.nvim_win_get_config(win).relative ~= ""
end

local function current_file()
  if is_float(0) or vim.bo.filetype == FT or vim.bo.buftype ~= "" then
    return nil
  end
  local name = api.nvim_buf_get_name(0)
  return name ~= "" and not name:find("^%w+://") and vim.fs.normalize(name, { expand_env = false }) or nil
end

local function node_at(S, line)
  line = line or api.nvim_win_get_cursor(S.win)[1]
  return S.nodes[line]
end

---------------------------------------------------------------------------------------------------
-- Tree building
---------------------------------------------------------------------------------------------------

local function sort_nodes(S, nodes)
  local sort = S.sort
  local scores = S.search and S.search.scores
  table.sort(nodes, function(a, b)
    if scores then
      local x, y = scores[a.path] or 0, scores[b.path] or 0
      if x ~= y then
        return x > y
      end
    elseif a.type ~= b.type then
      return a.type < b.type
    end
    if sort then
      local x, y = sort.field(a), sort.field(b)
      if x ~= y then
        if sort.direction < 0 then
          return x > y
        end
        return x < y
      end
    end
    return a.path < b.path
  end)
end

-- Why an entry is filtered: `hide` drives visibility and `hl` its colour when shown anyway.
local function filter_of(entry, parent)
  local by_name = entry.name == ".DS_Store" or entry.name == "thumbs.db"
  local dot = entry.name:sub(1, 1) == "."
  local ignored = entry.gitignored or entry.ignored
  local hl = ignored and "WeldFaint" or (by_name or dot) and "WeldMuted"
  if by_name or dot then
    return { hide = true, hl = hl }
  elseif entry.ignored ~= nil then
    return { hide = entry.ignored, hl = hl or parent and parent.hl }
  elseif entry.gitignored then
    return { hide = true, hl = hl }
  end
  return parent
end

local function extension(name)
  return name:match("^.+%.([^.]+)$")
end

local function entry_node(entry)
  return {
    id = entry.path,
    name = entry.name,
    path = entry.path,
    type = entry.is_dir and "directory" or entry.link_to and not uv.fs_stat(entry.path) and "link" or "file",
    ext = not entry.is_dir and extension(entry.name) or nil,
    link_to = entry.link_to,
    size = entry.size,
    mtime = entry.mtime,
    birthtime = entry.birthtime,
  }
end

local function filesystem_children(S, dir, parent_filter)
  local out, hidden = {}, 0
  for _, entry in ipairs(S.dirs[dir] or {}) do
    local filter = filter_of(entry, parent_filter)
    if not filter or not filter.hide or S.show_hidden or S.reveal and is_sub(entry.path, S.reveal) then
      local node = entry_node(entry)
      node.filter = filter
      if entry.is_dir then
        node.loaded = S.dirs[entry.path] ~= nil
        node.has_children = node.loaded and #S.dirs[entry.path] > 0
        node.expanded = node.has_children and S.expanded[entry.path] == true
        node.children = node.expanded and filesystem_children(S, entry.path, filter) or nil
      end
      out[#out + 1] = node
    else
      hidden = hidden + 1
    end
  end
  sort_nodes(S, out)
  if hidden > 0 then
    out[#out + 1] = {
      id = dir .. "/_hidden_message",
      name = ("%d hidden %s"):format(hidden, hidden > 1 and "items" or "item"),
      type = "message",
    }
  end
  return out
end

-- Tree for a flat list of nodes (buffers, git status, search results), creating their directories.
local function tree_from_paths(S, root, leaves)
  local index = { [root.path] = root }
  root.children = {}
  local function directory(path)
    if index[path] then
      return index[path]
    end
    local node = { id = path, name = vim.fs.basename(path), path = path, type = "directory", loaded = true, children = {} }
    index[path] = node
    table.insert(directory(vim.fs.dirname(path)).children, node)
    return node
  end
  for _, leaf in ipairs(leaves) do
    if leaf.type == "directory" then
      directory(leaf.path)
    else
      table.insert(directory(leaf.parent or vim.fs.dirname(leaf.path)).children, leaf)
    end
  end
  local function finish(node)
    if S.name == "buffers" and node ~= root then
      while #node.children == 1 and node.children[1].children do
        local child = node.children[1]
        child.name = node.name .. "/" .. child.name
        for key, value in pairs(child) do
          node[key] = value
        end
      end
    end
    if not S.seen[node.id] then
      S.seen[node.id], S.expanded[node.id] = true, true
    end
    node.has_children = #node.children > 0
    node.expanded = node == root or node.has_children and S.expanded[node.id] == true
    sort_nodes(S, node.children)
    for _, child in ipairs(node.children) do
      if child.children then
        finish(child)
      end
    end
  end
  finish(root)
end

local function buffer_leaves(S, extra_roots)
  local leaves, terminals = {}, {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local name = api.nvim_buf_get_name(buf)
    local cwd = name:match("^term://(.*)//.*")
    if cwd then
      local path = normalize(fn.fnamemodify(cwd, ":p"))
      if is_sub(S.path, path) then
        terminals[#terminals + 1] =
          { id = name, name = (vim.b[buf].term_title or cwd):gsub("^term://.-//%d+:", ""), path = path, ext = "terminal", type = "terminal", bufnr = buf }
      end
    elseif api.nvim_buf_is_loaded(buf) and vim.bo[buf].buflisted then
      if name == "" then
        leaves[#leaves + 1] =
          { id = tostring(buf), name = "[No Name]", path = "[No Name]", parent = S.path, type = "file", bufnr = buf }
      elseif is_sub(S.path, name) then
        leaves[#leaves + 1] =
          { id = name, name = vim.fs.basename(name), path = name, ext = extension(name), type = "file", bufnr = buf }
      end
    end
  end
  if #terminals > 0 then
    if not S.seen.Terminals then
      S.seen.Terminals, S.expanded.Terminals = true, true
    end
    extra_roots[#extra_roots + 1] = {
      id = "Terminals",
      name = "Terminals",
      path = "Terminals",
      ext = "terminal",
      type = "terminal",
      children = terminals,
      has_children = true,
      expanded = S.expanded.Terminals,
    }
  end
  return leaves
end

local function build_tree(S)
  local root = {
    id = S.path,
    path = S.path,
    name = fn.fnamemodify(S.path, ":~"),
    type = "directory",
    loaded = true,
    expanded = true,
  }
  local roots = { root }
  if S.search and S.search.found then
    root.search = S.search.term
    tree_from_paths(S, root, S.search.found)
  elseif S.name == "filesystem" then
    root.loaded = S.dirs[S.path] ~= nil
    root.children = filesystem_children(S, S.path)
    root.has_children = #root.children > 0
    if root.loaded and not root.has_children then
      root.children[1] = { id = S.path .. "/_empty_message", name = "empty", type = "message" }
    end
  elseif S.name == "buffers" then
    tree_from_paths(S, root, buffer_leaves(S, roots))
  else
    local leaves = {}
    for path, status in pairs(S.git and S.git.entries or {}) do
      if status ~= "!" then
        leaves[#leaves + 1] = { id = path, name = vim.fs.basename(path), path = path, ext = extension(path), type = "file" }
      end
    end
    tree_from_paths(S, root, leaves)
  end
  return roots
end

---------------------------------------------------------------------------------------------------
-- Rendering
---------------------------------------------------------------------------------------------------

local function git_code(S, path)
  local git = S.git
  if not git or not git.root or not is_sub(git.root, path) then
    return nil
  end
  local code = git.entries[path] or git.parents[path]
  if code then
    return code
  end
  -- Everything below an untracked or ignored directory shares its code.
  git.inherited = git.inherited or {}
  local function inherited(dir)
    local known = git.inherited[dir]
    if known == nil then
      local own = git.entries[dir]
      if own then
        known = (own == "?" or own == "!") and own
      else
        known = #dir > #git.root and inherited(dir:match("^(.*)/"))
      end
      git.inherited[dir] = known or false
    end
    return known
  end
  return #path > #git.root and inherited(path:match("^(.*)/")) or nil
end

local function change(code)
  if code == "M" or code == "U" then
    return "Modified"
  elseif code == "R" then
    return "Renamed"
  elseif code == "D" then
    return "Deleted"
  elseif code ~= "." and code ~= "" then
    return "Added"
  end
end

--- Marks for a git status code (a check for what is staged, a letter for what is not) and the color of the name.
local function git_component(code)
  if code == "?" then
    return { { "?", "WeldTreeUntracked" } }, "WeldTreeUntracked"
  elseif code == "!" then
    return {}, "WeldFaint"
  elseif CONFLICTS[code] then
    return { { "!", "WeldTreeConflict" } }, "WeldTreeConflict"
  end
  local staged, changed = change(code:sub(1, 1)), change(code:sub(2, 2))
  local out = {}
  if staged then
    out[1] = { "✓", "WeldTreeAdded" }
  end
  if changed then
    out[#out + 1] = { changed:sub(1, 1), "WeldTree" .. changed }
  end
  return out, (changed or staged) and "WeldTree" .. (changed or staged)
end

local function diagnostics_lookup()
  local lookup = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local severity = vim.diagnostic.is_enabled({ bufnr = buf }) and next(vim.diagnostic.count(buf)) and math.huge
    if severity then
      for level in pairs(vim.diagnostic.count(buf)) do
        severity = math.min(severity, level)
      end
      local path = api.nvim_buf_get_name(buf)
      while path ~= "" and (lookup[path] or math.huge) > severity do
        lookup[path] = severity
        local parent = vim.fs.dirname(path)
        path = parent ~= path and parent or ""
      end
    end
  end
  return lookup
end

local function human_size(size)
  local unit = 1
  while size >= 1024 and unit < 6 do
    size, unit = size / 1024, unit + 1
  end
  return (("%.2f"):format(size):gsub("%.?0+$", "")) .. " " .. ({ "B", "KB", "MB", "GB", "TB", "PB" })[unit]
end

local function with_stat(node)
  if not node.mtime then
    local stat = uv.fs_stat(node.path)
    node.size, node.mtime = stat and stat.size, stat and stat.mtime.sec or 0
    node.birthtime = stat and stat.birthtime.sec or 0
  end
  return node
end

local function stat_columns(S, node, width)
  local out = {}
  local function column(label, size, value)
    if node.level == 0 then
      local sorted = S.sort and S.sort.label == label
      value = sorted and label:sub(1, size - 2) .. (S.sort.direction == 1 and " ▲" or " ▼") or label
    end
    value = fit(value, size)
    out[#out + 1] = { (" "):rep(size - width_of(value) + 2) .. value, node.level == 0 and "WeldMuted" or "WeldFaint" }
  end
  with_stat(node)
  column("Size", 12, node.type == "file" and node.size and human_size(node.size) or "-")
  if width >= 110 then
    column("Type", 10, node.ext or node.type)
  end
  if width >= 88 then
    column("Last Modified", 20, node.mtime > 0 and os.date(TIME_FORMAT, node.mtime) or "-")
  end
  return out
end

local function icon_component(S, node)
  if S.jump_keys and S.jump_keys[node.id] then
    return S.jump_keys[node.id] .. " ", "WeldAccent"
  elseif S.selected[node.id] then
    return "✓ ", "WeldAccent"
  elseif node.level == 0 then
    return node.search and "● " or "", "WeldAccent"
  end
  local icon, hl
  if node.type == "directory" then
    hl = "WeldAccent"
    icon = node.loaded and not node.has_children and "\u{f0256}" or node.expanded and "\u{e5fe}" or "\u{e5ff}"
  elseif node.type == "terminal" then
    icon, hl = "\u{f489}", "WeldMuted"
  else
    icon, hl = require("weld.icons").file(node.name)
  end
  return icon .. " ", node.filter and node.filter.hl or hl
end

local function root_label(S, node, room)
  if node.search then
    return node.search
  elseif node.type == "terminal" then
    return "terminals"
  end
  local before, after = "", ""
  if S.name == "git_status" then
    before = node.has_children and "changes in " or "no changes in "
  elseif S.name == "buffers" then
    before = "buffers in "
  elseif S.position == "current" and S.sort and S.sort.label == "Name" then
    after = S.sort.direction == 1 and "  ▲" or "  ▼"
  end
  return before .. fit(node.name, room - #before - width_of(after), true) .. after -- the end of a path says more
end

local function add_marks(right, marks)
  if #right > 0 and #marks > 0 then
    right[#right + 1] = { " " }
  end
  vim.list_extend(right, marks)
end

--- Chunks of a row, exactly `room` cells wide.
local function render_node(S, node, room)
  local level = math.max(node.level - 1, 0)
  local indent = (" "):rep(math.min(2 * level, math.max(room - 16, 0))) -- the name is worth more than its depth
  if node.type == "message" then
    local name = fit(node.name, room - #indent)
    return { { indent }, { name, "WeldFaint" }, { (" "):rep(room - #indent - width_of(name)) } }
  end

  local icon, icon_hl = icon_component(S, node)
  local name, hl = node.name, node.filter and node.filter.hl
  local right = {}
  if node.level == 0 then
    hl = not node.search and "WeldMuted" or nil
  elseif node.type ~= "terminal" then
    local loaded = node.type ~= "directory" and (node.bufnr or S.buffers[node.path])
    if loaded and api.nvim_buf_is_valid(loaded) and vim.bo[loaded].modified then
      add_marks(right, { { "+", "WeldTreeUnsaved" } })
    end
    local code = git_code(S, node.path)
    -- An open directory shows its changes in its children.
    if code and not (node.expanded and S.git.parents[node.path]) then
      local marks, name_hl = git_component(code)
      hl = name_hl or hl
      add_marks(right, marks)
    end
    local severity = S.diagnostics[node.path]
    if severity and (node.type ~= "directory" or severity == 1 and not node.expanded) then
      add_marks(right, { { "●", "WeldTree" .. ({ "Error", "Warn", "Info", "Hint" })[severity] } })
    end
  end
  if room >= 64 and node.type ~= "terminal" then
    vim.list_extend(right, stat_columns(S, node, room))
  end

  local marked = S.clipboard[node.id]
  local suffix = (marked and (marked.action == "cut" and " cut" or " copied") or "") .. (node.bufnr and " #" .. node.bufnr or "")
  if marked and marked.action == "cut" then
    hl = "WeldFaint"
  end
  name = name:gsub("%c", " ")

  local fixed, right_width = #indent + width_of(icon), 0
  for _, chunk in ipairs(right) do
    right_width = right_width + width_of(chunk[1])
  end
  local gap = right_width > 0 and 1 or 0
  S.wanted = math.max(S.wanted, fixed + width_of(name) + #suffix + gap + right_width)
  if node.level == 0 then
    name = root_label(S, node, room - fixed - gap - right_width)
  end
  if room - fixed - #suffix - gap - right_width < 4 then
    suffix = ""
  end
  name = fit(name, room - fixed - #suffix - gap - right_width)
  local free = room - fixed - width_of(name) - #suffix - right_width
  if free < 0 then -- not even the marks have a place
    name = fit(indent .. icon .. name, room)
    return { { name, hl }, { (" "):rep(room - width_of(name)) } }
  end
  local chunks = { { indent }, { icon, icon_hl }, { name, hl }, { suffix, "WeldFaint" }, { (" "):rep(free) } }
  return vim.list_extend(chunks, right)
end

---------------------------------------------------------------------------------------------------
-- Panel: painted behind the rows, its first row in the window bar and its last one below the last node. When there
-- are more nodes than rows, the last row of the window is the end of the panel and the nodes scroll between both.
---------------------------------------------------------------------------------------------------

--- Free columns at each side of the panel. A separator beside the tree is one already.
local function margins(S)
  if S.position == "float" then
    return 0, 0
  end
  return S.position == "right" and 0 or 1, S.position == "left" and 0 or 1
end

--- Keeps the last node off the end of the panel, and no free rows below it.
local function settle(S)
  local count, height = api.nvim_buf_line_count(S.buf), fn.winheight(S.win)
  api.nvim_win_call(S.win, function()
    local top, limit = fn.line("w0"), math.max(1, count + 2 - height)
    if top > limit or top == limit - 1 and fn.line(".") > count - math.max(vim.wo.scrolloff, 1) then
      fn.winrestview({ topline = limit })
    end
  end)
end

--- Put the cursor on a node, scrolling like neo-tree: as much context as the tree allows.
local function focus_line(S, line, padding)
  padding = padding or 0
  local count = api.nvim_buf_line_count(S.buf)
  line = math.max(1, math.min(line, count))
  pcall(api.nvim_win_set_cursor, S.win, { line, 0 })
  api.nvim_win_call(S.win, function()
    local height = fn.winheight(0) - 1 -- without the end of the panel
    local bottom = fn.line("w0") + height - padding
    if bottom <= line then
      vim.cmd("normal! " .. math.min(line + padding + 1, count) .. "zb")
    elseif bottom > count then
      vim.cmd("normal! " .. count .. "zb")
    elseif line < height / 2 then
      vim.cmd("normal! zz")
    end
    api.nvim_win_set_cursor(S.win, { line, 0 })
  end)
  settle(S)
end

local covers = {} ---@type table<integer, integer> window of a tree -> float

--- The separator at the left of the tree belongs to the code window: it is covered, so that window keeps its options.
--- Without a `position` the cover goes away.
local function cover_separator(win, position)
  local cover = covers[win]
  local wanted = position == "right" and api.nvim_win_is_valid(win) and api.nvim_win_get_position(win)[2] > 0
  if not wanted then
    covers[win] = nil
    if cover and api.nvim_win_is_valid(cover) then
      api.nvim_win_close(cover, true)
    end
    return
  end
  -- Row 0 is the one below the window bar.
  local config = { relative = "win", win = win, row = -1, col = -1, width = 1, height = api.nvim_win_get_height(win) }
  if cover and api.nvim_win_is_valid(cover) then
    return api.nvim_win_set_config(cover, config)
  end
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  covers[win] = api.nvim_open_win(buf, false, vim.tbl_extend("force", config, {
    style = "minimal",
    border = "none",
    focusable = false,
    noautocmd = true,
    zindex = 1,
  }))
  vim.wo[covers[win]].winhighlight = "NormalFloat:Normal"
end

local panels = {} ---@type table<integer, table> buffer -> state

local function draw_panel(S, width, marks)
  local left, right = margins(S)
  local frame = round.frame(math.max(width - left - right, 4))
  local top = (" "):rep(left)
  for _, chunk in ipairs(frame.top) do
    top = top .. "%#" .. chunk[2] .. "#" .. chunk[1]
  end
  if vim.wo[S.win].winbar ~= top then
    vim.wo[S.win][0].winbar = top
  end
  table.insert(frame.bottom, 1, { (" "):rep(left) })
  local filled = round.filled()
  S.panel = {
    marks = marks,
    left = left,
    bottom = vim.list_extend(vim.deepcopy(frame.bottom), { { (" "):rep(right) } }),
    side = not filled and frame.side or nil,
    edge = filled and "WeldPillEdge" or "WeldPillEdgeLoose",
  }
  panels[S.buf] = S
  api.nvim_buf_set_extmark(S.buf, NS, #marks - 1, 0, { id = 1, virt_lines = { frame.bottom } })
end

local painted ---@type table the panel being drawn, with the rows that are special in this window

-- Painted at redraw time and only on visible rows: a directory may hold tens of thousands.
api.nvim_set_decoration_provider(NS, {
  on_win = function(_, win, buf, top)
    local S = panels[buf]
    if not S then
      return false
    end
    painted = S.panel
    local cursor, height = api.nvim_win_get_cursor(win)[1] - 1, api.nvim_win_get_height(win) - 1
    painted.first, painted.last = cursor, cursor
    local focus = api.nvim_get_current_win()
    painted.calm = focus ~= win and not is_float(focus)
    if focus == win and api.nvim_get_mode().mode:find("^[vV\22]") then
      local other = fn.line("v") - 1
      painted.first, painted.last = math.min(cursor, other), math.max(cursor, other)
    end
    local last = top + height - 1
    painted.rim = height > 2 and last < #painted.marks and last ~= cursor and last or nil
    return true
  end,
  on_line = function(_, _, buf, row)
    local panel = painted
    local spans = panel.marks[row + 1]
    if not spans then
      return
    end
    local function mark(col, opts)
      opts.ephemeral = true
      api.nvim_buf_set_extmark(buf, NS, row, col, opts)
    end
    if row == panel.rim then
      return mark(0, { virt_text = panel.bottom, virt_text_pos = "overlay" })
    end
    local from, to = panel.left, spans.length
    if panel.side then
      mark(from, { virt_text = { panel.side }, virt_text_pos = "overlay" })
      mark(to - 1, { virt_text = { panel.side }, virt_text_pos = "overlay" })
    else
      mark(from, { end_col = to, hl_group = "WeldPanel", priority = 1 })
    end
    if row >= panel.first and row <= panel.last then
      local edge = panel.calm and "WeldTreeCalmEdge" or panel.edge
      mark(from + 1, { virt_text = { { round.LEFT, edge } }, virt_text_pos = "overlay" })
      mark(to - 2, { virt_text = { { round.RIGHT, edge } }, virt_text_pos = "overlay" })
      mark(from + 2, { end_col = to - 2, hl_group = panel.calm and "WeldTreeCalm" or "WeldTreePill", priority = 2 })
    end
    for i = 1, #spans, 3 do
      mark(spans[i], { end_col = spans[i + 1], hl_group = spans[i + 2], priority = 3 })
    end
  end,
})

local function draw(S)
  local width = api.nvim_win_get_width(S.win)
  local previous = not S.keep_line and S.nodes[api.nvim_win_get_cursor(S.win)[1]]
  S.keep_line = nil
  S.diagnostics = diagnostics_lookup()
  S.buffers = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) then
      S.buffers[api.nvim_buf_get_name(buf)] = buf
    end
  end
  S.nodes, S.lines, S.wanted = {}, {}, 0
  local flat = {}
  local function walk(node, level)
    node.level = level
    flat[#flat + 1] = node
    if node.expanded then
      for _, child in ipairs(node.children) do
        child.parent_node = node
        walk(child, level + 1)
      end
    end
  end
  for _, root in ipairs(build_tree(S)) do
    walk(root, 0)
  end

  local left, right = margins(S)
  local outside = left + right + 2 * PAD
  local before, after = (" "):rep(left + PAD), (" "):rep(PAD)
  local function layout()
    local text, marks = {}, {}
    for row, node in ipairs(flat) do
      local parts, spans, col = { before }, {}, #before
      for _, chunk in ipairs(render_node(S, node, math.max(width - outside, 1))) do
        local length = #chunk[1]
        if length > 0 then
          parts[#parts + 1] = chunk[1]
          if chunk[2] then
            local at = #spans
            spans[at + 1], spans[at + 2], spans[at + 3] = col, col + length, chunk[2]
          end
          col = col + length
        end
      end
      parts[#parts + 1] = after
      text[row], marks[row], spans.length = table.concat(parts), spans, col + PAD
      S.nodes[row], S.lines[node.id] = node, row
    end
    return text, marks
  end
  local text, marks = layout()
  if S.auto_width then
    local wanted = math.max(S.width, math.min(S.wanted + outside, vim.o.columns - 10))
    if wanted ~= width then
      width = wanted
      api.nvim_win_set_width(S.win, width)
      text, marks = layout()
    end
  end
  if S.position == "float" then
    api.nvim_win_set_height(S.win, math.max(3, math.min(#text + 2, math.floor(vim.o.lines * 0.8))))
  end

  local view = api.nvim_win_call(S.win, fn.winsaveview)
  vim.bo[S.buf].modifiable = true
  api.nvim_buf_set_lines(S.buf, 0, -1, false, text)
  vim.bo[S.buf].modifiable = false
  S.drawn_width = width
  draw_panel(S, width, marks)
  cover_separator(S.win, S.position)

  if S.saved_view then
    view, previous, S.saved_view = S.saved_view, nil, nil
  end
  local focus = S.focus and S.lines[S.focus]
  if previous and S.lines[previous.id] then
    view.lnum = S.lines[previous.id]
  end
  view.lnum, view.col = math.min(view.lnum, #text), 0
  api.nvim_win_call(S.win, function()
    fn.winrestview(view)
  end)
  if focus then
    focus_line(S, focus)
  else
    settle(S)
  end
  S.focus = nil
end

function render(S)
  if not is_visible(S) or not S.path then
    return
  end
  local ok, err = xpcall(draw, debug.traceback, S)
  if not ok then
    notify("explorer: " .. err, "ERROR")
  end
end

local function render_all(source)
  for _, S in ipairs(visible_states(source)) do
    render(S)
  end
end

---------------------------------------------------------------------------------------------------
-- Data: directory scans, git status, watchers
---------------------------------------------------------------------------------------------------

local function stop_watchers(S)
  for path, handle in pairs(S.watchers) do
    handle:stop()
    handle:close()
    S.watchers[path] = nil
  end
end

local function update_git(S)
  if not S.path then
    return
  end
  if S.name ~= "filesystem" then
    S.seen = {} -- these trees open completely whenever they are loaded
  end
  S.git_seq = (S.git_seq or 0) + 1
  local seq, path = S.git_seq, S.path
  bridge.submit_git_status_tree(path, S.name == "git_status", S.git_base[vim.fs.root(path, ".git")], function(ev)
    if seq ~= S.git_seq or not ev.ok then
      return
    end
    S.git = ev
    if S.name == "git_status" and ev.root and ev.root ~= S.path then
      S.path = ev.root
    end
    M._watch(S)
    render(S)
  end)
end

local function on_fs_event(S)
  debounce("fs" .. S.key, 100, function()
    if is_visible(S) then
      refresh(S)
    end
  end)
end

--- Watch the root, every expanded directory and the git directory of a visible tree.
function M._watch(S)
  local wanted = {}
  if is_visible(S) then
    if S.name == "filesystem" then
      for path in pairs(S.dirs) do
        if path == S.path or S.expanded[path] and is_sub(S.path, path) then
          wanted[path] = function()
            on_fs_event(S)
          end
        end
      end
    end
    if S.git and S.git.git_dir then
      wanted[S.git.git_dir] = function(_, name)
        if not name or not name:find("%.lock$") then
          debounce("git" .. S.key, 100, function()
            if is_visible(S) then
              update_git(S)
            end
          end)
        end
      end
    end
  end
  for path, handle in pairs(S.watchers) do
    if not wanted[path] then
      handle:stop()
      handle:close()
      S.watchers[path] = nil
    end
  end
  for path, callback in pairs(wanted) do
    if not S.watchers[path] then
      local handle = assert(uv.new_fs_event())
      if handle:start(path, {}, callback) then
        S.watchers[path] = handle
      else
        handle:close()
      end
    end
  end
end

--- Scan directories in the worker pool and store the result. `done` runs on the main loop.
local function scan(S, dirs, done)
  S.seq = S.seq + 1
  local seq = S.seq
  for _, dir in ipairs(dirs) do
    S.dir_seq[dir] = seq
  end
  bridge.submit_scan_dirs(dirs, function(ev)
    if not ev.ok then
      return notify(ev.error, "ERROR")
    end
    for _, dir in ipairs(ev.dirs) do
      if S.dir_seq[dir.path] == seq then
        S.dirs[dir.path] = dir.entries
        if dir.error then
          S.expanded[dir.path] = nil
        end
      end
    end
    done()
  end)
end

local function run_search(S, done)
  local search = S.search
  S.search_seq = (S.search_seq or 0) + 1
  local seq = S.search_seq
  if search.job then
    bridge.cancel(search.job)
  end
  search.job = bridge.submit_tree_find({
    root = S.path,
    term = search.term,
    dirs_only = search.dirs_only,
    fuzzy = search.fuzzy,
    show_all = S.show_hidden,
    limit = 50,
  }, function(ev)
    if seq ~= S.search_seq or S.search ~= search then
      return
    end
    search.job = nil
    if not ev.ok then
      return notify(ev.error, "WARN")
    end
    search.found, search.scores = {}, search.fuzzy and {} or nil
    S.seen, S.expanded = {}, {}
    for i, item in ipairs(ev.found) do
      search.found[i] = {
        id = item.path,
        name = vim.fs.basename(item.path),
        path = item.path,
        ext = extension(item.path),
        type = item.is_dir and "directory" or "file",
      }
      local path = item.path
      while search.scores and #path > #S.path and (search.scores[path] or -1) < item.score do
        search.scores[path] = item.score
        path = vim.fs.dirname(path)
      end
    end
    render(S)
    if done then
      done()
    end
  end)
end

--- Reload everything a tree shows. `opts.reveal` expands down to a path and focuses it.
function refresh(S, opts)
  opts = opts or {}
  local finished = false
  local function done()
    finished = true
    M._watch(S)
    render(S)
    if opts.done then
      opts.done()
    end
  end
  if opts.reveal then
    S.reveal, S.focus = opts.reveal, opts.reveal
  end
  update_git(S)
  if S.search and S.search.term then
    run_search(S, opts.done)
    return
  elseif S.name ~= "filesystem" then
    return done()
  end
  while not uv.fs_stat(S.path) and S.path ~= "/" do
    S.path = vim.fs.dirname(S.path)
  end
  if opts.reveal and is_sub(S.path, opts.reveal) then
    local dir = vim.fs.dirname(opts.reveal)
    while #dir > #S.path do
      S.expanded[dir] = true
      dir = vim.fs.dirname(dir)
    end
  end
  local dirs = { S.path }
  for path in pairs(S.expanded) do
    if path ~= S.path and is_sub(S.path, path) then
      dirs[#dirs + 1] = path
    end
  end
  scan(S, dirs, done)
  -- Keys typed right after a command must land on the updated tree; slow disks finish in the background.
  if opts.wait then
    vim.wait(150, function()
      return finished
    end, 2)
  end
end

local function refresh_all(source)
  for _, S in ipairs(visible_states(source)) do
    refresh(S)
  end
end

---------------------------------------------------------------------------------------------------
-- Windows
---------------------------------------------------------------------------------------------------

local WINHL = "CursorLine:WeldTreeNone,Visual:WeldTreeNone"
for _, name in ipairs({ "NormalNC", "NormalFloat", "WinBar", "WinBarNC", "StatusLine", "StatusLineNC", "EndOfBuffer", "WinSeparator" }) do
  WINHL = WINHL .. "," .. name .. ":Normal"
end
-- The tree brings no line of its own, whatever is around it.
local BLANKS = "eob: ,stl: ,stlnc: ,vert: ,horiz: ,horizup: ,horizdown: ,vertleft: ,vertright: ,verthoriz: "

local function set_window_options(win)
  for name, value in pairs({
    cursorline = true, -- unseen: it makes Neovim draw the rows the cursor leaves and enters
    cursorlineopt = "line",
    wrap = false,
    list = false,
    spell = false,
    number = false,
    relativenumber = false,
    colorcolumn = "",
    signcolumn = "no",
    statuscolumn = "",
    foldenable = false,
    winhighlight = WINHL,
    fillchars = BLANKS,
    statusline = " ",
    scrolloff = math.max(vim.o.scrolloff, 1), -- the last row is the end of the panel
  }) do
    vim.wo[win][0][name] = value
  end
end

local function prior_window(skip_fixed)
  local wins = prior_windows[api.nvim_get_current_tabpage()] or {}
  for i = #wins, 1, -1 do
    local win = wins[i]
    if api.nvim_win_is_valid(win) and not (skip_fixed and vim.wo[win].winfixbuf) then
      local buf = api.nvim_win_get_buf(win)
      if not KEEP_WINDOWS[vim.bo[buf].filetype] and not KEEP_WINDOWS[vim.bo[buf].buftype] then
        return win
      end
    end
  end
end

--- Window a file opens in: the last used one, else any regular one, else nil (caller splits).
local function target_window(skip_fixed)
  local prior = prior_window(skip_fixed)
  if prior then
    return prior
  end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local buf = api.nvim_win_get_buf(win)
    if
      not is_float(win)
      and not KEEP_WINDOWS[vim.bo[buf].filetype]
      and not KEEP_WINDOWS[vim.bo[buf].buftype]
      and not (skip_fixed and vim.wo[win].winfixbuf)
    then
      return win
    end
  end
end

local preview = {}

local function hide_preview()
  local p = preview
  preview = {}
  if not p.win or not api.nvim_win_is_valid(p.win) then
    return
  end
  local ignore = vim.o.eventignore
  vim.opt.eventignore:append("BufEnter")
  if api.nvim_buf_is_valid(p.original) then
    api.nvim_win_set_buf(p.win, p.original)
    vim.bo[p.original].bufhidden = p.bufhidden
    api.nvim_win_call(p.win, function()
      fn.winrestview(p.view)
    end)
  end
  vim.wo[p.win].foldenable = p.foldenable
  vim.o.eventignore = ignore
end

local function show_preview(S)
  local node = node_at(S)
  if not node or node.type ~= "file" and node.type ~= "terminal" then
    return
  end
  if not preview.win or not api.nvim_win_is_valid(preview.win) then
    local win = target_window()
    if not win then
      return notify("Could not find appropriate window for preview", "WARN")
    end
    local original = api.nvim_win_get_buf(win)
    preview = {
      state = S,
      win = win,
      original = original,
      bufhidden = vim.bo[original].bufhidden,
      foldenable = vim.wo[win].foldenable,
      view = api.nvim_win_call(win, fn.winsaveview),
    }
    vim.bo[original].bufhidden = "hide"
    vim.wo[win].foldenable = false
  end
  local buf = node.bufnr or fn.bufadd(node.path)
  if api.nvim_win_get_buf(preview.win) ~= buf then
    local ignore = vim.o.eventignore
    vim.opt.eventignore:append("BufEnter")
    local ok, err = pcall(api.nvim_win_set_buf, preview.win, buf)
    vim.o.eventignore = ignore
    if not ok then
      notify(err, "ERROR")
    end
  end
end

local function dispose(S)
  stop_watchers(S)
  states[S.key] = nil
  if S.buf and api.nvim_buf_is_valid(S.buf) then
    pcall(api.nvim_buf_delete, S.buf, { force = true })
  end
end

local function close(S, keep_focus)
  local visible = is_visible(S)
  if visible then
    if preview.state == S then
      hide_preview()
    end
    S.saved_view = api.nvim_win_call(S.win, fn.winsaveview)
    if S.position == "current" then
      local alt = fn.bufnr("#")
      api.nvim_win_set_buf(S.win, alt > 0 and alt ~= S.buf and alt or api.nvim_create_buf(true, false))
    else
      if not keep_focus and api.nvim_get_current_win() == S.win then
        local prior = prior_window()
        if prior then
          api.nvim_set_current_win(prior)
        end
      end
      cover_separator(S.win)
      -- The last window of the editor cannot be closed.
      if not pcall(api.nvim_win_close, S.win, true) then
        return true
      end
    end
  end
  S.win = nil
  stop_watchers(S)
  if S.buf and api.nvim_buf_is_valid(S.buf) then
    pcall(api.nvim_buf_delete, S.buf, { force = true })
  end
  S.buf = nil
  return visible
end

local function show(S, enter)
  if is_visible(S) then
    if enter then
      api.nvim_set_current_win(S.win)
    end
    return
  end
  if not S.buf or not api.nvim_buf_is_valid(S.buf) then
    S.buf = api.nvim_create_buf(false, true)
    api.nvim_buf_set_name(S.buf, ("neo-tree %s [%s]"):format(S.name, S.key))
    vim.bo[S.buf].filetype = FT
    vim.bo[S.buf].modifiable = false
    vim.bo[S.buf].undolevels = -1
    vim.b[S.buf].weld_explorer_key = S.key
    M._map(S)
  end
  if not highlights_ready then
    setup_highlights()
  end
  if S.position == "current" then
    S.win = S.target_win
    api.nvim_win_set_buf(S.win, S.buf)
  else
    -- All sources share one window per side.
    for _, other in ipairs(visible_states()) do
      if other ~= S and other.tab == S.tab and other.position == S.position then
        S.win = other.win
        if S.position == "float" then
          close(other)
          S.win = nil
        else
          other.saved_view = api.nvim_win_call(other.win, fn.winsaveview)
          stop_watchers(other)
          api.nvim_win_set_buf(other.win, S.buf)
        end
      end
    end
    if not is_visible(S) then
      local vertical = S.position == "left" or S.position == "right"
      if S.position == "float" then
        local width, height = math.floor(vim.o.columns * 0.5), math.floor(vim.o.lines * 0.8)
        S.win = api.nvim_open_win(S.buf, true, {
          relative = "editor",
          width = width,
          height = height,
          row = math.floor((vim.o.lines - height) / 2) - 1,
          col = math.floor((vim.o.columns - width) / 2) - 1,
          border = "none",
          zindex = 40,
        })
      else
        S.win = api.nvim_open_win(S.buf, enter, {
          win = -1,
          split = ({ top = "above", bottom = "below" })[S.position] or S.position,
          width = vertical and S.width or nil,
          height = not vertical and HEIGHT or nil,
        })
        vim.wo[S.win].winfixwidth = vertical
        vim.wo[S.win].winfixheight = not vertical
      end
    end
  end
  set_window_options(S.win)
  if enter then
    api.nvim_set_current_win(S.win)
  end
  S.nodes = {}
end

--- Open a file from the tree. `cmd` is edit, split, vsplit or tabnew.
local function open_path(S, path, cmd, bufnr)
  local buf = bufnr or fn.bufadd(path)
  local ok, err
  local function run()
    local buffer_cmd = ({ edit = "buffer", split = "sbuffer", vsplit = "vertical sbuffer", tabnew = "tab sbuffer" })[cmd]
    return pcall(vim.cmd, buffer_cmd .. " " .. buf)
  end
  local function beside_tree()
    local tree = api.nvim_get_current_win()
    local width = api.nvim_win_get_width(tree)
    local split = ({ right = "leftabove vertical", top = "rightbelow", bottom = "leftabove" })[S.position]
    vim.wo[tree].winfixwidth = false
    ok, err = pcall(vim.cmd, (split or "rightbelow vertical") .. " sbuffer " .. buf)
    vim.wo[tree].winfixwidth = true
    if S.position == "left" or S.position == "right" or not S.position then
      api.nvim_win_set_width(tree, width >= vim.o.columns - 1 and S.width or width)
    else
      api.nvim_win_set_height(tree, HEIGHT)
    end
  end
  if S.position == "current" then
    ok, err = run()
  else
    local win = target_window()
    if win and cmd == "edit" and vim.wo[win].winfixbuf then
      win = target_window(true)
    end
    if win then
      if S.position == "float" then
        close(S)
      end
      api.nvim_set_current_win(win)
      ok, err = run()
    else
      beside_tree()
    end
  end
  if ok or tostring(err):find("E325") then
    vim.bo.buflisted = true
  else
    notify("Error opening file: " .. tostring(err), "ERROR")
  end
end

---------------------------------------------------------------------------------------------------
-- File operations
---------------------------------------------------------------------------------------------------

--- Apply LSP workspace edits for a finished rename (LazyVim runs Snacks.rename.on_rename_file).
local function lsp_renamed(from, to)
  local params = { files = { { oldUri = vim.uri_from_fname(from), newUri = vim.uri_from_fname(to) } } }
  for _, client in ipairs(vim.lsp.get_clients()) do
    if client:supports_method("workspace/willRenameFiles") then
      local resp = client:request_sync("workspace/willRenameFiles", params, 1000, 0)
      if resp and resp.result then
        vim.lsp.util.apply_workspace_edit(resp.result, client.offset_encoding)
      end
    end
  end
  for _, client in ipairs(vim.lsp.get_clients()) do
    if client:supports_method("workspace/didRenameFiles") then
      client:notify("workspace/didRenameFiles", params)
    end
  end
end

--- Point buffers of a moved file or directory at the new path, keeping views and unsaved text.
local function rename_buffers(from, to)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local name = api.nvim_buf_get_name(buf)
    if api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" and name ~= "" and is_sub(from, name) then
      local new = fn.bufadd(to .. name:sub(#from + 1))
      fn.bufload(new)
      vim.bo[new].buflisted = true
      if vim.bo[buf].modified then
        api.nvim_buf_set_lines(new, 0, -1, false, api.nvim_buf_get_lines(buf, 0, -1, false))
        confirm(name .. " has been modified. Save under new name? (y/n) ", function(yes)
          if yes then
            api.nvim_buf_call(new, function()
              vim.cmd("silent! write!")
            end)
          else
            notify("Skipping force save. You'll need to save it with `:w!` when you are ready.", "WARN")
          end
        end)
      end
      for _, win in ipairs(fn.win_findbuf(buf)) do
        local view = api.nvim_win_call(win, fn.winsaveview)
        api.nvim_win_set_buf(win, new)
        api.nvim_win_call(win, function()
          fn.winrestview(view)
        end)
      end
      api.nvim_buf_delete(buf, { force = true })
    end
  end
end

--- Drop buffers of a deleted path. Unsaved buffers below a deleted directory are kept.
local function clear_buffers(path)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    local name = api.nvim_buf_get_name(buf)
    if name ~= "" and vim.bo[buf].buftype == "" and is_sub(path, name) and (name == path or not vim.bo[buf].modified) then
      require("weld.bufs").delete({ buf = buf, force = true })
    end
  end
end

-- Ask again until the destination is free (or only changes the case of the same file).
local function unused_name(source, destination, base, callback, message)
  local stat, own = uv.fs_lstat(destination), uv.fs_lstat(source)
  local same_file = stat and own and stat.ino == own.ino and stat.dev == own.dev and source ~= destination
  if not stat or same_file then
    return callback(destination)
  end
  local name = destination:sub(base == "/" and 2 or #base + 2)
  input(message or name .. " already exists. Please enter a new name: ", escape_name(name), function(text)
    if text ~= "" then
      unused_name(source, normalize(join(base, unescape_name(text))), base, callback)
    end
  end, { completion = base })
end

local function rename_path(from, to, callback)
  fn.mkdir(vim.fs.dirname(to), "p")
  local ok, err = uv.fs_rename(from, to)
  if not ok and err and err:find("^EXDEV") then
    bridge.submit_copy_path(from, to, function(copied)
      if not copied.ok then
        return notify(copied.error, "ERROR")
      end
      bridge.submit_remove_path(from, function(removed)
        if not removed.ok then
          notify(removed.error, "ERROR")
        end
        callback()
      end)
    end)
  elseif ok then
    callback()
  else
    notify(("Could not move %s to %s: %s"):format(from, to, err), "ERROR")
  end
end

local function move_path(source, destination, base, callback)
  unused_name(source, destination or source, base, function(dest)
    if vim.fs.dirname(dest) == source then
      return notify("Cannot move " .. source .. " to itself", "WARN")
    elseif source ~= dest and is_sub(source, dest) then
      return notify("Cannot move " .. source .. " to its own descendant " .. dest, "WARN")
    end
    rename_path(source, dest, function()
      rename_buffers(source, dest)
      lsp_renamed(source, dest)
      callback(dest)
    end)
  end, ('Move "%s" to:'):format(vim.fs.basename(source)))
end

local function copy_path(source, destination, base, callback)
  unused_name(source, destination or source, base, function(dest)
    if vim.fs.dirname(dest) == source then
      return notify("Cannot copy " .. source .. " to itself", "WARN")
    elseif is_sub(source, dest) then
      return notify("Cannot copy " .. source .. " to its own descendant " .. dest, "WARN")
    end
    bridge.submit_copy_path(source, dest, function(ev)
      if not ev.ok then
        return notify("Could not copy the file(s): " .. ev.error, "ERROR")
      end
      callback(dest)
    end)
  end, ('Copy "%s" to:'):format(vim.fs.basename(source)))
end

local function delete_paths(S, paths)
  local message = #paths == 1 and ("Are you sure you want to delete '%s'?"):format(vim.fs.basename(paths[1]))
    or ("Are you sure you want to delete %d items?"):format(#paths)
  confirm(message, function(yes)
    if not yes then
      return
    end
    local pending = #paths
    for _, path in ipairs(paths) do
      bridge.submit_remove_path(path, function(ev)
        pending = pending - 1
        if ev.ok then
          clear_buffers(path)
          S.selected[path] = nil
          if #paths == 1 then
            notify("Deleted " .. path)
          end
        elseif uv.fs_lstat(path) then
          notify("Could not delete: " .. ev.error, "ERROR")
        end
        if pending == 0 then
          refresh(S)
        end
      end)
    end
  end)
end

local function gio(args)
  local ok, job = pcall(vim.system, vim.list_extend({ "gio", "trash" }, args), { text = true })
  local result = ok and job:wait() or { code = 1, stderr = job }
  return result.code == 0, result.code == 0 and result.stdout or result.stderr
end

local function trash_list()
  local out, ok, text = {}, gio({ "--list" })
  for uri, path in (ok and text or ""):gmatch("([^\t\n]+)\t([^\n]+)") do
    out[uri] = path
  end
  return out
end

local function trash_paths(S, paths)
  local name = vim.fs.basename(paths[1]) .. (fn.isdirectory(paths[1]) == 1 and "/" or "")
  local message = #paths == 1 and ("Are you sure you want to trash '%s'?"):format(name)
    or ("Are you sure you want to trash %d items?"):format(#paths)
  confirm(message, function(yes)
    if not yes then
      return
    end
    local before = trash_list()
    local ok, err = gio(vim.list_extend({ "--" }, paths))
    if not ok then
      notify("Could not trash: " .. vim.trim(err), "ERROR")
    end
    local restore = { "--restore" }
    for uri in pairs(trash_list()) do
      if not before[uri] then
        restore[#restore + 1] = uri
      end
    end
    if #restore > 1 then
      table.insert(S.undo, function()
        local restored, message_ = gio(restore)
        if not restored then
          notify("Could not restore: " .. vim.trim(message_), "ERROR")
        end
        refresh(S)
      end)
    end
    for _, path in ipairs(paths) do
      if not uv.fs_lstat(path) then
        clear_buffers(path)
        S.selected[path] = nil
      end
    end
    refresh(S)
  end)
end

---------------------------------------------------------------------------------------------------
-- Filter popup
---------------------------------------------------------------------------------------------------

local function reset_search(S, open_current)
  local node = open_current and node_at(S)
  if S.search then
    if S.search.job then
      bridge.cancel(S.search.job)
    end
    S.expanded, S.seen = S.search.expanded, S.search.seen
  end
  S.search = nil
  if not node then
    S.keep_line = true
    return refresh(S, { wait = true })
  end
  if node.type == "directory" then
    S.expanded[node.path], S.explicit[node.path] = true, true
    refresh(S, { reveal = node.path, wait = true })
  else
    refresh(S, { reveal = node.path, wait = true })
    if node.type == "file" then
      open_path(S, node.path, "edit")
    end
  end
end

--- Turns the root row, at the top of the panel, into a field.
local function open_field(S)
  return function(_, _, _, opts)
    local left, right = margins(S)
    local buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].filetype = "weld_explorer_popup"
    local win = api.nvim_open_win(buf, true, {
      relative = "win",
      win = S.win,
      row = 0,
      col = left + PAD,
      width = math.max(api.nvim_win_get_width(S.win) - left - right - 2 * PAD, 1),
      height = 1,
      style = "minimal",
      border = "none",
      zindex = 50,
    })
    vim.wo[win].winhighlight = "NormalFloat:" .. (round.filled() and "WeldPanel" or "Normal")
    local function close()
      if api.nvim_win_is_valid(win) then
        api.nvim_win_close(win, true)
        opts.on_close()
      end
    end
    api.nvim_create_autocmd("BufLeave", { buffer = buf, once = true, callback = vim.schedule_wrap(close) })
    return buf, win, close
  end
end

local function show_filter(S, title, mode)
  local padding = S.position == "float" and 0 or 3
  S.search = S.search or { expanded = S.expanded, seen = S.seen }
  local search = S.search
  local keep = mode.on_submit == true
  local submitted = false
  local buf, _, dismiss
  local function move(direction)
    return function()
      focus_line(S, api.nvim_win_get_cursor(S.win)[1] + direction, padding)
    end
  end
  local function update(text)
    search.term, search.dirs_only, search.fuzzy = text, mode.dirs_only, mode.fuzzy
    S.keep_line = true
    run_search(S, not mode.on_submit and function()
      for line, node in ipairs(S.nodes) do
        if node.type == "file" and not mode.dirs_only then
          return focus_line(S, line, padding)
        end
      end
    end or nil)
  end
  buf, _, dismiss = input(title, search.term or "", function(text)
    submitted = true
    if text == "" then
      reset_search(S)
    elseif keep then
      update(text)
    else
      reset_search(S, true)
    end
  end, {
    open = open_field(S),
    prompt = { { "● ", "WeldAccent" } },
    on_close = function()
      vim.schedule(function()
        if not submitted and not keep and S.search == search then
          reset_search(S)
        elseif not submitted and S.search == search and not search.term then
          S.search = nil
        end
      end)
    end,
  })
  local function placeholder()
    local text = api.nvim_buf_get_lines(buf, 0, 1, false)[1] == "" and title or ""
    api.nvim_buf_set_extmark(buf, NS, 0, 0, { id = 1, virt_text = { { text, "WeldFaint" } }, virt_text_pos = "overlay" })
  end
  placeholder()
  api.nvim_create_autocmd({ "TextChangedI", "TextChanged", "TextChangedP" }, { buffer = buf, callback = placeholder })
  if mode.on_submit then
    return
  end
  local last = search.term or ""
  api.nvim_create_autocmd({ "TextChangedI", "TextChanged", "TextChangedP" }, {
    buffer = buf,
    callback = function()
      local text = api.nvim_get_current_line()
      if text == last then
        return
      end
      last = text
      debounce("filter" .. S.key, ({ [0] = 0, 500, 400, 200 })[#text] or 100, function()
        if S.search ~= search or submitted then
          return
        elseif text == "" then
          search.term, search.found, search.scores = nil, nil, nil
          S.expanded, S.seen = search.expanded, search.seen
          refresh(S)
        else
          update(text)
        end
      end)
    end,
  })
  local function map(modes, lhs, rhs)
    vim.keymap.set(modes, lhs, rhs, { buffer = buf, nowait = true })
  end
  for _, lhs in ipairs({ "<down>", "<C-n>" }) do
    map("i", lhs, move(1))
  end
  for _, lhs in ipairs({ "<up>", "<C-p>" }) do
    map("i", lhs, move(-1))
  end
  map("n", "j", move(1))
  map("n", "k", move(-1))
  map({ "i", "n" }, "<S-CR>", function()
    notify("Persisting the search filter")
    keep = true
    dismiss()
  end)
  map({ "i", "n" }, "<C-CR>", function()
    notify("Clearing the search filter")
    dismiss()
  end)
end

---------------------------------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------------------------------

local function toggle_node(S, node)
  if S.expanded[node.id] and node.expanded then
    S.expanded[node.id], S.explicit[node.id] = nil, false
    return render(S)
  end
  S.expanded[node.id], S.explicit[node.id] = true, true
  if S.name ~= "filesystem" or S.search and S.search.found then
    return render(S)
  end
  local finished = false
  scan(S, { node.path }, function()
    finished = true
    M._watch(S)
    render(S)
  end)
  vim.wait(150, function()
    return finished
  end, 2)
end

local function opener(cmd)
  return function(S, node)
    if node.type == "message" then
      return
    elseif node.has_children or node.type == "directory" then
      return toggle_node(S, node)
    end
    hide_preview()
    open_path(S, node.path, cmd, node.bufnr)
  end
end

--- Directory new files go to: the node itself, else its parent.
local function folder_of(node)
  while node.type ~= "directory" and node.parent_node do
    node = node.parent_node
  end
  return node.path
end

local function reveal(S, path)
  if is_visible(S) then
    refresh(S, { reveal = path })
  end
end

local function create(S, node, directory)
  local base = folder_of(node)
  local title = directory and "New directory:" or 'New file (or directory, ending in "/"):'
  input(title, "", function(text)
    for _, name in ipairs(text ~= "" and brace_expand(text) or {}) do
      name = unescape_name(name)
      local path = normalize(join(base, name))
      if name == "" then
        return
      elseif uv.fs_lstat(path) then
        return notify((directory and "Directory" or "File") .. " already exists", "WARN")
      end
      local made, err = pcall(fn.mkdir, (directory or name:sub(-1) == "/") and path or vim.fs.dirname(path), "p")
      if made and not directory and name:sub(-1) ~= "/" then
        local file
        file, err = uv.fs_open(path, "wx", 420)
        made = file ~= nil
        if file then
          uv.fs_close(file)
        end
      end
      if not made then
        return notify("Could not create " .. path .. ": " .. tostring(err), "ERROR")
      end
      reveal(S, path)
    end
  end, { completion = base })
end

local function mark(S, nodes, action)
  for _, node in ipairs(nodes) do
    if node.type ~= "message" then
      local existing = S.clipboard[node.id]
      if existing and existing.action == action then
        S.clipboard[node.id] = nil
      else
        S.clipboard[node.id] = { action = action, path = node.path, name = node.name }
        notify(("%s %s to clipboard"):format(clipboard_actions[action], node.name))
      end
    end
  end
  render(S)
end

local function rename(S, node, basename_only)
  if node.type == "message" then
    return
  end
  local dir, name = vim.fs.dirname(node.path), vim.fs.basename(node.path)
  local ext = basename_only and node.type ~= "directory" and extension(name)
  local suffix = ext and "." .. ext or ""
  local shown = name:sub(1, #name - #suffix)
  local title = basename_only and ('Enter new base name for "%s":'):format(name) or ('Enter new name for "%s":'):format(name)
  input(title, escape_name(shown), function(text)
    if text == "" then
      return notify("Operation canceled")
    end
    local dest = normalize(join(dir, unescape_name(text) .. suffix))
    local stat, own = uv.fs_lstat(dest), uv.fs_lstat(node.path)
    if dest == node.path then
      return
    elseif stat and not (own and stat.ino == own.ino and stat.dev == own.dev) then
      return notify(dest .. " already exists, canceling", "WARN")
    end
    rename_path(node.path, dest, function()
      rename_buffers(node.path, dest)
      lsp_renamed(node.path, dest)
      if S.expanded[node.path] then
        S.expanded[node.path], S.expanded[dest] = nil, true
      end
      refresh(S)
      notify("Renamed " .. text .. " successfully")
    end)
  end)
end

-- Files and directories below the root; the root itself is refused with neo-tree's message.
local function removable(nodes, verb)
  local paths, seen = {}, {}
  for _, node in ipairs(nodes) do
    if node.level == 0 then
      notify(
        ("Will not %s root node %s, please back out of the current directory if you want to %s the root node."):format(verb, node.path, verb),
        "ERROR"
      )
      return {}
    elseif node.type ~= "message" and node.type ~= "terminal" and not seen[node.path] then
      seen[node.path] = true
      paths[#paths + 1] = node.path
    end
  end
  if #paths == 0 then
    notify(("The `%s` command can only be used on files and directories"):format(verb), "WARN")
  end
  return paths
end

local function set_root(S, path)
  if S.search then
    S.expanded, S.seen, S.search = S.search.expanded, S.search.seen, nil
  end
  S.path = path
  if S.name == "buffers" then
    vim.cmd.tcd(fn.fnameescape(path))
  end
end

local function step_source(step)
  return function(S)
    for i, name in ipairs(SOURCES) do
      if name == S.name then
        M.execute({ source = SOURCES[(i - 1 + step) % #SOURCES + 1], position = S.position, action = "focus" })
        return
      end
    end
  end
end

local function order_by(label, field)
  return function(S)
    local direction = S.sort and S.sort.label == label and -S.sort.direction or -1
    if not S.sort and label == "Name" then
      direction = 1
    end
    S.sort = { label = label, direction = direction, field = field(S) }
    S.keep_line = true
    refresh(S)
  end
end

local function stat_field(name)
  return function()
    return function(node)
      return with_stat(node)[name] or 0
    end
  end
end

local function run_git(S, args, callback)
  vim.system(vim.list_extend({ "git", "-C", S.path }, args), { text = true }, vim.schedule_wrap(function(result)
    local lines = vim.split(vim.trim((result.stdout or "") .. (result.stderr or "")), "\n")
    if callback then
      callback(result.code == 0, lines)
    elseif result.code ~= 0 then
      notify(table.concat(lines, "\n"), "ERROR")
    end
    refresh_all()
  end))
end

local function git_on_file(...)
  local args = { ... }
  return function(S, node)
    if node.type ~= "message" then
      run_git(S, vim.list_extend(vim.deepcopy(args), { "--", node.path }))
    end
  end
end

local function git_commit(push)
  return function(S)
    input("Commit message: ", "", function(message)
      if message == "" then
        return
      end
      run_git(S, { "commit", "-m", message }, function(ok, lines)
        if not ok then
          return alert("ERROR: git commit", lines)
        elseif not push then
          return alert("git commit", lines)
        end
        run_git(S, { "push" }, function(_, pushed)
          alert("git commit && git push", vim.list_extend(vim.list_extend(lines, { "" }), pushed))
        end)
      end)
    end, { width = 60 })
  end
end

local function git_confirmed(message, args, title)
  return function(S)
    confirm(message, function(yes)
      if yes then
        run_git(S, args, function(ok, lines)
          alert((ok and "" or "ERROR: ") .. title, lines)
        end)
      end
    end)
  end
end

local function next_modified(step)
  return function(S, node)
    if not S.git or not S.git.root then
      return
    end
    local paths = { node.path }
    for path, status in pairs(S.git.entries) do
      if status ~= "!" and status ~= "?" and path ~= node.path and is_sub(S.path, path) and fn.isdirectory(path) == 0 and uv.fs_stat(path) then
        paths[#paths + 1] = path
      end
    end
    -- Same order as on screen: directories before files at every level.
    local function key(path)
      return (path:gsub("([^/]*)/", "\1%1/"):gsub("([^/]*)$", "\2%1"))
    end
    local current = node.type == "directory" and key(node.path .. "/") or key(node.path)
    table.sort(paths, function(a, b)
      return (a == node.path and current or key(a)) < (b == node.path and current or key(b))
    end)
    if #paths == 1 then
      return
    end
    for i, path in ipairs(paths) do
      if path == node.path then
        local target = paths[(i - 1 + step) % #paths + 1]
        return S.lines[target] and focus_line(S, S.lines[target]) or reveal(S, target)
      end
    end
  end
end

-- Label every visible node with a short key starting with the first letter of its name.
local function jump_labels(nodes)
  local labels, counts, out = "jfkdlsahgnuvrbytmiceoxwpqz", {}, {}
  for _, node in ipairs(nodes) do
    local first = (node.name:match("%a") or "j"):lower()
    counts[first] = (counts[first] or 0) + 1
    local alphabet = first .. labels:gsub(first, "")
    local base, length, previous, sum = #alphabet, 1, 0, #alphabet
    while sum < counts[first] do
      length, previous = length + 1, sum
      sum = sum + base ^ length
    end
    local rest, key = counts[first] - previous - 1, first
    for place = length - 1, 0, -1 do
      local digit = math.floor(rest / base ^ place)
      key = key .. alphabet:sub(digit + 1, digit + 1)
      rest = rest % base ^ place
    end
    out[node.id] = key
  end
  return out
end

local function quick_jump(S)
  local keys, typed = jump_labels(S.nodes), ""
  local target
  while true do
    S.jump_keys = keys
    render(S)
    vim.cmd.redraw()
    local ok, char = pcall(fn.getcharstr)
    if not ok or not char:match("^%a$") then
      break
    end
    typed = typed .. char
    local left = {}
    for id, key in pairs(keys) do
      left[id] = vim.startswith(key, typed) and key or nil
    end
    local id = next(left)
    if not id then
      notify("Exiting jump mode as no candidates were found for the given key")
      break
    elseif left[id] == typed and not next(left, id) then
      target = id
      break
    end
    keys = left
  end
  S.jump_keys = nil
  render(S)
  if target then
    focus_line(S, S.lines[target])
    command.open[1](S, node_at(S))
  end
end

local function show_details(S, node)
  if node.type == "message" then
    return
  end
  local stat = uv.fs_stat(node.path)
  local rows = { { "Name", node.name }, { "Path", node.path }, { "Type", node.link_to and "link" or node.type } }
  if node.link_to then
    vim.list_extend(rows, { { "Target path", node.link_to }, { "Target type", node.type } })
  end
  if stat then
    vim.list_extend(rows, {
      { "Size", human_size(stat.size) },
      { "Created", os.date(TIME_FORMAT, stat.birthtime.sec) },
      { "Modified", os.date(TIME_FORMAT, stat.mtime.sec) },
    })
  end
  rows[#rows + 1] = git_code(S, node.path) and { "Git code", git_code(S, node.path) } or nil
  local width = 0
  for _, row in ipairs(rows) do
    width = math.max(width, #row[1])
  end
  alert("File Details", vim.tbl_map(function(row)
    return ("%" .. width + 1 .. "s: %s"):format(row[1], (row[2]:gsub("\n", " ")))
  end, rows))
end

local function save_selection(S)
  local copy = vim.deepcopy(S.selected)
  table.insert(S.undo, function()
    S.selected = copy
    notify(("Restored selection of %d nodes"):format(vim.tbl_count(copy)))
    render(S)
  end)
end

local function paste(S, node)
  local folder = folder_of(node)
  local items = vim.tbl_values(S.clipboard)
  S.clipboard = {}
  render(S)
  local function next_item(dest)
    if dest then
      S.expanded[folder], S.explicit[folder] = true, true
      reveal(S, folder)
    end
    local item = table.remove(items)
    if not item then
      return
    end
    S.selected[item.path] = nil
    local operation = item.action == "copy" and copy_path or move_path
    operation(item.path, join(folder, item.name), folder, next_item)
  end
  next_item()
end

local function show_help(title, prefix)
  return function(S)
    local keys = {}
    for lhs, item in pairs(S.mappings) do
      if not prefix or #lhs > #prefix and vim.startswith(lhs, prefix) then
        keys[#keys + 1] = { lhs = prefix and lhs:sub(#prefix + 1) or lhs, name = item.name, run = item.run }
      end
    end
    table.sort(keys, function(a, b)
      return a.lhs < b.lhs
    end)
    local lines, column, width = {}, 0, 0
    for _, key in ipairs(keys) do
      column = math.max(column, #key.lhs)
    end
    for i, key in ipairs(keys) do
      lines[i] = key.lhs .. (" "):rep(column - #key.lhs + 2) .. key.name
      width = math.max(width, column + 2 + #key.name)
    end
    local buf, win, close_help = open_popup(title, width, #lines)
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.wo[win].foldenable = false
    for i, key in ipairs(keys) do
      api.nvim_buf_set_extmark(buf, NS, i - 1, 0, { end_col = #key.lhs, hl_group = "WeldAccent" })
    end
    vim.keymap.set("n", "<esc>", close_help, { buffer = buf, nowait = true })
    for _, key in ipairs(keys) do
      if not key.lhs:lower():find("^<esc") then
        vim.keymap.set("n", key.lhs, function()
          close_help()
          api.nvim_set_current_win(S.win)
          key.run()
        end, { buffer = buf })
      end
    end
  end
end

local function scroll_preview(lhs, keys)
  return function()
    if preview.win and api.nvim_win_is_valid(preview.win) then
      api.nvim_win_call(preview.win, function()
        vim.cmd("normal! 10" .. vim.keycode(keys))
      end)
    else
      api.nvim_feedkeys(vim.keycode(lhs), "n", false)
    end
  end
end

--- name -> { run(S, node), visual(S, nodes) }. Tagged nodes make normal mode use the visual variant.
command = {
  open = { opener("edit") },
  open_split = { opener("split") },
  open_vsplit = { opener("vsplit") },
  open_tabnew = { opener("tabnew") },
  open_with_window_picker = {
    function(S, node)
      if node.has_children or node.type == "directory" then
        return toggle_node(S, node)
      elseif node.type ~= "message" then
        print("You'll need to install window-picker to use this command: https://github.com/s1n7ax/nvim-window-picker")
      end
    end,
  },
  cancel = {
    function(S)
      if preview.win then
        hide_preview()
      elseif S.position == "float" then
        close(S)
      end
    end,
  },
  toggle_preview = {
    function(S)
      if preview.win then
        hide_preview()
      else
        show_preview(S)
      end
    end,
  },
  close_node = {
    function(S, node)
      local target = node.expanded and node.level > 0 and node or node.parent_node
      if target and target.level > 0 then
        S.expanded[target.id], S.explicit[target.id] = nil, false
        render(S)
        focus_line(S, S.lines[target.id])
      end
    end,
  },
  close_all_nodes = {
    function(S)
      S.expanded, S.explicit = {}, {}
      render(S)
    end,
  },
  refresh = {
    function(S)
      refresh(S, { wait = true })
    end,
  },
  add = {
    function(S, node)
      create(S, node, false)
    end,
  },
  add_directory = {
    function(S, node)
      create(S, node, true)
    end,
  },
  delete = {
    function(S, node)
      command.delete[2](S, { node })
    end,
    function(S, nodes)
      local paths = removable(nodes, "delete")
      if #paths > 0 then
        delete_paths(S, paths)
      end
    end,
  },
  trash = {
    function(S, node)
      command.trash[2](S, { node })
    end,
    function(S, nodes)
      local paths = removable(nodes, "trash")
      if #paths > 0 then
        trash_paths(S, paths)
      end
    end,
  },
  undo = {
    function(S)
      local undo = table.remove(S.undo)
      if undo then
        undo()
      else
        notify("Can't undo, undostack is empty", "ERROR")
      end
    end,
  },
  restore_from_trash = {
    function(S, node)
      command.restore_from_trash[2](S, { node })
    end,
    function(S, nodes)
      local paths = removable(nodes, "restore")
      if #paths == 0 then
        return
      end
      local message = #paths == 1 and ("Are you sure you want to restore '%s'?"):format(vim.fs.basename(paths[1]))
        or ("Are you sure you want to restore %d items?"):format(#paths)
      confirm(message, function(yes)
        if not yes then
          return
        end
        local args = { "--restore" }
        for _, path in ipairs(paths) do
          args[#args + 1] = "trash:///" .. vim.uri_encode(vim.fs.basename(path))
        end
        local ok, err = gio(args)
        if not ok then
          notify("Could not restore from trash: " .. vim.trim(err), "ERROR")
        end
        refresh(S)
      end)
    end,
  },
  rename = {
    function(S, node)
      rename(S, node, false)
    end,
  },
  rename_basename = {
    function(S, node)
      rename(S, node, true)
    end,
  },
  copy_to_clipboard = {
    function(S, node)
      mark(S, { node }, "copy")
    end,
    function(S, nodes)
      mark(S, nodes, "copy")
    end,
  },
  cut_to_clipboard = {
    function(S, node)
      mark(S, { node }, "cut")
    end,
    function(S, nodes)
      mark(S, nodes, "cut")
    end,
  },
  paste_from_clipboard = { paste },
  clear_clipboard = {
    function(S)
      S.clipboard = {}
      notify("Cleared clipboard")
      render(S)
    end,
  },
  copy = {
    function(S, node)
      if node.type ~= "message" then
        copy_path(node.path, nil, folder_of(node), function(dest)
          reveal(S, dest)
        end)
      end
    end,
  },
  move = {
    function(S, node)
      if node.type ~= "message" then
        move_path(node.path, nil, folder_of(node), function(dest)
          reveal(S, dest)
        end)
      end
    end,
  },
  toggle_auto_expand_width = {
    function(S)
      if S.position == "float" then
        return
      end
      S.auto_width = not S.auto_width
      if not S.auto_width then
        api.nvim_win_set_width(S.win, S.width)
      end
      render(S)
    end,
  },
  close_window = {
    function(S)
      close(S)
    end,
  },
  show_help = { show_help("Press a key to run it, <Esc> to leave") },
  order_help = { show_help("Order by", "o") },
  prev_source = { step_source(-1) },
  next_source = { step_source(1) },
  copy_path = {
    function(_, node)
      fn.setreg("+", node.path, "c")
    end,
  },
  open_system = {
    function(_, node)
      local _, err = vim.ui.open(node.path)
      if err then
        notify(err, "ERROR")
      end
    end,
  },
  quick_jump = { quick_jump },
  select = {
    function(S, node)
      save_selection(S)
      S.selected[node.id] = not S.selected[node.id] or nil
      render(S)
    end,
    function(S, nodes)
      save_selection(S)
      local all = true
      for _, node in ipairs(nodes) do
        all = all and S.selected[node.id] ~= nil
      end
      for _, node in ipairs(nodes) do
        S.selected[node.id] = not all or nil
      end
      render(S)
    end,
  },
  invert_selection = {
    function(S)
      command.invert_selection[2](S, S.nodes)
    end,
    function(S, nodes)
      save_selection(S)
      for _, node in ipairs(nodes) do
        S.selected[node.id] = not S.selected[node.id] or nil
      end
      render(S)
    end,
  },
  clear_selection = {
    function(S)
      save_selection(S)
      S.selected = {}
      notify("Cleared selection")
      render(S)
    end,
  },
  preview_down = { scroll_preview("<C-f>", "<C-e>") },
  preview_up = { scroll_preview("<C-b>", "<C-y>") },
  show_file_details = { show_details },
  navigate_up = {
    function(S, node)
      local parent = vim.fs.dirname(S.path)
      if parent ~= S.path then
        S.expanded[S.path] = true
        set_root(S, parent)
        refresh(S, { reveal = node.type ~= "message" and node.path or nil, wait = true })
      end
    end,
  },
  set_root = {
    function(S, node)
      set_root(S, folder_of(node))
      S.keep_line = true
      refresh(S, { wait = true })
    end,
  },
  toggle_hidden = {
    function(S)
      S.show_hidden = not S.show_hidden
      notify("Toggling hidden files: " .. tostring(S.show_hidden))
      refresh(S, { wait = true })
    end,
  },
  fuzzy_finder = {
    function(S)
      show_filter(S, "filter", {})
    end,
  },
  fuzzy_finder_directory = {
    function(S)
      show_filter(S, "directories", { dirs_only = true })
    end,
  },
  fuzzy_sorter = {
    function(S)
      show_filter(S, "fuzzy", { fuzzy = true })
    end,
  },
  filter_on_submit = {
    function(S)
      show_filter(S, "search", { on_submit = true })
    end,
  },
  clear_filter = {
    function(S)
      if S.search then
        reset_search(S)
      end
    end,
  },
  prev_git_modified = { next_modified(-1) },
  next_git_modified = { next_modified(1) },
  order_by_created = { order_by("Created", stat_field("birthtime")) },
  order_by_modified = { order_by("Last Modified", stat_field("mtime")) },
  order_by_size = { order_by("Size", stat_field("size")) },
  order_by_name = {
    order_by("Name", function()
      return function(node)
        return node.path
      end
    end),
  },
  order_by_type = {
    order_by("Type", function()
      return function(node)
        return node.ext or node.type
      end
    end),
  },
  order_by_git_status = {
    order_by("Git Status", function(S)
      return function(node)
        return git_code(S, node.path) or ""
      end
    end),
  },
  order_by_diagnostics = {
    order_by("Diagnostics", function(S)
      return function(node)
        return 5 - (S.diagnostics[node.path] or 5)
      end
    end),
  },
  buffer_delete = {
    function(S, node)
      if node.bufnr and api.nvim_buf_is_valid(node.bufnr) then
        api.nvim_buf_delete(node.bufnr, { force = false })
      end
      refresh(S)
    end,
  },
  git_add_all = {
    function(S)
      run_git(S, { "add", "-A" })
    end,
  },
  git_add_file = { git_on_file("add") },
  git_unstage_file = { git_on_file("reset", "-q") },
  git_toggle_file_stage = {
    function(S, node)
      local code = git_code(S, node.path)
      if code then
        command[code:sub(2, 2) == "." and "git_unstage_file" or "git_add_file"][1](S, node)
      end
    end,
  },
  git_revert_file = {
    function(S, node)
      if node.type ~= "message" then
        confirm(("Are you sure you want to revert %s?"):format(node.name), function(yes)
          if yes then
            run_git(S, { "checkout", "HEAD", "--", node.path }, function(ok, lines)
              if not ok then
                notify(table.concat(lines, "\n"), "ERROR")
              end
              vim.cmd.checktime()
            end)
          end
        end)
      end
    end,
  },
  git_commit = { git_commit(false) },
  git_commit_and_push = { git_commit(true) },
  git_push = { git_confirmed("Are you sure you want to push your changes?", { "push" }, "git push") },
  git_pull = { git_confirmed("Run a git pull?", { "pull" }, "git pull") },
  git_undo_last_commit = {
    git_confirmed("Are you sure you want to undo the last commit? (keeps changes)", { "reset", "--soft", "HEAD~1" }, "git reset --soft HEAD~1"),
  },
}

local COMMON = {
  ["<C-s>"] = "quick_jump",
  ["<Tab>"] = "select",
  ["<C-S-i>"] = "invert_selection",
  ["<C-;>"] = "clear_selection",
  ["<2-LeftMouse>"] = "open",
  ["<cr>"] = "open",
  ["<esc>"] = "cancel",
  ["P"] = "toggle_preview",
  ["<C-f>"] = "preview_down",
  ["<C-b>"] = "preview_up",
  ["l"] = "open",
  ["h"] = "close_node",
  ["S"] = "open_split",
  ["s"] = "open_vsplit",
  ["t"] = "open_tabnew",
  ["w"] = "open_with_window_picker",
  ["C"] = "close_node",
  ["z"] = "close_all_nodes",
  ["R"] = "refresh",
  ["a"] = "add",
  ["A"] = "add_directory",
  ["d"] = "delete",
  ["T"] = "trash",
  ["u"] = "undo",
  ["U"] = "restore_from_trash",
  ["r"] = "rename",
  ["y"] = "copy_to_clipboard",
  ["x"] = "cut_to_clipboard",
  ["p"] = "paste_from_clipboard",
  ["<C-r>"] = "clear_clipboard",
  ["c"] = "copy",
  ["m"] = "move",
  ["e"] = "toggle_auto_expand_width",
  ["q"] = "close_window",
  ["?"] = "show_help",
  ["<"] = "prev_source",
  [">"] = "next_source",
  ["Y"] = "copy_path",
  ["O"] = "open_system",
  ["i"] = "show_file_details",
  ["b"] = "rename_basename",
  ["o"] = "order_help",
  ["oc"] = "order_by_created",
  ["od"] = "order_by_diagnostics",
  ["om"] = "order_by_modified",
  ["on"] = "order_by_name",
  ["os"] = "order_by_size",
  ["ot"] = "order_by_type",
}
local MAPPINGS = {
  filesystem = {
    ["H"] = "toggle_hidden",
    ["/"] = "fuzzy_finder",
    ["D"] = "fuzzy_finder_directory",
    ["#"] = "fuzzy_sorter",
    ["f"] = "filter_on_submit",
    ["<C-x>"] = "clear_filter",
    ["<bs>"] = "navigate_up",
    ["."] = "set_root",
    ["[g"] = "prev_git_modified",
    ["]g"] = "next_git_modified",
    ["og"] = "order_by_git_status",
  },
  buffers = {
    ["<bs>"] = "navigate_up",
    ["."] = "set_root",
    ["d"] = "buffer_delete",
    ["bd"] = "buffer_delete",
  },
  git_status = {
    ["A"] = "git_add_all",
    ["gu"] = "git_unstage_file",
    ["gU"] = "git_undo_last_commit",
    ["ga"] = "git_add_file",
    ["gt"] = "git_toggle_file_stage",
    ["gr"] = "git_revert_file",
    ["gc"] = "git_commit",
    ["gp"] = "git_push",
    ["gl"] = "git_pull",
    ["gg"] = "git_commit_and_push",
  },
}
local LABELS = {
  copy_path = "Copy Path to Clipboard",
  open_system = "Open with System Application",
  order_help = "show_help",
  preview_down = "scroll_preview",
  preview_up = "scroll_preview",
}

function M._map(S)
  S.mappings = {}
  for lhs, name in pairs(vim.tbl_extend("force", COMMON, MAPPINGS[S.name])) do
    local run, visual = unpack(command[name])
    local opts = { buffer = S.buf, nowait = lhs:sub(1, 1) ~= "o", desc = LABELS[name] or name }
    local function normal()
      local node = node_at(S)
      if not node then
        return
      end
      if visual and next(S.selected) and name ~= "select" and name ~= "invert_selection" then
        local nodes = { node }
        for _, candidate in ipairs(S.nodes) do
          if S.selected[candidate.id] and candidate ~= node then
            nodes[#nodes + 1] = candidate
          end
        end
        return visual(S, nodes)
      end
      run(S, node)
    end
    S.mappings[lhs] = { name = opts.desc, run = normal }
    vim.keymap.set("n", lhs, normal, opts)
    if visual then
      vim.keymap.set("x", lhs, function()
        local first, last = fn.line("v"), fn.line(".")
        api.nvim_feedkeys(vim.keycode("<esc>"), "nx", false)
        local nodes, seen = {}, {}
        for line, node in ipairs(S.nodes) do
          local in_range = line >= math.min(first, last) and line <= math.max(first, last)
          if (in_range or S.selected[node.id] and name ~= "select" and name ~= "invert_selection") and not seen[node.id] then
            seen[node.id] = true
            nodes[#nodes + 1] = node
          end
        end
        visual(S, nodes)
      end, opts)
    end
  end
end

---------------------------------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------------------------------

local last_used = {}

--- `:Neotree` entry point: { action, source, position, toggle, dir, reveal, reveal_file,
--- reveal_force_cwd, git_base }.
function M.execute(args)
  args = vim.deepcopy(args or {})
  if args.action == "close" then
    for _, S in ipairs(visible_states(args.source)) do
      if S.tab == api.nvim_get_current_tabpage() and (not args.position or S.position == args.position) then
        close(S)
      end
    end
    return
  end
  local source = args.source or "filesystem"
  if source == "last" then
    source = last_used.source or "filesystem"
    args.position = args.position or last_used.position
  end
  last_used = { source = source, position = args.position }
  if args.position == "current" and vim.bo.filetype == FT then
    args.position = states[vim.b.weld_explorer_key].position
  end
  local S = get_state(source, args.position == "current" and api.nvim_get_current_win() or nil)
  if args.toggle and close(S) then
    return
  end
  if args.position and args.position ~= S.position then
    close(S)
    S.position = args.position
  end
  local file = args.reveal_file and normalize(args.reveal_file)
  if not file and args.reveal ~= false and (args.reveal or args.reveal_force_cwd or source ~= "git_status") then
    file = current_file()
  end
  local dir = args.dir and normalize(args.dir)
  local root = dir or S.path or fn.getcwd()
  local worktree = args.git_base and vim.fs.root(root, ".git")
  local rebased = worktree and S.git_base[worktree] ~= args.git_base
  if worktree then
    S.git_base[worktree] = args.git_base
  end

  local function finish()
    local moved = S.path ~= root
    local was_visible = is_visible(S)
    S.path = root
    show(S, args.action ~= "show")
    if moved or file or rebased or not was_visible then
      if S.name == "filesystem" and file and S.search then
        S.expanded, S.seen, S.search = S.search.expanded, S.search.seen, nil
      end
      refresh(S, { reveal = file, wait = true })
    end
  end
  if file and not is_sub(root, file) then
    local parent = vim.fs.dirname(file)
    if args.reveal_force_cwd then
      root = parent
    elseif dir then
      file = nil
    else
      return confirm("File not in cwd. Change cwd to " .. parent .. "?", function(yes)
        if yes then
          root = parent
        else
          file = nil
        end
        finish()
      end)
    end
  end
  finish()
end

function M.is_open()
  local S = states[api.nvim_get_current_tabpage() .. "filesystem"]
  return S ~= nil and is_visible(S)
end

function M.open(opts)
  M.execute({ dir = opts and opts.root or require("weld.root").get(), reveal_file = opts and opts.reveal })
end

function M.toggle(opts)
  M.execute({ toggle = true, dir = opts and opts.root or require("weld.root").get() })
end

function M.close()
  M.execute({ action = "close" })
end

local ARGUMENTS = {
  action = { "close", "focus", "show" },
  position = { "left", "right", "top", "bottom", "float", "current" },
  source = { "filesystem", "buffers", "git_status", "last" },
}
-- `selector` changes nothing: LazyVim leaves the source selector bar off.
local FLAGS = { toggle = true, reveal = true, reveal_force_cwd = true, selector = true }
local PATHS = { dir = "directory", reveal_file = "file" }

local function is_git_ref(ref)
  return not ref:find("^%-") and vim.system({ "git", "rev-parse", "--verify", ref }):wait().code == 0
end

local function argument_of(value)
  for name, values in pairs(ARGUMENTS) do
    if vim.tbl_contains(values, value) then
      return name
    end
  end
end

local function parse_command(fargs)
  local args = {}
  for _, arg in ipairs(fargs) do
    local key, value = arg:match("^([^=]*)=(.*)$")
    if FLAGS[key or arg] then
      if key and value ~= "true" and value ~= "false" then
        return nil, ("Invalid value for %s: %s"):format(key, value)
      end
      args[key or arg] = value ~= "false"
    elseif PATHS[key] then
      args[key] = fn.fnamemodify(fn.expand(value), ":p")
      local stat = uv.fs_stat(args[key])
      if not stat or stat.type ~= PATHS[key] then
        return nil, ("Invalid path: %s is not a %s"):format(value, PATHS[key])
      end
    elseif key == "git_base" then
      if not is_git_ref(value) then
        return nil, "Invalid value for git_base: " .. value
      end
      args[key] = value
    elseif ARGUMENTS[key] then
      args[key] = value
    elseif argument_of(arg) then
      args[argument_of(arg)] = arg
    elseif is_git_ref(arg) then
      args.git_base = arg
    else
      local path = fn.fnamemodify(fn.expand(arg), ":p")
      local stat = uv.fs_stat(path)
      if key or not stat then
        return nil, "Invalid argument: " .. arg
      end
      args[stat.type == "directory" and "dir" or "reveal_file"] = path
    end
  end
  return args
end

local function complete_command(lead, line)
  local out, used = {}, {}
  for word in line:sub(1, #line - #lead):gmatch("%S+") do
    used[word:match("^(.-)=") or argument_of(word) or word] = true
  end
  local key, value = lead:match("^([%w_]+)=(.*)$")
  local function add(candidates, prefix)
    for _, candidate in ipairs(candidates) do
      if vim.startswith(prefix .. candidate, lead) then
        out[#out + 1] = prefix .. candidate
      end
    end
  end
  local function refs()
    local names = vim.fn.systemlist({ "git", "for-each-ref", "--format=%(refname)" })
    return vim.v.shell_error ~= 0 and {} or vim.list_extend({ "HEAD" }, vim.tbl_map(function(name)
      return name:match("^refs/%a+/(.+)") or name
    end, names))
  end
  if PATHS[key] then
    add(fn.getcompletion(value, "file"), key .. "=")
  elseif key == "git_base" then
    add(refs(), "git_base=")
  elseif key then
    add(not used[key] and ARGUMENTS[key] or {}, key .. "=")
  else
    for name, values in pairs(ARGUMENTS) do
      if not used[name] then
        add({ name .. "=" }, "")
        add(values, "")
      end
    end
    add(vim.tbl_filter(function(name)
      return not used[name:match("^[%w_]+")]
    end, vim.list_extend({ "dir=./", "reveal_file=./", "git_base=" }, vim.tbl_keys(FLAGS))), "")
    table.sort(out)
    if #out == 0 then
      add(fn.getcompletion(lead, "file"), "")
      add(refs(), "")
    end
  end
  return out
end

--- Collapse what following opened on its own, then focus the current file without leaving its window.
local function follow()
  local file = current_file()
  for _, S in ipairs(visible_states()) do
    if S.tab == api.nvim_get_current_tabpage() and S.position ~= "float" and S.position ~= "current" and not S.search then
      local path = file
      if S.name == "buffers" and not path and vim.bo.buftype == "terminal" then
        path = api.nvim_buf_get_name(0)
      end
      if S.name == "buffers" and path and S.lines[path] then
        focus_line(S, S.lines[path])
      elseif S.name == "filesystem" and path and is_sub(S.path, path) then
        local node = node_at(S)
        if not node or node.path ~= path then
          for dir in pairs(S.expanded) do
            if not S.explicit[dir] and not is_sub(dir, path) then
              S.expanded[dir] = nil
            end
          end
          refresh(S, { reveal = path })
        end
      end
    end
  end
end

--- Replace a directory buffer (`nvim .`, `:e dir`) with the tree.
local function hijack_directory(buf)
  local path = api.nvim_buf_get_name(buf)
  if path == "" or vim.bo[buf].buftype ~= "" or fn.isdirectory(path) == 0 then
    return false
  end
  local win = api.nvim_get_current_win()
  vim.schedule(function()
    if not api.nvim_buf_is_valid(buf) or not api.nvim_win_is_valid(win) or api.nvim_win_get_buf(win) ~= buf then
      return
    end
    local alt = api.nvim_win_call(win, function()
      return fn.bufnr("#")
    end)
    local usable = alt > 0 and alt ~= buf and api.nvim_buf_is_valid(alt) and vim.bo[alt].filetype ~= FT
    api.nvim_win_set_buf(win, usable and alt or api.nvim_create_buf(true, false))
    pcall(api.nvim_buf_delete, buf, { force = true })
    local shown = vim.iter(visible_states("filesystem")):any(function(S)
      return S.tab == api.nvim_get_current_tabpage()
    end)
    M.execute({ dir = path, reveal = false, action = shown and "show" or nil })
  end)
  return true
end

-- A file opened with `:e` inside the sidebar goes to a regular window and the tree comes back.
local function protect_window(buf)
  local win = api.nvim_get_current_win()
  if vim.bo[buf].filetype == FT then
    return
  end
  for _, S in pairs(states) do
    if S.win == win and S.position ~= "current" and S.position ~= "float" and S.buf and api.nvim_buf_is_valid(S.buf) then
      api.nvim_win_set_buf(win, S.buf)
      set_window_options(win)
      vim.schedule(function()
        if api.nvim_buf_is_valid(buf) then
          open_path(S, nil, "edit", buf)
        end
      end)
      return
    end
  end
end

--- Changes when windows open or close or the screen does, not when somebody resizes a window.
local function arrangement_of(tab)
  local count = 0
  for _, win in ipairs(api.nvim_tabpage_list_wins(tab)) do
    count = count + (is_float(win) and 0 or 1)
  end
  return vim.o.columns .. ":" .. count
end

local function start()
  local function on(events, callback, pattern)
    api.nvim_create_autocmd(events, { group = GROUP, pattern = pattern, callback = callback })
  end
  on("User", function()
    if highlights_ready then
      setup_highlights()
      render_all()
    end
  end, "WeldRound")
  on("BufLeave", function()
    hide_cursor(false)
  end)
  on("BufEnter", function()
    hide_cursor(vim.bo.filetype == FT)
  end)
  -- The pill gets calmer or comes back.
  on({ "WinEnter", "WinLeave" }, vim.schedule_wrap(function()
    for _, S in ipairs(visible_states()) do
      api.nvim__redraw({ win = S.win, valid = false })
    end
  end))
  on("CursorMoved", function(ev)
    if panels[ev.buf] and panels[ev.buf].win == api.nvim_get_current_win() then
      settle(panels[ev.buf])
    end
  end)
  -- A scroll moves what is on the screen: one row was the end of the panel, another one is now.
  on("WinScrolled", function()
    for _, S in ipairs(visible_states()) do
      if vim.v.event[tostring(S.win)] then
        settle(S)
        for _, row in ipairs({ S.panel.rim or 0, fn.line("w0", S.win) + fn.winheight(S.win) - 2 }) do
          api.nvim__redraw({ win = S.win, range = { row, row + 1 }, valid = false })
        end
      end
    end
  end)
  on("WinEnter", function(ev)
    local win, tab = api.nvim_get_current_win(), api.nvim_get_current_tabpage()
    if is_float(win) or vim.bo[ev.buf].filetype == FT then
      return
    end
    local wins = prior_windows[tab] or {}
    prior_windows[tab] = wins
    wins[#wins + 1] = win
    if #wins > 100 then
      prior_windows[tab] = vim.list_slice(wins, 80)
    end
    for _, S in ipairs(visible_states()) do
      if S.position == "float" then
        close(S, true)
      end
    end
  end)
  on({ "BufEnter", "BufWinEnter" }, function(ev)
    if ev.buf ~= api.nvim_get_current_buf() or hijack_directory(ev.buf) or not next(states) then
      return
    end
    protect_window(ev.buf)
    if #visible_states() > 0 and vim.bo[ev.buf].filetype ~= FT and not is_float(0) then
      debounce("follow", 100, follow)
    end
  end)
  on("CursorMoved", function()
    if not preview.win then
      return
    end
    local current = api.nvim_get_current_win()
    debounce("preview", 50, function()
      if preview.win and current == preview.state.win and api.nvim_get_current_win() == current then
        show_preview(preview.state)
      elseif preview.win then
        hide_preview()
      end
    end)
  end)
  on("BufModifiedSet", function()
    if #visible_states() > 0 then
      debounce("modified", 20, render_all)
    end
  end)
  on("DiagnosticChanged", function()
    if #visible_states() > 0 then
      debounce("diagnostics", 500, render_all)
    end
  end)
  on({ "BufAdd", "BufDelete", "BufWipeout", "TermOpen" }, function()
    if #visible_states("buffers") > 0 then
      debounce("buffers", 100, function()
        for _, S in ipairs(visible_states("buffers")) do
          S.seen = {}
          render(S)
        end
        follow()
      end)
    end
  end)
  on("BufWritePost", function()
    if #visible_states() > 0 then
      debounce("write", 200, function()
        for _, S in ipairs(visible_states()) do
          update_git(S)
        end
      end)
    end
  end)
  on("DirChanged", function()
    for _, S in ipairs(visible_states("buffers")) do
      S.path = fn.getcwd()
      refresh(S)
    end
  end)
  on("TermClose", function()
    refresh_all("git_status")
  end, "*lazygit")
  on("WinResized", function()
    for _, S in ipairs(visible_states()) do
      -- The tree is the last column: a window that opens or closes at the right would take its width or give it more.
      local arrangement = arrangement_of(S.tab)
      local rearranged = S.arrangement ~= arrangement
      S.arrangement = arrangement
      if rearranged or vim.list_contains(vim.v.event.windows, S.win) then
        local width = api.nvim_win_get_width(S.win)
        local beside = (S.position == "left" or S.position == "right") and width < vim.o.columns
        if beside and not S.auto_width then
          if rearranged then
            api.nvim_win_set_width(S.win, math.min(S.width, math.max(vim.o.columns - 20, 10)))
          elseif S.drawn_width ~= width then
            S.width = width
          end
        end
        cover_separator(S.win, S.position)
        if S.drawn_width ~= api.nvim_win_get_width(S.win) then
          render(S)
        end
        settle(S)
        local line, top = api.nvim_win_get_cursor(S.win)[1], fn.line("w0", S.win)
        if line < top or line > top + fn.winheight(S.win) - 2 then
          focus_line(S, line)
        end
      end
    end
  end)
  on("WinClosed", function(ev)
    local win = tonumber(ev.match)
    if covers[win] then
      vim.schedule(function()
        cover_separator(win)
      end)
    end
    for _, S in pairs(states) do
      if S.win == win then
        stop_watchers(S)
        if S.target_win then
          vim.schedule(function()
            dispose(S)
          end)
        end
      end
    end
  end)
  on("TabClosed", function()
    vim.schedule(function()
      for _, S in pairs(states) do
        if not api.nvim_tabpage_is_valid(S.tab) then
          dispose(S)
        end
      end
    end)
  end)
end

--- `:Neotree`
function M.command(fargs)
  local args, err = parse_command(fargs)
  if args then
    M.execute(args)
  else
    notify(err, "ERROR")
  end
end

M.complete = complete_command
M.hijack_directory = hijack_directory
M._internal = {
  brace_expand = brace_expand,
  escape_name = escape_name,
  unescape_name = unescape_name,
  human_size = human_size,
  jump_labels = jump_labels,
  state = get_state,
}

start()

return M
