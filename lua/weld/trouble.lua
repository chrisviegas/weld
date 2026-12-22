-- Unified Problems/Quickfix/Loclist/TODO bottom panel + live TODO extmark highlighting.
local M = {}

local NS_TODO = vim.api.nvim_create_namespace("weld_todo_hl")
local NS_PANEL = vim.api.nvim_create_namespace("weld_trouble_panel")

local MAX_TODO_LINES = 5000
local TODO_DEBOUNCE_MS = 120

local TODO_ALL_REGEX = [[\b(TODO|FIXME|FIX|BUG|HACK|WARN|WARNING|NOTE|PERF)\s*(\([^)]*\))?:]]
local TODO_FIX_REGEX = [[\b(TODO|FIX|FIXME)\s*(\([^)]*\))?:]]

local KEYWORD_META = {
  FIX = { hl = "WeldTodoFix", text_hl = "WeldTodoFixText", icon = " " },
  FIXME = { hl = "WeldTodoFix", text_hl = "WeldTodoFixText", icon = " " },
  BUG = { hl = "WeldTodoFix", text_hl = "WeldTodoFixText", icon = " " },
  TODO = { hl = "WeldTodoTodo", text_hl = "WeldTodoTodoText", icon = " " },
  HACK = { hl = "WeldTodoHack", text_hl = "WeldTodoHackText", icon = " " },
  WARN = { hl = "WeldTodoWarn", text_hl = "WeldTodoWarnText", icon = " " },
  WARNING = { hl = "WeldTodoWarn", text_hl = "WeldTodoWarnText", icon = " " },
  NOTE = { hl = "WeldTodoNote", text_hl = "WeldTodoNoteText", icon = " " },
  PERF = { hl = "WeldTodoPerf", text_hl = "WeldTodoPerfText", icon = " " },
}

local SEVERITY_META = {
  [vim.diagnostic.severity.ERROR] = { icon = " ", hl = "DiagnosticError" },
  [vim.diagnostic.severity.WARN] = { icon = " ", hl = "DiagnosticWarn" },
  [vim.diagnostic.severity.INFO] = { icon = " ", hl = "DiagnosticInfo" },
  [vim.diagnostic.severity.HINT] = { icon = " ", hl = "DiagnosticHint" },
}

local SKIP_FILETYPES = {
  weld_trouble = true,
  weld_harpoon = true,
  weld_picker_prompt = true,
  weld_picker_results = true,
  weld_picker_preview = true,
}

local todo_timers = {}

local panel = {
  win = nil,
  buf = nil,
  mode = nil,
  opts = {},
  source_win = nil,
  source_buf = nil,
  augroup = nil,
  active_job_id = nil,
  gen = 0,
  collapsed = {},
  line_map = {}, -- 1-based line -> { kind = "group", file = ... } | { kind = "item", item = ... }
  items = {},
  loading = false,
  status = nil,
}

local function get_root(opts)
  opts = opts or {}
  if opts.root and opts.root ~= "" then
    return vim.fs.normalize(opts.root)
  end
  local ok, root_mod = pcall(require, "weld.root")
  if ok and type(root_mod.get) == "function" then
    local r = root_mod.get()
    if r and r ~= "" then
      return vim.fs.normalize(r)
    end
  end
  return vim.fs.normalize(vim.uv.cwd() or vim.fn.getcwd())
end

local function rel_path(path, root)
  if not path or path == "" then
    return "[No Name]"
  end
  local norm = vim.fs.normalize(path)
  local prefix = root:sub(-1) == "/" and root or (root .. "/")
  if vim.startswith(norm, prefix) then
    return norm:sub(#prefix + 1)
  end
  return vim.fn.fnamemodify(norm, ":~:.")
end

local function setup_highlights()
  local p = {
    background = "#141415",
    color1 = "#d8647e",
    color2 = "#7fa563",
    color3 = "#f3be7c",
    color4 = "#6e94b2",
    color5 = "#bb9dbd",
    color6 = "#aeaed1",
  }
  local ok, theme = pcall(require, "weld.theme")
  if ok and type(theme.palette) == "function" then
    local pal = theme.palette()
    if type(pal) == "table" then
      p = vim.tbl_extend("force", p, pal)
    end
  end

  local pill_fg = p.background
  local defs = {
    WeldTodoFix = { fg = pill_fg, bg = p.color1, bold = true },
    WeldTodoFixText = { fg = p.color1 },
    WeldTodoTodo = { fg = pill_fg, bg = p.color4, bold = true },
    WeldTodoTodoText = { fg = p.color4 },
    WeldTodoHack = { fg = pill_fg, bg = p.color3, bold = true },
    WeldTodoHackText = { fg = p.color3 },
    WeldTodoWarn = { fg = pill_fg, bg = p.color3, bold = true },
    WeldTodoWarnText = { fg = p.color3 },
    WeldTodoNote = { fg = pill_fg, bg = p.color6, bold = true },
    WeldTodoNoteText = { fg = p.color6 },
    WeldTodoPerf = { fg = pill_fg, bg = p.color5, bold = true },
    WeldTodoPerfText = { fg = p.color5 },
  }

  for name, spec in pairs(defs) do
    pcall(vim.api.nvim_set_hl, 0, name, spec)
  end
end

-- Find TODO keyword match on a single line.
-- Returns: start_col_0, end_col_0 (exclusive, covering keyword+colon), keyword
local function find_todo_in_line(line)
  local pos = 1
  local len = #line
  while pos <= len do
    local s, e, kw = line:find("([A-Z]+)%s*%(?[^:)]*%)?:", pos)
    if not s then
      return nil
    end
    local meta = KEYWORD_META[kw]
    if meta then
      local prev_char = s > 1 and line:sub(s - 1, s - 1) or ""
      if prev_char == "" or not prev_char:match("[%w_]") then
        return s - 1, e, kw, meta
      end
    end
    pos = s + 1
  end
  return nil
end

local function stop_todo_timer(buf)
  local t = todo_timers[buf]
  if t then
    todo_timers[buf] = nil
    pcall(function()
      if not t:is_closing() then
        t:stop()
        t:close()
      end
    end)
  end
end

local function is_in_comment(buf, row, col)
  local ts_active = vim.treesitter.highlighter and vim.treesitter.highlighter.active[buf] ~= nil
  if ts_active then
    local ok, captures = pcall(vim.treesitter.get_captures_at_pos, buf, row, col)
    if ok and type(captures) == "table" then
      for _, cap in ipairs(captures) do
        if type(cap.capture) == "string" and cap.capture:lower():find("comment", 1, true) then
          return true
        end
      end
      return false
    end
  end
  local syn = vim.bo[buf].syntax
  if syn and syn ~= "" then
    local ok_syn, in_comment = pcall(function()
      return vim.api.nvim_buf_call(buf, function()
        local stack = vim.fn.synstack(row + 1, col + 1)
        if type(stack) == "table" and #stack > 0 then
          for _, id in ipairs(stack) do
            local name = vim.fn.synIDattr(id, "name")
            if type(name) == "string" and name:lower():find("comment", 1, true) then
              return true
            end
          end
          return false
        end
        local name = vim.fn.synIDattr(vim.fn.synID(row + 1, col + 1, 1), "name")
        return type(name) == "string" and name:lower():find("comment", 1, true) ~= nil
      end)
    end)
    if ok_syn then
      return in_comment == true
    end
  end
  return true
end

function M.highlight_buf(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) or not vim.api.nvim_buf_is_loaded(buf) then
    return
  end
  if vim.bo[buf].buftype ~= "" or SKIP_FILETYPES[vim.bo[buf].filetype] then
    return
  end

  vim.api.nvim_buf_clear_namespace(buf, NS_TODO, 0, -1)

  local count = vim.api.nvim_buf_line_count(buf)
  if count > MAX_TODO_LINES then
    return
  end

  local lines = vim.api.nvim_buf_get_lines(buf, 0, count, false)
  local ok_scan, hits = pcall(require("weld.bridge").scan_todos, table.concat(lines, "\n"))
  if not ok_scan or type(hits) ~= "table" or #hits == 0 then
    return
  end
  if vim.treesitter.highlighter and vim.treesitter.highlighter.active[buf] ~= nil then
    pcall(function()
      local parser = vim.treesitter.get_parser(buf)
      if parser then
        parser:parse()
      end
    end)
  end
  for _, h in ipairs(hits) do
    local meta = KEYWORD_META[h.tag]
    if meta and is_in_comment(buf, h.line, h.col) then
      local line = lines[h.line + 1] or ""
      pcall(vim.api.nvim_buf_set_extmark, buf, NS_TODO, h.line, h.col, {
        end_col = h.end_col,
        hl_group = meta.hl,
        priority = 200,
      })
      if h.end_col < #line then
        pcall(vim.api.nvim_buf_set_extmark, buf, NS_TODO, h.line, h.end_col, {
          end_col = #line,
          hl_group = meta.text_hl,
          priority = 199,
        })
      end
    end
  end
end

local function schedule_highlight_buf(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return
  end
  stop_todo_timer(buf)
  local timer = vim.uv.new_timer()
  todo_timers[buf] = timer
  timer:start(TODO_DEBOUNCE_MS, 0, vim.schedule_wrap(function()
    stop_todo_timer(buf)
    M.highlight_buf(buf)
  end))
end

local function jump_todo(direction)
  local buf = vim.api.nvim_get_current_buf()
  local win = vim.api.nvim_get_current_win()
  local count = vim.api.nvim_buf_line_count(buf)
  if count == 0 then
    return false
  end

  local cur_row = vim.api.nvim_win_get_cursor(win)[1]
  local lines = vim.api.nvim_buf_get_lines(buf, 0, math.min(count, MAX_TODO_LINES), false)
  local n = #lines

  for step = 1, n do
    local idx
    if direction > 0 then
      idx = ((cur_row - 1 + step) % n) + 1
    else
      idx = ((cur_row - 1 - step) % n) + 1
    end
    local s0 = find_todo_in_line(lines[idx])
    if s0 then
      vim.api.nvim_win_set_cursor(win, { idx, s0 })
      pcall(vim.cmd, "normal! zz")
      return true
    end
  end

  vim.notify("No TODO comments in buffer", vim.log.levels.INFO, { title = "Todo" })
  return false
end

function M.jump_next_todo()
  return jump_todo(1)
end

function M.jump_prev_todo()
  return jump_todo(-1)
end

-- Panel helpers
local function cancel_panel_job()
  if panel.active_job_id then
    pcall(function()
      require("weld.bridge").cancel(panel.active_job_id)
    end)
    panel.active_job_id = nil
  end
end

local function is_panel_open()
  return panel.win ~= nil and vim.api.nvim_win_is_valid(panel.win) and panel.buf ~= nil and vim.api.nvim_buf_is_valid(panel.buf)
end

local function find_editor_win()
  if panel.source_win and vim.api.nvim_win_is_valid(panel.source_win) and panel.source_win ~= panel.win then
    local cfg = vim.api.nvim_win_get_config(panel.source_win)
    if not cfg or cfg.relative == "" then
      return panel.source_win
    end
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if win ~= panel.win and vim.api.nvim_win_is_valid(win) then
      local cfg = vim.api.nvim_win_get_config(win)
      if not cfg or cfg.relative == "" then
        return win
      end
    end
  end
  return nil
end

local function mode_title(mode, opts)
  if opts and opts.title then
    return opts.title
  end
  local titles = {
    diagnostics = "Diagnostics",
    buffer_diagnostics = "Buffer Diagnostics",
    quickfix = "Quickfix",
    loclist = "Location List",
    todo = (opts and opts.filter == "fix") and "Todo/Fix/Fixme" or "Todo",
  }
  return titles[mode] or mode
end

local function render_panel()
  if not is_panel_open() then
    return
  end

  local buf = panel.buf
  local win = panel.win
  local root = get_root(panel.opts)
  local lines = {}
  local hls = {}
  local line_map = {}

  local title = mode_title(panel.mode, panel.opts)
  local header_status = panel.loading and " (searching...)" or string.format(" (%d)", #panel.items)
  if panel.status then
    header_status = " (" .. panel.status .. ")"
  end

  pcall(function()
    vim.wo[win].winbar = string.format(" %%#FloatTitle# %s %%#Comment#%s %%= q close · r refresh ", title, header_status)
  end)

  if panel.loading and #panel.items == 0 then
    lines[1] = "  Searching..."
    hls[#hls + 1] = { 0, 0, #lines[1], "Comment" }
  elseif #panel.items == 0 then
    lines[1] = panel.status and ("  " .. panel.status) or ("  No items for " .. title)
    hls[#hls + 1] = { 0, 0, #lines[1], "Comment" }
  else
    -- Group items by file preserving order
    local groups = {}
    local group_idx = {}
    for _, item in ipairs(panel.items) do
      local key = item.file or "[No Name]"
      local g = group_idx[key]
      if not g then
        g = { file = key, display = rel_path(key, root), items = {} }
        group_idx[key] = g
        groups[#groups + 1] = g
      end
      g.items[#g.items + 1] = item
    end

    local ok_ic, ic = pcall(require, "weld.icons")
    for _, g in ipairs(groups) do
      local collapsed = panel.collapsed[g.file] == true
      local chev = collapsed and " " or " "
      local fglyph, fhl = "󰈙", "Directory"
      if ok_ic then
        fglyph, fhl = ic.file(g.file)
      end
      local icon_part = fglyph .. " "
      local count_str = string.format(" (%d)", #g.items)
      local gline = " " .. chev .. icon_part .. g.display .. count_str
      local row_idx = #lines
      lines[#lines + 1] = gline
      line_map[#lines] = { kind = "group", file = g.file }

      hls[#hls + 1] = { row_idx, 1, 1 + #chev, "Comment" }
      hls[#hls + 1] = { row_idx, 1 + #chev, 1 + #chev + #icon_part, fhl }
      hls[#hls + 1] = { row_idx, 1 + #chev + #icon_part, 1 + #chev + #icon_part + #g.display, "Directory" }
      hls[#hls + 1] = { row_idx, #gline - #count_str, #gline, "Comment" }

      if not collapsed then
        for _, item in ipairs(g.items) do
          local icon = item.icon or "• "
          local icon_hl = item.icon_hl or "Comment"
          local msg = (item.text or ""):gsub("[\r\n]+", " "):gsub("^%s+", "")
          local src = (item.source and item.source ~= "") and (" [" .. item.source .. "]") or ""
          local loc = string.format(" %d:%d", item.lnum or 1, item.col or 1)

          local prefix = "   " .. icon
          local line_str = prefix .. msg .. src .. loc
          local irow = #lines
          lines[#lines + 1] = line_str
          line_map[#lines] = { kind = "item", item = item }

          hls[#hls + 1] = { irow, 3, #prefix, icon_hl }
          if item.msg_hl then
            hls[#hls + 1] = { irow, #prefix, #prefix + #msg, item.msg_hl }
          end
          if #src > 0 then
            local src_start = #prefix + #msg
            hls[#hls + 1] = { irow, src_start, src_start + #src, "Comment" }
          end
          hls[#hls + 1] = { irow, #line_str - #loc, #line_str, "LineNr" }
        end
      end
    end
  end

  panel.line_map = line_map

  local cur_line = 1
  if vim.api.nvim_win_is_valid(win) then
    cur_line = vim.api.nvim_win_get_cursor(win)[1]
  end

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(buf, NS_PANEL, 0, -1)
  for _, hl in ipairs(hls) do
    pcall(vim.api.nvim_buf_set_extmark, buf, NS_PANEL, hl[1], hl[2], {
      end_col = hl[3],
      hl_group = hl[4],
    })
  end

  if vim.api.nvim_win_is_valid(win) then
    local clamped = math.max(1, math.min(cur_line, #lines))
    pcall(vim.api.nvim_win_set_cursor, win, { clamped, 0 })
  end
end

local function collect_diagnostics(bufnr)
  local diags = vim.diagnostic.get(bufnr)
  table.sort(diags, function(a, b)
    if a.bufnr ~= b.bufnr then
      return (a.bufnr or 0) < (b.bufnr or 0)
    end
    if a.severity ~= b.severity then
      return (a.severity or 4) < (b.severity or 4)
    end
    if a.lnum ~= b.lnum then
      return (a.lnum or 0) < (b.lnum or 0)
    end
    return (a.col or 0) < (b.col or 0)
  end)

  local items = {}
  for _, d in ipairs(diags) do
    local meta = SEVERITY_META[d.severity] or SEVERITY_META[vim.diagnostic.severity.INFO]
    local fname = (d.bufnr and vim.api.nvim_buf_is_valid(d.bufnr)) and vim.api.nvim_buf_get_name(d.bufnr) or ""
    items[#items + 1] = {
      file = fname ~= "" and vim.fs.normalize(fname) or string.format("[Buffer %d]", d.bufnr or 0),
      bufnr = d.bufnr,
      lnum = (d.lnum or 0) + 1,
      col = (d.col or 0) + 1,
      text = d.message or "",
      source = d.source,
      icon = meta.icon,
      icon_hl = meta.hl,
    }
  end
  return items
end

local function collect_qf_items(list)
  local items = {}
  local type_map = {
    E = SEVERITY_META[vim.diagnostic.severity.ERROR],
    W = SEVERITY_META[vim.diagnostic.severity.WARN],
    I = SEVERITY_META[vim.diagnostic.severity.INFO],
    N = SEVERITY_META[vim.diagnostic.severity.HINT],
  }
  for _, entry in ipairs(list or {}) do
    local fname = entry.filename
    if (not fname or fname == "") and entry.bufnr and entry.bufnr > 0 and vim.api.nvim_buf_is_valid(entry.bufnr) then
      fname = vim.api.nvim_buf_get_name(entry.bufnr)
    end
    local meta = type_map[(entry.type or ""):upper()] or SEVERITY_META[vim.diagnostic.severity.INFO]
    items[#items + 1] = {
      file = (fname and fname ~= "") and vim.fs.normalize(fname) or "[No Name]",
      bufnr = entry.bufnr and entry.bufnr > 0 and entry.bufnr or nil,
      lnum = math.max(1, entry.lnum or 1),
      col = math.max(1, entry.col or 1),
      text = entry.text or "",
      source = entry.module ~= "" and entry.module or nil,
      icon = meta.icon,
      icon_hl = meta.hl,
    }
  end
  return items
end

local function refresh_panel()
  if not is_panel_open() then
    return
  end

  cancel_panel_job()
  panel.gen = panel.gen + 1
  local gen = panel.gen
  panel.status = nil

  if panel.mode == "diagnostics" then
    panel.loading = false
    panel.items = collect_diagnostics(nil)
    render_panel()
  elseif panel.mode == "buffer_diagnostics" then
    panel.loading = false
    local target_buf = panel.source_buf
    if not target_buf or not vim.api.nvim_buf_is_valid(target_buf) then
      local ewin = find_editor_win()
      target_buf = ewin and vim.api.nvim_win_get_buf(ewin) or nil
    end
    panel.items = target_buf and collect_diagnostics(target_buf) or {}
    render_panel()
  elseif panel.mode == "quickfix" then
    panel.loading = false
    panel.items = collect_qf_items(vim.fn.getqflist())
    render_panel()
  elseif panel.mode == "loclist" then
    panel.loading = false
    local ewin = find_editor_win() or 0
    panel.items = collect_qf_items(vim.fn.getloclist(ewin))
    render_panel()
  elseif panel.mode == "todo" then
    local root = get_root(panel.opts)
    local pattern = (panel.opts and panel.opts.filter == "fix") and TODO_FIX_REGEX or TODO_ALL_REGEX
    panel.loading = true
    panel.items = {}
    render_panel()

    local bridge = require("weld.bridge")
    panel.active_job_id = bridge.submit_grep(root, pattern, 1000, function(ev)
      if panel.gen ~= gen or not is_panel_open() then
        return
      end
      panel.active_job_id = nil
      panel.loading = false

      if not ev.ok then
        panel.status = ev.error or "grep error"
        panel.items = {}
        render_panel()
        return
      end
      if ev.cancelled then
        return
      end

      local matches = ev.matches or {}
      local items = {}
      for i = 1, #matches do
        local m = matches[i]
        local text = (m.text or ""):gsub("[\r\n]+", " ")
        local _, _, kw, meta = find_todo_in_line(text)
        items[#items + 1] = {
          file = vim.fs.normalize(root .. "/" .. (m.path or "")),
          lnum = m.line or 1,
          col = m.column or 1,
          text = text,
          source = kw or "TODO",
          icon = meta and meta.icon or " ",
          icon_hl = meta and meta.hl or "WeldTodoTodo",
          msg_hl = meta and meta.text_hl or nil,
        }
      end

      panel.items = items
      render_panel()
    end)
  end
end

local function open_item(action, close_after)
  if not is_panel_open() then
    return
  end

  local cur_line = vim.api.nvim_win_get_cursor(panel.win)[1]
  local entry = panel.line_map[cur_line]
  if not entry then
    return
  end

  if entry.kind == "group" then
    panel.collapsed[entry.file] = not panel.collapsed[entry.file]
    render_panel()
    return
  end

  local item = entry.item
  if not item then
    return
  end

  local target_win = find_editor_win()
  if close_after then
    M.close()
  end

  if target_win and vim.api.nvim_win_is_valid(target_win) then
    pcall(vim.api.nvim_set_current_win, target_win)
  end

  if action == "split" then
    vim.cmd("split")
  elseif action == "vsplit" then
    vim.cmd("vsplit")
  end

  if item.bufnr and vim.api.nvim_buf_is_valid(item.bufnr) then
    pcall(vim.api.nvim_set_current_buf, item.bufnr)
  elseif item.file and item.file ~= "" and not vim.startswith(item.file, "[") then
    pcall(vim.cmd.edit, vim.fn.fnameescape(item.file))
  end

  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_win_get_buf(win)
  local max_line = math.max(1, vim.api.nvim_buf_line_count(buf))
  local lnum = math.max(1, math.min(item.lnum or 1, max_line))
  local line = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
  local col = math.max(0, math.min((item.col or 1) - 1, #line))
  pcall(vim.api.nvim_win_set_cursor, win, { lnum, col })
end

function M.close()
  cancel_panel_job()
  panel.gen = panel.gen + 1

  if panel.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, panel.augroup)
    panel.augroup = nil
  end

  local restore_win = panel.source_win
  if panel.win and vim.api.nvim_win_is_valid(panel.win) then
    pcall(vim.api.nvim_win_close, panel.win, true)
  end
  panel.win = nil

  if panel.buf and vim.api.nvim_buf_is_valid(panel.buf) then
    pcall(vim.api.nvim_buf_delete, panel.buf, { force = true })
  end
  panel.buf = nil
  panel.mode = nil
  panel.opts = {}
  panel.items = {}
  panel.line_map = {}
  panel.loading = false
  panel.status = nil
  panel.source_win = nil
  panel.source_buf = nil

  if restore_win and vim.api.nvim_win_is_valid(restore_win) then
    pcall(vim.api.nvim_set_current_win, restore_win)
  end
end

function M.open(mode, opts)
  mode = mode or "diagnostics"
  opts = opts or {}

  if not is_panel_open() then
    panel.source_win = vim.api.nvim_get_current_win()
    panel.source_buf = vim.api.nvim_get_current_buf()

    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].swapfile = false
    vim.bo[buf].buflisted = false
    vim.bo[buf].filetype = "weld_trouble"
    vim.bo[buf].modifiable = false

    vim.cmd("botright 12split")
    local win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)

    vim.wo[win].winfixheight = true
    vim.wo[win].cursorline = true
    vim.wo[win].wrap = false
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].signcolumn = "no"
    vim.wo[win].foldcolumn = "0"
    vim.wo[win].spell = false
    vim.wo[win].winhighlight = "CursorLine:WeldPickerSelection"

    panel.win = win
    panel.buf = buf
    panel.collapsed = {}

    local map_opts = { buffer = buf, nowait = true, silent = true }
    vim.keymap.set("n", "<CR>", function() open_item("edit", false) end, map_opts)
    vim.keymap.set("n", "o", function() open_item("edit", true) end, map_opts)
    vim.keymap.set("n", "s", function() open_item("split", false) end, map_opts)
    vim.keymap.set("n", "v", function() open_item("vsplit", false) end, map_opts)
    vim.keymap.set("n", "r", refresh_panel, map_opts)
    vim.keymap.set("n", "q", M.close, map_opts)
    vim.keymap.set("n", "<Esc>", M.close, map_opts)

    local augroup = vim.api.nvim_create_augroup("WeldTroublePanel_" .. tostring(buf), { clear = true })
    panel.augroup = augroup

    vim.api.nvim_create_autocmd("DiagnosticChanged", {
      group = augroup,
      callback = function()
        if is_panel_open() and (panel.mode == "diagnostics" or panel.mode == "buffer_diagnostics") then
          refresh_panel()
        end
      end,
    })

    vim.api.nvim_create_autocmd("WinClosed", {
      group = augroup,
      pattern = tostring(win),
      once = true,
      callback = function()
        if panel.win == win then
          M.close()
        end
      end,
    })
  else
    pcall(vim.api.nvim_set_current_win, panel.win)
  end

  panel.mode = mode
  panel.opts = opts
  refresh_panel()
  return panel.win
end

function M.toggle(mode, opts)
  mode = mode or "diagnostics"
  opts = opts or {}
  local same_filter = (panel.opts and panel.opts.filter) == opts.filter
  if is_panel_open() and panel.mode == mode and same_filter then
    M.close()
    return false
  end
  M.open(mode, opts)
  return true
end

-- Picker integration for workspace TODOs via Rust bridge.submit_grep
function M.pick_todos(opts)
  opts = opts or {}
  local root = get_root(opts)
  local pattern = opts.filter == "fix" and TODO_FIX_REGEX or TODO_ALL_REGEX
  local title = opts.title or (opts.filter == "fix" and "Todo/Fix/Fixme" or "Todo")
  local max_results = opts.max_results or 2000

  local ui = require("weld.picker.ui")
  local bridge = require("weld.bridge")

  return ui.open({
    title = title,
    root = root,
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      session:set_loading(true)
      local gen = session.gen
      local job_id = bridge.submit_grep(root, pattern, max_results, function(ev)
        if not session:is_valid(gen) then
          return
        end
        if not ev.ok then
          session:set_loading(false)
          session:set_status(ev.error or "grep error")
          session:set_items({})
          return
        end
        if ev.cancelled then
          return
        end

        session:set_status(nil)
        local matches = ev.matches or {}
        local ok_ic, ic = pcall(require, "weld.icons")
        local items = {}
        for i = 1, #matches do
          local m = matches[i]
          local path = m.path or ""
          local lnum = m.line or 1
          local col = m.column or 1
          local line_text = (m.text or ""):gsub("[\r\n]+", " ")
          local s0, e0, _, meta = find_todo_in_line(line_text)

          local glyph, icon_hl = "󰈙", "WeldPickerDir"
          if ok_ic then
            glyph, icon_hl = ic.file(path)
          end
          local icon_prefix = glyph .. " "
          local loc_suffix = string.format(":%d:%d: ", lnum, col)
          local prefix = icon_prefix .. path .. loc_suffix
          local display = prefix .. line_text

          local hls = { { 0, #icon_prefix, icon_hl } }
          local last_slash = path:match("^.*()/")
          if last_slash then
            hls[#hls + 1] = { #icon_prefix, #icon_prefix + last_slash, "WeldPickerDir" }
          end
          hls[#hls + 1] = { #icon_prefix + #path, #prefix, "WeldPickerLineNr" }
          if s0 and meta then
            hls[#hls + 1] = { #prefix + s0, #prefix + e0, meta.hl }
          end

          items[i] = {
            text = path .. loc_suffix .. line_text,
            display = display,
            path = root .. "/" .. path,
            line = lnum,
            col = col,
            match_offset = #icon_prefix,
            highlights = hls,
          }
        end

        session:set_items(items)
      end)
      session:track_job(job_id)
    end,
  }, {
    name = "todos",
    opts = vim.deepcopy(opts),
    resume_fn = function(resume_opts)
      return M.pick_todos(resume_opts)
    end,
  })
end

function M.setup(opts)
  opts = opts or {}
  setup_highlights()

  local group = vim.api.nvim_create_augroup("WeldTodoHighlights", { clear = true })

  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    callback = setup_highlights,
  })

  vim.api.nvim_create_autocmd({ "BufEnter", "BufWinEnter", "BufWritePost", "InsertLeave" }, {
    group = group,
    callback = function(ev)
      M.highlight_buf(ev.buf)
    end,
  })

  vim.api.nvim_create_autocmd("TextChanged", {
    group = group,
    callback = function(ev)
      schedule_highlight_buf(ev.buf)
    end,
  })

  vim.api.nvim_create_autocmd({ "BufWipeout", "BufDelete" }, {
    group = group,
    callback = function(ev)
      stop_todo_timer(ev.buf)
    end,
  })

  -- Highlight currently visible normal buffers immediately
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(win) then
      M.highlight_buf(vim.api.nvim_win_get_buf(win))
    end
  end

  -- Trouble panel keymaps
  vim.keymap.set("n", "<leader>xx", function() M.toggle("diagnostics") end, { desc = "Diagnostics (Trouble)" })
  vim.keymap.set("n", "<leader>xX", function() M.toggle("buffer_diagnostics") end, { desc = "Buffer Diagnostics (Trouble)" })
  vim.keymap.set("n", "<leader>xQ", function() M.toggle("quickfix") end, { desc = "Quickfix List (Trouble)" })
  vim.keymap.set("n", "<leader>xq", function() M.toggle("quickfix") end, { desc = "Quickfix List (Trouble)" })
  vim.keymap.set("n", "<leader>xL", function() M.toggle("loclist") end, { desc = "Location List (Trouble)" })
  vim.keymap.set("n", "<leader>xl", function() M.toggle("loclist") end, { desc = "Location List (Trouble)" })
  vim.keymap.set("n", "<leader>xt", function() M.toggle("todo") end, { desc = "Todo (Trouble)" })
  vim.keymap.set("n", "<leader>xT", function() M.toggle("todo", { filter = "fix", title = "Todo/Fix/Fixme" }) end, { desc = "Todo/Fix/Fixme (Trouble)" })

  -- Picker TODO keymaps
  vim.keymap.set("n", "<leader>st", function() M.pick_todos() end, { desc = "Todo (Picker)" })
  vim.keymap.set("n", "<leader>sT", function() M.pick_todos({ filter = "fix", title = "Todo/Fix/Fixme" }) end, { desc = "Todo/Fix/Fixme (Picker)" })

  -- Buffer TODO navigation
  vim.keymap.set("n", "]t", function() M.jump_next_todo() end, { desc = "Next Todo Comment" })
  vim.keymap.set("n", "[t", function() M.jump_prev_todo() end, { desc = "Previous Todo Comment" })

  return M
end

return M
