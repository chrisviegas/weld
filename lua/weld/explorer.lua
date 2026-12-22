-- Fast, Omarchy-integrated File Explorer Sidebar replacing neo-tree.nvim.
local M = {}

local api = vim.api
local uv = vim.uv

local NS = api.nvim_create_namespace("weld_explorer")
local AUGROUP_GLOBAL = api.nvim_create_augroup("WeldExplorerGlobal", { clear = true })
local AUGROUP_WIN = api.nvim_create_augroup("WeldExplorerWin", { clear = true })

local DEFAULT_WIDTH = 36
local MAX_PREVIEW_BYTES = 256 * 1024
local MAX_PREVIEW_LINES = 500

local ICONS = {
  root = "󱉭 ",
  dir_open = " ",
  dir_closed = " ",
  symlink = " ",
  default_file = "󰈙 ",
}

local EXACT_ICONS = {
  ["Dockerfile"] = "󰡨 ",
  ["dockerfile"] = "󰡨 ",
  ["docker-compose.yml"] = "󰡨 ",
  ["docker-compose.yaml"] = "󰡨 ",
  ["compose.yml"] = "󰡨 ",
  ["compose.yaml"] = "󰡨 ",
  ["Makefile"] = " ",
  ["makefile"] = " ",
  ["Justfile"] = " ",
  ["justfile"] = " ",
  ["Cargo.toml"] = " ",
  ["Cargo.lock"] = " ",
  ["package.json"] = " ",
  ["package-lock.json"] = " ",
  ["tsconfig.json"] = " ",
  ["README.md"] = "󰂺 ",
  ["LICENSE"] = "󰿃 ",
  ["LICENSE.md"] = "󰿃 ",
  [".gitignore"] = " ",
  [".gitmodules"] = " ",
  [".gitattributes"] = " ",
  [".gitconfig"] = " ",
  [".editorconfig"] = " ",
  [".env"] = " ",
  [".env.local"] = " ",
  [".env.example"] = " ",
}

local EXT_ICONS = {
  lua = " ",
  rs = " ",
  go = " ",
  py = " ",
  ts = " ",
  tsx = " ",
  js = " ",
  jsx = " ",
  mjs = " ",
  cjs = " ",
  json = " ",
  jsonc = " ",
  toml = " ",
  yaml = " ",
  yml = " ",
  md = " ",
  markdown = " ",
  sh = " ",
  bash = " ",
  zsh = " ",
  fish = " ",
  html = " ",
  htm = " ",
  css = " ",
  scss = " ",
  sass = " ",
  c = " ",
  h = " ",
  cpp = " ",
  cc = " ",
  hpp = " ",
  java = " ",
  rb = " ",
  php = " ",
  sql = " ",
  vim = " ",
  zig = " ",
  nix = " ",
  env = " ",
  lock = " ",
  svg = "󰜡 ",
  png = "󰋩 ",
  jpg = "󰋩 ",
  jpeg = "󰋩 ",
  webp = "󰋩 ",
  gif = "󰋩 ",
  pdf = " ",
  txt = "󰈙 ",
  xml = "󰗀 ",
  csv = " ",
  vue = " ",
  svelte = " ",
  astro = " ",
  graphql = " ",
  gql = " ",
  proto = " ",
  tf = "󱁢 ",
}

local GIT_META = {
  M = { icon = "M", hl = "WeldExplorerGitModified", prio = 4 },
  D = { icon = "D", hl = "WeldExplorerGitDeleted", prio = 3 },
  A = { icon = "A", hl = "WeldExplorerGitAdded", prio = 2 },
  ["?"] = { icon = "?", hl = "WeldExplorerGitUntracked", prio = 1 },
}

local state = {
  setup_done = false,
  width = DEFAULT_WIDTH,
  win = nil,
  buf = nil,
  prev_win = nil,
  root = nil,
  show_hidden = true,
  show_ignored = false,
  expanded = {},
  dir_cache = {},
  entries = {},
  git_status = {},
  git_ignored = {},
  git_seq = 0,
  clipboard = nil, -- { mode = "copy"|"cut", path = string }
  preview_enabled = false,
  preview_win = nil,
  preview_buf = nil,
  preview_path = nil,
  hijacking = false,
}

local function setup_highlights()
  local links = {
    WeldExplorerRoot = "Title",
    WeldExplorerDir = "Directory",
    WeldExplorerFile = "Normal",
    WeldExplorerHidden = "Comment",
    WeldExplorerSymlink = "Special",
    WeldExplorerGitAdded = "@diff.plus",
    WeldExplorerGitModified = "@diff.delta",
    WeldExplorerGitDeleted = "@diff.minus",
    WeldExplorerGitUntracked = "DiagnosticWarn",
    WeldExplorerIndent = "NonText",
    WeldExplorerBadge = "Comment",
    WeldExplorerBadgeActive = "Title",
    WeldExplorerCopy = "DiagnosticInfo",
    WeldExplorerCut = "DiagnosticError",
  }
  for group, target in pairs(links) do
    api.nvim_set_hl(0, group, { link = target, default = true })
  end
end

local function norm_path(path)
  if not path or path == "" then
    return ""
  end
  local real = uv.fs_realpath(path)
  local normalized = vim.fs.normalize(real or path)
  if #normalized > 1 and normalized:sub(-1) == "/" then
    normalized = normalized:sub(1, -2)
  end
  return normalized
end

local function join_path(dir, name)
  if dir == "/" then
    return "/" .. name
  end
  return dir .. "/" .. name
end

local function rel_to_root(path, root)
  root = root or state.root or ""
  if path == root then
    return "."
  end
  local prefix = root == "/" and "/" or (root .. "/")
  if vim.startswith(path, prefix) then
    return path:sub(#prefix + 1)
  end
  return path
end

local function is_explorer_win(win)
  if not win or not api.nvim_win_is_valid(win) then
    return false
  end
  if win == state.win or win == state.preview_win then
    return true
  end
  local buf = api.nvim_win_get_buf(win)
  return vim.bo[buf].filetype == "weld_explorer"
end

local function is_normal_win(win)
  if not win or not api.nvim_win_is_valid(win) then
    return false
  end
  if is_explorer_win(win) then
    return false
  end
  local cfg = api.nvim_win_get_config(win)
  return (cfg.relative or "") == ""
end

local function find_target_win()
  if is_normal_win(state.prev_win) then
    return state.prev_win
  end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if is_normal_win(win) then
      state.prev_win = win
      return win
    end
  end
  return nil
end

local function file_icon(name, is_dir, is_expanded, is_symlink)
  if is_dir then
    return is_expanded and ICONS.dir_open or ICONS.dir_closed
  end
  if EXACT_ICONS[name] then
    return EXACT_ICONS[name]
  end
  if vim.startswith(name, ".git") then
    return " "
  end
  local ext = name:match("%.([^%.]+)$")
  if ext then
    local icon = EXT_ICONS[ext:lower()]
    if icon then
      return icon
    end
  end
  if is_symlink then
    return ICONS.symlink
  end
  return ICONS.default_file
end

local function read_dir(dir)
  if state.dir_cache[dir] then
    return state.dir_cache[dir]
  end
  local ok, raw = pcall(require("weld.bridge").list_dir, dir, true)
  if not ok or type(raw) ~= "table" then
    return {}
  end
  for i = 1, #raw do
    raw[i].parent = dir
  end
  state.dir_cache[dir] = raw
  return raw
end

local function is_path_ignored(path, name)
  if name == ".git" then
    return true
  end
  return state.git_ignored[path] == true
end

local function should_show(item)
  if is_path_ignored(item.path, item.name) and not state.show_ignored then
    return false
  end
  if item.is_hidden and not state.show_hidden then
    return false
  end
  return true
end

local function build_entries()
  local entries = {}
  local function walk(dir, depth)
    local children = read_dir(dir)
    for _, item in ipairs(children) do
      if should_show(item) then
        local expanded = item.is_dir and state.expanded[item.path] == true
        entries[#entries + 1] = {
          name = item.name,
          path = item.path,
          parent = item.parent,
          is_dir = item.is_dir,
          is_symlink = item.is_symlink,
          is_hidden = item.is_hidden,
          is_ignored = is_path_ignored(item.path, item.name),
          expanded = expanded,
          depth = depth,
        }
        if expanded then
          walk(item.path, depth + 1)
        end
      end
    end
  end
  if state.root then
    walk(state.root, 0)
  end
  state.entries = entries
  return entries
end

local function current_node()
  if not state.win or not api.nvim_win_is_valid(state.win) then
    return nil, 1
  end
  local line = api.nvim_win_get_cursor(state.win)[1]
  if line <= 1 then
    return nil, line
  end
  return state.entries[line - 1], line
end

local function focus_path(target_path)
  if not target_path or not state.win or not api.nvim_win_is_valid(state.win) then
    return false
  end
  local target = norm_path(target_path)
  for idx, entry in ipairs(state.entries) do
    if entry.path == target or norm_path(entry.path) == target then
      api.nvim_win_set_cursor(state.win, { idx + 1, 0 })
      return true
    end
  end
  return false
end

local function expand_ancestors(target_path)
  if not target_path or not state.root then
    return false
  end
  local target = norm_path(target_path)
  local root = state.root
  local prefix = root == "/" and "/" or (root .. "/")
  if not vim.startswith(target, prefix) then
    return false
  end

  local dir = vim.fs.dirname(target)
  while dir and dir ~= root and vim.startswith(dir, prefix) do
    state.expanded[dir] = true
    local parent = vim.fs.dirname(dir)
    if parent == dir then
      break
    end
    dir = parent
  end
  return true
end

local function close_preview()
  if state.preview_win and api.nvim_win_is_valid(state.preview_win) then
    pcall(api.nvim_win_close, state.preview_win, true)
  end
  if state.preview_buf and api.nvim_buf_is_valid(state.preview_buf) then
    pcall(api.nvim_buf_delete, state.preview_buf, { force = true })
  end
  state.preview_win = nil
  state.preview_buf = nil
  state.preview_path = nil
end

local function is_binary_chunk(chunk)
  return chunk:find("\0", 1, true) ~= nil
end

local function read_preview_file(path)
  local fd, err = uv.fs_open(path, "r", 438)
  if not fd then
    return { "[Cannot open file: " .. tostring(err) .. "]" }, true
  end
  local stat = uv.fs_fstat(fd)
  local size = stat and stat.size or 0
  if size == 0 then
    uv.fs_close(fd)
    return { "" }, false
  end
  local to_read = math.min(size, MAX_PREVIEW_BYTES)
  local data = uv.fs_read(fd, to_read, 0)
  uv.fs_close(fd)
  if not data then
    return { "[Unable to read file]" }, true
  end
  if is_binary_chunk(data:sub(1, math.min(#data, 4096))) then
    return { string.format("[Binary file — %d bytes]", size) }, true
  end
  local lines = vim.split(data, "\n", { plain = true })
  if #lines > MAX_PREVIEW_LINES then
    lines = vim.list_slice(lines, 1, MAX_PREVIEW_LINES)
    lines[#lines + 1] = string.format("... [truncated at %d lines]", MAX_PREVIEW_LINES)
  end
  return lines, false
end

local function update_preview()
  if not state.preview_enabled or not M.is_open() then
    close_preview()
    return
  end

  local node = current_node()
  if not node then
    close_preview()
    return
  end

  local win_pos = api.nvim_win_get_position(state.win)
  local win_w = api.nvim_win_get_width(state.win)
  local win_h = api.nvim_win_get_height(state.win)

  local col = win_pos[2] + win_w + 1
  local avail_w = vim.o.columns - col - 2
  if avail_w < 20 then
    close_preview()
    return
  end

  local width = math.min(math.max(20, math.floor(avail_w * 0.75)), avail_w)
  local height = math.max(5, math.min(win_h - 2, vim.o.lines - win_pos[1] - 4))
  local title = " " .. rel_to_root(node.path) .. " "

  if not state.preview_buf or not api.nvim_buf_is_valid(state.preview_buf) then
    state.preview_buf = api.nvim_create_buf(false, true)
    vim.bo[state.preview_buf].bufhidden = "wipe"
    vim.bo[state.preview_buf].buftype = "nofile"
    vim.bo[state.preview_buf].buflisted = false
    vim.bo[state.preview_buf].swapfile = false
  end

  local cfg = {
    relative = "editor",
    row = win_pos[1],
    col = col,
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = title,
    title_pos = "left",
    focusable = false,
    zindex = 65,
  }

  if not state.preview_win or not api.nvim_win_is_valid(state.preview_win) then
    state.preview_win = api.nvim_open_win(state.preview_buf, false, cfg)
    vim.wo[state.preview_win].wrap = false
    vim.wo[state.preview_win].number = true
    vim.wo[state.preview_win].relativenumber = false
    vim.wo[state.preview_win].signcolumn = "no"
    vim.wo[state.preview_win].cursorline = false
    vim.wo[state.preview_win].winhighlight = "Normal:NormalFloat,NormalNC:NormalFloat,FloatBorder:FloatBorder,FloatTitle:FloatTitle"
  else
    pcall(api.nvim_win_set_config, state.preview_win, cfg)
  end

  if state.preview_path == node.path then
    return
  end
  state.preview_path = node.path

  local lines, is_special
  if node.is_dir then
    local children = read_dir(node.path)
    lines = {}
    for i = 1, math.min(#children, 100) do
      local c = children[i]
      lines[#lines + 1] = file_icon(c.name, c.is_dir, false, c.is_symlink) .. c.name
    end
    if #lines == 0 then
      lines = { "(empty directory)" }
    end
    is_special = true
  else
    lines, is_special = read_preview_file(node.path)
  end

  pcall(vim.treesitter.stop, state.preview_buf)
  vim.bo[state.preview_buf].modifiable = true
  api.nvim_buf_set_lines(state.preview_buf, 0, -1, false, lines)
  vim.bo[state.preview_buf].modifiable = false

  if not is_special then
    local ft = vim.filetype.match({ filename = node.path, buf = state.preview_buf })
    if ft and ft ~= "" then
      local lang = vim.treesitter.language.get_lang(ft) or ft
      local ok = pcall(vim.treesitter.start, state.preview_buf, lang)
      if not ok then
        pcall(function()
          vim.bo[state.preview_buf].syntax = ft
        end)
      end
    else
      vim.bo[state.preview_buf].syntax = ""
    end
  else
    vim.bo[state.preview_buf].syntax = ""
  end
end

local function render(preserve_path)
  if not state.buf or not api.nvim_buf_is_valid(state.buf) then
    return
  end

  local prev_node = nil
  local prev_line = 1
  if not preserve_path and state.win and api.nvim_win_is_valid(state.win) then
    prev_node, prev_line = current_node()
    if prev_node then
      preserve_path = prev_node.path
    end
  end

  local entries = build_entries()
  local lines = {}
  local hls = {}

  -- Header line (line 1)
  local root_label = vim.fn.fnamemodify(state.root or "", ":t")
  if root_label == "" then
    root_label = state.root or "/"
  end
  local header = " " .. ICONS.root .. root_label
  lines[1] = header

  -- Tree lines
  local guide = "│ "
  for i, entry in ipairs(entries) do
    local indent = string.rep(guide, entry.depth)
    local icon = file_icon(entry.name, entry.is_dir, entry.expanded, entry.is_symlink)
    local text = " " .. indent .. icon .. entry.name
    lines[i + 1] = text

    local indent_end = 1 + #indent
    local icon_end = indent_end + #icon
    local name_end = #text

    local git_code = state.git_status[entry.path]
    local git_info = git_code and GIT_META[git_code] or nil

    local name_hl
    if entry.is_ignored then
      name_hl = "WeldExplorerHidden"
    elseif entry.is_symlink then
      name_hl = "WeldExplorerSymlink"
    elseif entry.is_dir then
      name_hl = "WeldExplorerDir"
    elseif git_info then
      name_hl = git_info.hl
    elseif entry.is_hidden then
      name_hl = "WeldExplorerHidden"
    else
      name_hl = "WeldExplorerFile"
    end

    local icon_hl = entry.is_dir and "WeldExplorerDir"
      or (entry.is_symlink and "WeldExplorerSymlink")
      or (entry.is_ignored or entry.is_hidden) and "WeldExplorerHidden"
      or "WeldExplorerFile"

    local virt = {}
    if state.clipboard and state.clipboard.path == entry.path then
      if state.clipboard.mode == "cut" then
        virt[#virt + 1] = { "[X] ", "WeldExplorerCut" }
      else
        virt[#virt + 1] = { "[C] ", "WeldExplorerCopy" }
      end
    end
    if git_info then
      virt[#virt + 1] = { git_info.icon, git_info.hl }
    end

    hls[i] = {
      row = i,
      indent_end = indent_end,
      icon_end = icon_end,
      name_end = name_end,
      icon_hl = icon_hl,
      name_hl = name_hl,
      virt = virt,
    }
  end

  vim.bo[state.buf].modifiable = true
  api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false

  api.nvim_buf_clear_namespace(state.buf, NS, 0, -1)

  -- Header highlight + toggle badges
  api.nvim_buf_set_extmark(state.buf, NS, 0, 0, {
    end_col = #header,
    hl_group = "WeldExplorerRoot",
  })
  api.nvim_buf_set_extmark(state.buf, NS, 0, 0, {
    virt_text = {
      { state.show_hidden and "[H]" or " h ", state.show_hidden and "WeldExplorerBadgeActive" or "WeldExplorerBadge" },
      { " ", "WeldExplorerBadge" },
      { state.show_ignored and "[I]" or " i ", state.show_ignored and "WeldExplorerBadgeActive" or "WeldExplorerBadge" },
    },
    virt_text_pos = "right_align",
  })

  for _, h in ipairs(hls) do
    if h.indent_end > 1 then
      api.nvim_buf_set_extmark(state.buf, NS, h.row, 1, {
        end_col = h.indent_end,
        hl_group = "WeldExplorerIndent",
      })
    end
    api.nvim_buf_set_extmark(state.buf, NS, h.row, h.indent_end, {
      end_col = h.icon_end,
      hl_group = h.icon_hl,
    })
    api.nvim_buf_set_extmark(state.buf, NS, h.row, h.icon_end, {
      end_col = h.name_end,
      hl_group = h.name_hl,
    })
    if #h.virt > 0 then
      api.nvim_buf_set_extmark(state.buf, NS, h.row, 0, {
        virt_text = h.virt,
        virt_text_pos = "right_align",
      })
    end
  end

  if state.win and api.nvim_win_is_valid(state.win) then
    if not (preserve_path and focus_path(preserve_path)) then
      local clamped = math.max(1, math.min(prev_line, #lines))
      pcall(api.nvim_win_set_cursor, state.win, { clamped, 0 })
    end
  end

  if state.preview_enabled then
    state.preview_path = nil
    update_preview()
  end
end

local function classify_git_xy(xy)
  if xy == "!!" then
    return "ignored"
  end
  if xy == "??" then
    return "?"
  end
  local x, y = xy:sub(1, 1), xy:sub(2, 2)
  if x == "D" or y == "D" then
    return "D"
  end
  if x == "M" or y == "M" or x == "R" or y == "R" or x == "C" or y == "C" or x == "T" or y == "T" or x == "U" or y == "U" then
    return "M"
  end
  if x == "A" or y == "A" then
    return "A"
  end
  return "M"
end

local function refresh_git()
  if not state.root then
    return
  end
  state.git_seq = state.git_seq + 1
  local seq = state.git_seq
  local root = state.root
  local git_root = vim.fs.root(root, ".git")
  if not git_root then
    state.git_status = {}
    state.git_ignored = {}
    return
  end
  git_root = norm_path(git_root)

  vim.system(
    { "git", "-C", root, "status", "--porcelain=v1", "-uall", "--ignored=matching", "-z" },
    { text = false },
    function(res)
      vim.schedule(function()
        if seq ~= state.git_seq or not M.is_open() or state.root ~= root then
          return
        end
        if res.code ~= 0 or not res.stdout then
          state.git_status = {}
          state.git_ignored = {}
          return
        end

        local status_map = {}
        local ignored_map = {}

        local function set_status(path, code)
          local cur = status_map[path]
          if not cur or GIT_META[code].prio > GIT_META[cur].prio then
            status_map[path] = code
          end
        end

        local records = vim.split(res.stdout, "\0", { plain = true })
        local idx = 1
        while idx <= #records do
          local rec = records[idx]
          idx = idx + 1
          if #rec >= 4 then
            local xy = rec:sub(1, 2)
            local raw_path = rec:sub(4)
            local x, y = xy:sub(1, 1), xy:sub(2, 2)
            if x == "R" or x == "C" or y == "R" or y == "C" then
              idx = idx + 1
            end
            if #raw_path > 1 and raw_path:sub(-1) == "/" then
              raw_path = raw_path:sub(1, -2)
            end
            local abs = vim.fs.normalize(join_path(git_root, raw_path))
            if #abs > 1 and abs:sub(-1) == "/" then
              abs = abs:sub(1, -2)
            end
            local kind = classify_git_xy(xy)
            if kind == "ignored" then
              ignored_map[abs] = true
            elseif GIT_META[kind] then
              set_status(abs, kind)
              -- Propagate dirty status up to parent directories
              local dir = vim.fs.dirname(abs)
              while dir and dir ~= "" do
                set_status(dir, kind)
                if dir == root or dir == git_root then
                  break
                end
                local parent = vim.fs.dirname(dir)
                if parent == dir then
                  break
                end
                dir = parent
              end
            end
          end
        end

        state.git_status = status_map
        state.git_ignored = ignored_map
        render()
      end)
    end
  )
end

local function refresh_all(preserve_path)
  state.dir_cache = {}
  render(preserve_path)
  refresh_git()
end

local function open_file(path, mode)
  close_preview()
  state.preview_enabled = false

  local target_win = find_target_win()
  if target_win and api.nvim_win_is_valid(target_win) then
    api.nvim_set_current_win(target_win)
  else
    vim.cmd("botright vsplit")
    state.prev_win = api.nvim_get_current_win()
  end

  local escaped = vim.fn.fnameescape(path)
  if mode == "split" then
    vim.cmd("split " .. escaped)
  elseif mode == "vsplit" then
    vim.cmd("vsplit " .. escaped)
  elseif mode == "tab" then
    vim.cmd("tabedit " .. escaped)
  else
    vim.cmd("edit " .. escaped)
  end
  state.prev_win = api.nvim_get_current_win()
end

local function action_open_or_toggle()
  local node = current_node()
  if not node then
    return
  end
  if node.is_dir then
    state.expanded[node.path] = not state.expanded[node.path]
    render(node.path)
  else
    open_file(node.path, "edit")
  end
end

local function action_collapse_or_parent()
  local node = current_node()
  if not node then
    return
  end
  if node.is_dir and node.expanded then
    state.expanded[node.path] = nil
    render(node.path)
  elseif node.parent and node.parent ~= state.root then
    focus_path(node.parent)
    if state.preview_enabled then
      update_preview()
    end
  else
    api.nvim_win_set_cursor(state.win, { 1, 0 })
  end
end

local function action_open_split(mode)
  local node = current_node()
  if not node or node.is_dir then
    return
  end
  open_file(node.path, mode)
end

local function target_dir_for_cursor()
  local node = current_node()
  if not node then
    return state.root
  end
  if node.is_dir then
    return node.path
  end
  return node.parent or state.root
end

local function lsp_rename_path(old_path, new_path)
  local params = {
    files = {
      {
        oldUri = vim.uri_from_fname(old_path),
        newUri = vim.uri_from_fname(new_path),
      },
    },
  }

  local clients = vim.lsp.get_clients()
  for _, client in ipairs(clients) do
    local supports_will = client.supports_method and client:supports_method("workspace/willRenameFiles")
    if supports_will then
      local resp = client:request_sync("workspace/willRenameFiles", params, 1000, 0)
      if resp and resp.result then
        pcall(vim.lsp.util.apply_workspace_edit, resp.result, client.offset_encoding or "utf-16")
      end
    end
  end

  local ok_rename, rename_err = uv.fs_rename(old_path, new_path)
  if not ok_rename then
    return false, rename_err
  end

  -- Update open buffers matching the renamed file or directory
  local old_prefix = old_path .. "/"
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_valid(buf) then
      local bname = api.nvim_buf_get_name(buf)
      if bname ~= "" then
        local bnorm = norm_path(bname)
        if bnorm == old_path then
          pcall(api.nvim_buf_set_name, buf, new_path)
        elseif vim.startswith(bnorm, old_prefix) then
          local updated = new_path .. bnorm:sub(#old_path + 1)
          pcall(api.nvim_buf_set_name, buf, updated)
        end
      end
    end
  end

  -- Update expanded state keys if a directory was renamed
  if state.expanded[old_path] then
    state.expanded[old_path] = nil
    state.expanded[new_path] = true
  end
  local new_expanded = {}
  for k, v in pairs(state.expanded) do
    if vim.startswith(k, old_prefix) then
      new_expanded[new_path .. k:sub(#old_path + 1)] = v
    else
      new_expanded[k] = v
    end
  end
  state.expanded = new_expanded

  for _, client in ipairs(clients) do
    local supports_did = client.supports_method and client:supports_method("workspace/didRenameFiles")
    if supports_did then
      pcall(function()
        client:notify("workspace/didRenameFiles", params)
      end)
    end
  end

  return true
end

local function wipe_matching_buffers(target_path)
  local ok_bufs, bufs_mod = pcall(require, "weld.bufs")
  local prefix = target_path .. "/"
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_valid(buf) and buf ~= state.buf and buf ~= state.preview_buf then
      local bname = api.nvim_buf_get_name(buf)
      if bname ~= "" then
        local bnorm = norm_path(bname)
        if bnorm == target_path or vim.startswith(bnorm, prefix) then
          if ok_bufs and bufs_mod.delete then
            pcall(bufs_mod.delete, { buf = buf, force = true, wipe = true })
          else
            pcall(api.nvim_buf_delete, buf, { force = true })
          end
        end
      end
    end
  end
end

local function copy_recursive(src, dst)
  local stat = uv.fs_stat(src)
  if not stat then
    return false, "source does not exist"
  end
  if stat.type == "directory" then
    if dst == src or vim.startswith(dst, src .. "/") then
      return false, "cannot copy directory into itself"
    end
    vim.fn.mkdir(dst, "p")
    local handle = uv.fs_scandir(src)
    if not handle then
      return true
    end
    while true do
      local name = uv.fs_scandir_next(handle)
      if not name then
        break
      end
      local ok, err = copy_recursive(join_path(src, name), join_path(dst, name))
      if not ok then
        return false, err
      end
    end
    return true
  else
    vim.fn.mkdir(vim.fs.dirname(dst), "p")
    local ok, err = uv.fs_copyfile(src, dst)
    if not ok then
      return false, err
    end
    return true
  end
end

local function create_entry(base_dir, input)
  if not input or vim.trim(input) == "" then
    return nil
  end
  local trimmed = vim.trim(input)
  local is_dir = vim.endswith(trimmed, "/")
  local clean = is_dir and trimmed:sub(1, -2) or trimmed
  if clean == "" then
    return nil
  end
  local target = vim.startswith(clean, "/") and clean or join_path(base_dir, clean)
  if is_dir then
    vim.fn.mkdir(target, "p")
  else
    vim.fn.mkdir(vim.fs.dirname(target), "p")
    if not uv.fs_stat(target) then
      local fd, err = uv.fs_open(target, "a", 420)
      if not fd then
        vim.notify("Failed to create file: " .. tostring(err), vim.log.levels.ERROR, { title = "weld" })
        return nil
      end
      uv.fs_close(fd)
    end
  end
  local final = norm_path(target)
  expand_ancestors(final)
  refresh_all(final)
  return final
end

local function action_create()
  local base_dir = target_dir_for_cursor()
  local rel_base = rel_to_root(base_dir)
  local prompt = string.format("Create in %s (trailing / for dir): ", rel_base)
  vim.ui.input({ prompt = prompt }, function(input)
    if not input or vim.trim(input) == "" then
      return
    end
    create_entry(base_dir, input)
  end)
end

local function action_rename()
  local node = current_node()
  if not node then
    return
  end
  vim.ui.input({ prompt = "Rename: ", default = node.name }, function(input)
    if not input or vim.trim(input) == "" then
      return
    end
    local trimmed = vim.trim(input)
    if trimmed == node.name then
      return
    end
    local new_path = join_path(node.parent, trimmed)
    if uv.fs_stat(new_path) then
      vim.notify("Destination already exists: " .. new_path, vim.log.levels.ERROR, { title = "weld" })
      return
    end
    vim.fn.mkdir(vim.fs.dirname(new_path), "p")
    local ok, err = lsp_rename_path(node.path, new_path)
    if not ok then
      vim.notify("Rename failed: " .. tostring(err), vim.log.levels.ERROR, { title = "weld" })
      return
    end
    local final = norm_path(new_path)
    expand_ancestors(final)
    refresh_all(final)
  end)
end

local function action_delete()
  local node = current_node()
  if not node then
    return
  end
  vim.ui.select({ "Yes, delete", "Cancel" }, {
    prompt = "Delete " .. node.name .. "?",
  }, function(choice)
    if choice ~= "Yes, delete" then
      return
    end
    local ok, err = pcall(vim.fs.rm, node.path, { recursive = true, force = true })
    if not ok then
      vim.notify("Delete failed: " .. tostring(err), vim.log.levels.ERROR, { title = "weld" })
      return
    end
    wipe_matching_buffers(node.path)
    state.expanded[node.path] = nil
    if state.clipboard and state.clipboard.path == node.path then
      state.clipboard = nil
    end
    refresh_all()
  end)
end

local function action_mark(mode)
  local node = current_node()
  if not node then
    return
  end
  state.clipboard = { mode = mode, path = node.path }
  render(node.path)
  vim.notify(
    string.format("%s: %s", mode == "cut" and "Cut" or "Copied", rel_to_root(node.path)),
    vim.log.levels.INFO,
    { title = "weld" }
  )
end

local function action_paste()
  if not state.clipboard then
    vim.notify("Explorer clipboard is empty", vim.log.levels.WARN, { title = "weld" })
    return
  end
  local src = state.clipboard.path
  if not uv.fs_stat(src) then
    state.clipboard = nil
    vim.notify("Clipboard source no longer exists", vim.log.levels.WARN, { title = "weld" })
    return
  end

  local dst_dir = target_dir_for_cursor()
  local name = vim.fs.basename(src)
  local dst = join_path(dst_dir, name)

  if dst == src then
    vim.notify("Source and destination are identical", vim.log.levels.WARN, { title = "weld" })
    return
  end
  if uv.fs_stat(dst) then
    vim.notify("Destination already exists: " .. rel_to_root(dst), vim.log.levels.ERROR, { title = "weld" })
    return
  end

  if state.clipboard.mode == "cut" then
    local ok, err = lsp_rename_path(src, dst)
    if not ok then
      vim.notify("Move failed: " .. tostring(err), vim.log.levels.ERROR, { title = "weld" })
      return
    end
    state.clipboard = nil
  else
    local ok, err = copy_recursive(src, dst)
    if not ok then
      vim.notify("Copy failed: " .. tostring(err), vim.log.levels.ERROR, { title = "weld" })
      return
    end
  end

  local final = norm_path(dst)
  expand_ancestors(final)
  refresh_all(final)
end

local function action_yank_relpath()
  local node = current_node()
  local path = node and node.path or state.root
  if not path then
    return
  end
  local rel = rel_to_root(path)
  pcall(vim.fn.setreg, "+", rel)
  pcall(vim.fn.setreg, '"', rel)
  vim.notify("Copied path: " .. rel, vim.log.levels.INFO, { title = "weld" })
end

local function action_toggle_preview()
  state.preview_enabled = not state.preview_enabled
  if state.preview_enabled then
    state.preview_path = nil
    update_preview()
  else
    close_preview()
  end
end

local function action_toggle_hidden()
  state.show_hidden = not state.show_hidden
  render()
end

local function action_toggle_ignored()
  state.show_ignored = not state.show_ignored
  render()
end

local function bind_buffer_keymaps(buf)
  local function map(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buf, silent = true, nowait = true, desc = desc })
  end

  map("<CR>", action_open_or_toggle, "Explorer: Open or toggle")
  map("l", action_open_or_toggle, "Explorer: Open or toggle")
  map("h", action_collapse_or_parent, "Explorer: Collapse or parent")
  map("s", function()
    action_open_split("split")
  end, "Explorer: Open horizontal split")
  map("v", function()
    action_open_split("vsplit")
  end, "Explorer: Open vertical split")
  map("t", function()
    action_open_split("tab")
  end, "Explorer: Open in new tab")
  map("a", action_create, "Explorer: Create file or directory")
  map("r", action_rename, "Explorer: Rename")
  map("d", action_delete, "Explorer: Delete")
  map("y", function()
    action_mark("copy")
  end, "Explorer: Mark for copy")
  map("x", function()
    action_mark("cut")
  end, "Explorer: Mark for cut")
  map("p", action_paste, "Explorer: Paste")
  map("Y", action_yank_relpath, "Explorer: Copy relative path")
  map("P", action_toggle_preview, "Explorer: Toggle preview")
  map("H", action_toggle_hidden, "Explorer: Toggle hidden files")
  map("I", action_toggle_ignored, "Explorer: Toggle ignored files")
  map("R", function()
    refresh_all()
  end, "Explorer: Refresh")
  map("q", M.close, "Explorer: Close")
  map("<Esc>", M.close, "Explorer: Close")
end

function M.is_open()
  return state.win ~= nil and api.nvim_win_is_valid(state.win) and state.buf ~= nil and api.nvim_buf_is_valid(state.buf)
end

function M.close()
  close_preview()
  state.preview_enabled = false
  state.git_seq = state.git_seq + 1

  api.nvim_clear_autocmds({ group = AUGROUP_WIN })

  local win = state.win
  local buf = state.buf
  state.win = nil
  state.buf = nil

  if win and api.nvim_win_is_valid(win) then
    local wins = api.nvim_tabpage_list_wins(0)
    local normal_count = 0
    for _, w in ipairs(wins) do
      local cfg = api.nvim_win_get_config(w)
      if (cfg.relative or "") == "" then
        normal_count = normal_count + 1
      end
    end
    if normal_count > 1 then
      pcall(api.nvim_win_close, win, true)
    else
      local empty = api.nvim_create_buf(true, false)
      pcall(api.nvim_win_set_buf, win, empty)
    end
  end

  if buf and api.nvim_buf_is_valid(buf) then
    pcall(api.nvim_buf_delete, buf, { force = true })
  end

  if state.prev_win and api.nvim_win_is_valid(state.prev_win) then
    pcall(api.nvim_set_current_win, state.prev_win)
  end
end

function M.open(opts)
  opts = opts or {}
  setup_highlights()

  local cur_win = api.nvim_get_current_win()
  local reveal_path = opts.reveal
  if is_normal_win(cur_win) then
    state.prev_win = cur_win
    if reveal_path == nil then
      local bname = api.nvim_buf_get_name(api.nvim_win_get_buf(cur_win))
      if bname ~= "" then
        reveal_path = bname
      end
    end
  end

  local root = opts.root
  if not root or root == "" then
    local ok_root, root_mod = pcall(require, "weld.root")
    root = (ok_root and root_mod.get()) or uv.cwd()
  end
  root = norm_path(root)

  if M.is_open() then
    if state.root ~= root then
      state.root = root
      state.expanded = {}
      state.dir_cache = {}
      state.git_status = {}
      state.git_ignored = {}
    end
    api.nvim_set_current_win(state.win)
    if reveal_path and reveal_path ~= "" then
      expand_ancestors(reveal_path)
    end
    refresh_all(reveal_path)
    return state.win
  end

  state.root = root
  state.dir_cache = {}

  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].buflisted = false
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "weld_explorer"
  vim.bo[buf].modifiable = false
  pcall(api.nvim_buf_set_name, buf, "weld://explorer")

  vim.cmd("topleft vertical " .. tostring(opts.width or state.width) .. "split")
  local win = api.nvim_get_current_win()
  api.nvim_win_set_buf(win, buf)

  local wo = vim.wo[win]
  wo.winfixwidth = true
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.cursorline = true
  wo.wrap = false
  wo.foldcolumn = "0"
  wo.colorcolumn = ""
  wo.spell = false
  wo.list = false
  wo.fillchars = "eob: "
  wo.winhighlight = "CursorLine:WeldPickerSelection"

  state.win = win
  state.buf = buf

  bind_buffer_keymaps(buf)

  api.nvim_clear_autocmds({ group = AUGROUP_WIN })
  api.nvim_create_autocmd("CursorMoved", {
    group = AUGROUP_WIN,
    buffer = buf,
    callback = function()
      if state.preview_enabled then
        update_preview()
      end
    end,
  })
  api.nvim_create_autocmd("WinLeave", {
    group = AUGROUP_WIN,
    buffer = buf,
    callback = function()
      if state.preview_enabled or state.preview_win then
        close_preview()
        state.preview_enabled = false
      end
    end,
  })
  api.nvim_create_autocmd({ "WinClosed", "BufWipeout" }, {
    group = AUGROUP_WIN,
    buffer = buf,
    once = true,
    callback = function()
      close_preview()
      state.preview_enabled = false
      state.win = nil
      state.buf = nil
    end,
  })

  if reveal_path and reveal_path ~= "" then
    expand_ancestors(reveal_path)
  end

  render(reveal_path)
  refresh_git()

  return win
end

function M.toggle(opts)
  opts = opts or {}
  if M.is_open() then
    local in_explorer = api.nvim_get_current_win() == state.win
    if not in_explorer and opts.root and norm_path(opts.root) ~= state.root then
      return M.open(opts)
    end
    M.close()
    return nil
  end
  return M.open(opts)
end

-- Internal helpers exposed for verification/testing without cluttering user workflows
M._internal = {
  state = state,
  create_entry = create_entry,
  lsp_rename_path = lsp_rename_path,
  wipe_matching_buffers = wipe_matching_buffers,
  refresh_all = refresh_all,
  toggle_preview = action_toggle_preview,
}

function M.setup(opts)
  opts = opts or {}
  if opts.width then
    state.width = opts.width
  end
  if opts.show_hidden ~= nil then
    state.show_hidden = opts.show_hidden
  end
  if opts.show_ignored ~= nil then
    state.show_ignored = opts.show_ignored
  end

  -- Disable netrw hijack gracefully
  vim.g.loaded_netrw = 1
  vim.g.loaded_netrwPlugin = 1

  setup_highlights()

  api.nvim_clear_autocmds({ group = AUGROUP_GLOBAL })

  api.nvim_create_autocmd("ColorScheme", {
    group = AUGROUP_GLOBAL,
    callback = setup_highlights,
  })

  -- Auto-close explorer sidebar when the last normal editor window quits (:q)
  api.nvim_create_autocmd("QuitPre", {
    group = AUGROUP_GLOBAL,
    callback = function()
      if not M.is_open() then
        return
      end
      local cur = api.nvim_get_current_win()
      if cur == state.win then
        return
      end
      local normal_others = 0
      for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
        if w ~= state.win and w ~= cur and is_normal_win(w) then
          normal_others = normal_others + 1
        end
      end
      if normal_others == 0 then
        pcall(api.nvim_win_close, state.win, true)
      end
    end,
  })

  -- Open explorer when entering a directory buffer
  api.nvim_create_autocmd("BufEnter", {
    group = AUGROUP_GLOBAL,
    callback = function(ev)
      if state.hijacking then
        return
      end
      local buf = ev.buf
      if not api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then
        return
      end
      local name = api.nvim_buf_get_name(buf)
      if name == "" or vim.fn.isdirectory(name) ~= 1 then
        return
      end
      state.hijacking = true
      local dir = norm_path(name)
      vim.schedule(function()
        local empty = api.nvim_create_buf(true, false)
        local win = api.nvim_get_current_win()
        if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
          api.nvim_win_set_buf(win, empty)
        end
        if api.nvim_buf_is_valid(buf) then
          pcall(api.nvim_buf_delete, buf, { force = true })
        end
        M.open({ root = dir, reveal = "" })
        state.hijacking = false
      end)
    end,
  })

  api.nvim_create_user_command("WeldExplorer", function(cmd_opts)
    local arg = cmd_opts.args
    if arg and arg ~= "" then
      M.open({ root = vim.fn.fnamemodify(arg, ":p") })
    else
      M.toggle()
    end
  end, { nargs = "?", complete = "dir", desc = "Open or toggle weld file explorer" })

  local map = vim.keymap.set
  map("n", "<leader>e", function()
    if M.is_open() and api.nvim_get_current_win() == state.win then
      M.close()
      return
    end
    local target_buf = (state.prev_win and api.nvim_win_is_valid(state.prev_win)) and api.nvim_win_get_buf(state.prev_win) or 0
    local ok_root, root_mod = pcall(require, "weld.root")
    local root = (ok_root and root_mod.get({ buf = is_normal_win(api.nvim_get_current_win()) and 0 or target_buf })) or uv.cwd()
    M.toggle({ root = root })
  end, { desc = "Toggle File Explorer (root)" })

  map("n", "<leader>E", function()
    M.toggle({ root = uv.cwd() })
  end, { desc = "Toggle File Explorer (cwd)" })

  state.setup_done = true
  return M
end

return M
