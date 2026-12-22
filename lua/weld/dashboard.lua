-- Minimal, Omarchy-themed start screen (snacks.dashboard parity).
local M = {}

local api = vim.api
local fn = vim.fn

local NS = api.nvim_create_namespace("weld_dashboard")
local AUGROUP = api.nvim_create_augroup("WeldDashboard", { clear = true })

local CONTENT_WIDTH = 48
local RECENT_LIMIT = 5

local LOGO = {
  "██╗    ██╗███████╗██╗     ██████╗ ",
  "██║    ██║██╔════╝██║     ██╔══██╗",
  "██║ █╗ ██║█████╗  ██║     ██║  ██║",
  "██║███╗██║██╔══╝  ██║     ██║  ██║",
  "╚███╔███╔╝███████╗███████╗██████╔╝",
  " ╚══╝╚══╝ ╚══════╝╚══════╝╚═════╝ ",
}

local saved_win_opts = {}
local default_win_opts = nil
local stdin_read = false
local setup_done = false
local win_autocmds_registered = false

local function safe_call(fn_cb, label)
  local ok, err = pcall(fn_cb)
  if not ok then
    vim.notify(
      string.format("weld.dashboard: %s failed: %s", label or "action", tostring(err)),
      vim.log.levels.WARN,
      { title = "weld" }
    )
  end
end

local function restore_win_opts(win)
  if not win or not api.nvim_win_is_valid(win) then
    return
  end
  local prev = saved_win_opts[win]
  if not prev then
    return
  end
  saved_win_opts[win] = nil
  for opt, val in pairs(prev) do
    pcall(api.nvim_set_option_value, opt, val, { win = win })
  end
end

local function save_and_clear_win_opts(win)
  if not saved_win_opts[win] then
    saved_win_opts[win] = {
      number = vim.wo[win].number,
      relativenumber = vim.wo[win].relativenumber,
      cursorline = vim.wo[win].cursorline,
      signcolumn = vim.wo[win].signcolumn,
      statuscolumn = vim.wo[win].statuscolumn,
      foldcolumn = vim.wo[win].foldcolumn,
      colorcolumn = vim.wo[win].colorcolumn,
      list = vim.wo[win].list,
      wrap = vim.wo[win].wrap,
      spell = vim.wo[win].spell,
    }
    default_win_opts = vim.deepcopy(saved_win_opts[win])
  end

  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].cursorline = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].statuscolumn = ""
  vim.wo[win].foldcolumn = "0"
  vim.wo[win].colorcolumn = ""
  vim.wo[win].list = false
  vim.wo[win].wrap = false
  vim.wo[win].spell = false
end

local function get_palette()
  local ok, theme = pcall(require, "weld.theme")
  if ok and type(theme.palette) == "function" then
    return theme.palette()
  end
  return {}
end

local function refresh_highlights()
  local p = get_palette()
  local accent = p.accent or "#6e94b2"
  local fg = p.foreground or "#cdcdcd"
  local muted = p.color8 or "#606079"
  local key_fg = p.color3 or accent
  local section_fg = p.color5 or accent
  local icon_fg = p.color4 or accent

  api.nvim_set_hl(0, "WeldDashHeader", { fg = accent, bold = true })
  api.nvim_set_hl(0, "WeldDashMuted", { fg = muted, italic = true })
  api.nvim_set_hl(0, "WeldDashDivider", { fg = muted })
  api.nvim_set_hl(0, "WeldDashSection", { fg = section_fg, bold = true })
  api.nvim_set_hl(0, "WeldDashIcon", { fg = icon_fg })
  api.nvim_set_hl(0, "WeldDashLabel", { fg = fg })
  api.nvim_set_hl(0, "WeldDashKey", { fg = key_fg, bold = true })
  api.nvim_set_hl(0, "WeldDashPath", { fg = muted })
end

local function get_actions()
  return {
    {
      key = "f",
      icon = "󰈞",
      label = "Find Files",
      action = function()
        safe_call(function()
          require("weld.picker").files()
        end, "Find Files")
      end,
    },
    {
      key = "g",
      icon = "󰊄",
      label = "Live Grep",
      action = function()
        safe_call(function()
          require("weld.picker").grep()
        end, "Live Grep")
      end,
    },
    {
      key = "r",
      icon = "󰋚",
      label = "Recent Files",
      action = function()
        safe_call(function()
          require("weld.picker").recent()
        end, "Recent Files")
      end,
    },
    {
      key = "e",
      icon = "󰙅",
      label = "File Explorer",
      action = function()
        safe_call(function()
          require("weld.explorer").open()
        end, "File Explorer")
      end,
    },
    {
      key = "s",
      icon = "󰁯",
      label = "Restore Session",
      action = function()
        safe_call(function()
          require("weld.sessions").load()
        end, "Restore Session")
      end,
    },
    {
      key = "n",
      icon = "󰝒",
      label = "New File",
      action = function()
        restore_win_opts(api.nvim_get_current_win())
        vim.cmd("enew")
      end,
    },
    {
      key = "h",
      icon = "󰓙",
      label = "Weld Health",
      action = function()
        safe_call(function()
          vim.cmd("WeldHealth")
        end, "Weld Health")
      end,
    },
    {
      key = "q",
      icon = "󰗼",
      label = "Quit",
      action = function()
        vim.cmd("qa")
      end,
    },
  }
end

local function get_recent_files(limit)
  local results = {}
  local seen = {}
  local oldfiles = vim.v.oldfiles or {}
  for _, raw in ipairs(oldfiles) do
    if #results >= limit then
      break
    end
    if type(raw) == "string" and raw ~= "" and not raw:match("^%a+://") then
      local path = vim.fs.normalize(raw)
      if not seen[path] then
        seen[path] = true
        local stat = vim.uv.fs_stat(path)
        if stat and stat.type == "file" then
          results[#results + 1] = path
        end
      end
    end
  end
  return results
end

local function truncate_left(text, max_width)
  if max_width <= 3 or fn.strdisplaywidth(text) <= max_width then
    return text
  end
  local out = text
  while #out > 0 and fn.strdisplaywidth("…" .. out) > max_width do
    local first_char = fn.strcharpart(out, 0, 1)
    out = out:sub(#first_char + 1)
  end
  return "…" .. out
end

local function format_subtitle()
  local v = vim.version()
  return string.format("Neovim %d.%d.%d  •  Rust core  •  Omarchy theme", v.major, v.minor, v.patch)
end

local function render(buf, win)
  if not api.nvim_buf_is_valid(buf) then
    return
  end
  win = (win and api.nvim_win_is_valid(win)) and win or fn.bufwinid(buf)
  if win == -1 or not api.nvim_win_is_valid(win) then
    return
  end

  local win_w = api.nvim_win_get_width(win)
  local win_h = api.nvim_win_get_height(win)
  local card_w = math.max(24, math.min(CONTENT_WIDTH, win_w - 4))

  local actions = get_actions()
  local recents = get_recent_files(RECENT_LIMIT)

  local rows = {}
  local line_actions = {}

  local function push_centered(text, hl_group)
    local disp_w = fn.strdisplaywidth(text)
    local pad = math.max(0, math.floor((win_w - disp_w) / 2))
    local prefix = string.rep(" ", pad)
    local line = prefix .. text
    local spans = {}
    if hl_group and text ~= "" then
      spans[#spans + 1] = { col = #prefix, end_col = #line, hl = hl_group }
    end
    rows[#rows + 1] = { text = line, spans = spans }
  end

  local function push_blank()
    rows[#rows + 1] = { text = "", spans = {} }
  end

  local block_pad = math.max(0, math.floor((win_w - card_w) / 2))
  local block_prefix = string.rep(" ", block_pad)

  local function push_row(icon, icon_hl, label, label_hl, key_text, cb)
    local left_disp = fn.strdisplaywidth(icon) + 2 + fn.strdisplaywidth(label)
    local key_disp = fn.strdisplaywidth(key_text)
    local gap = math.max(2, card_w - left_disp - key_disp)
    local gap_str = string.rep(" ", gap)

    local c0 = #block_prefix
    local c_icon_end = c0 + #icon
    local c_label = c_icon_end + 2
    local c_label_end = c_label + #label
    local c_key = c_label_end + #gap_str
    local c_key_end = c_key + #key_text

    local line = block_prefix .. icon .. "  " .. label .. gap_str .. key_text
    rows[#rows + 1] = {
      text = line,
      spans = {
        { col = c0, end_col = c_icon_end, hl = icon_hl },
        { col = c_label, end_col = c_label_end, hl = label_hl },
        { col = c_key, end_col = c_key_end, hl = "WeldDashKey" },
      },
      cb = cb,
    }
  end

  for _, art in ipairs(LOGO) do
    push_centered(art, "WeldDashHeader")
  end
  push_blank()
  push_centered(format_subtitle(), "WeldDashMuted")
  push_blank()
  push_centered(string.rep("─", card_w), "WeldDashDivider")
  push_blank()

  for _, item in ipairs(actions) do
    push_row(item.icon, "WeldDashIcon", item.label, "WeldDashLabel", item.key, item.action)
  end

  if #recents > 0 then
    push_blank()
    local section_title = "Recent Files"
    rows[#rows + 1] = {
      text = block_prefix .. section_title,
      spans = {
        { col = #block_prefix, end_col = #block_prefix + #section_title, hl = "WeldDashSection" },
      },
    }
    for idx, path in ipairs(recents) do
      local rel = fn.fnamemodify(path, ":~:.")
      local max_label = math.max(12, card_w - 8)
      local display = truncate_left(rel, max_label)
      local key_str = tostring(idx)
      local target = path
      local glyph, icon_hl = "󰈔", "WeldDashPath"
      local ok_ic, ic = pcall(require, "weld.icons")
      if ok_ic then
        glyph, icon_hl = ic.file(path)
      end
      push_row(glyph, icon_hl, display, "WeldDashLabel", key_str, function()
        restore_win_opts(api.nvim_get_current_win())
        vim.cmd("edit " .. fn.fnameescape(target))
      end)
    end
  end

  local top_pad = math.max(0, math.floor((win_h - #rows) / 2))
  local lines = {}
  for _ = 1, top_pad do
    lines[#lines + 1] = ""
  end

  local first_action_lnum = nil
  for i, row in ipairs(rows) do
    local lnum = top_pad + i
    lines[lnum] = row.text
    if row.cb then
      line_actions[lnum] = row.cb
      if not first_action_lnum then
        first_action_lnum = lnum
      end
    end
  end

  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  for i, row in ipairs(rows) do
    local row_idx = top_pad + i - 1
    for _, span in ipairs(row.spans) do
      api.nvim_buf_set_extmark(buf, NS, row_idx, span.col, {
        end_row = row_idx,
        end_col = span.end_col,
        hl_group = span.hl,
      })
    end
  end

  vim.b[buf].weld_dashboard_actions = line_actions
  vim.b[buf].weld_dashboard_recents = recents

  if first_action_lnum and api.nvim_get_current_win() == win then
    local cur = api.nvim_win_get_cursor(win)
    if not line_actions[cur[1]] then
      pcall(api.nvim_win_set_cursor, win, { first_action_lnum, math.min(block_pad, #lines[first_action_lnum]) })
    end
  end
end

local function bind_keymaps(buf)
  local opts = { buffer = buf, silent = true, nowait = true }

  for _, item in ipairs(get_actions()) do
    vim.keymap.set("n", item.key, item.action, vim.tbl_extend("force", opts, { desc = "Dashboard: " .. item.label }))
  end

  for idx = 1, RECENT_LIMIT do
    vim.keymap.set("n", tostring(idx), function()
      local recents = vim.b[buf].weld_dashboard_recents or {}
      local target = recents[idx]
      if target then
        restore_win_opts(api.nvim_get_current_win())
        vim.cmd("edit " .. fn.fnameescape(target))
      end
    end, vim.tbl_extend("force", opts, { desc = "Dashboard: Open recent file " .. idx }))
  end

  vim.keymap.set("n", "<CR>", function()
    local line = api.nvim_win_get_cursor(0)[1]
    local map = vim.b[buf].weld_dashboard_actions or {}
    if type(map[line]) == "function" then
      map[line]()
    end
  end, vim.tbl_extend("force", opts, { desc = "Dashboard: Trigger item under cursor" }))
end

local function should_open_on_start()
  if #api.nvim_list_uis() == 0 then
    return false
  end
  if stdin_read or fn.argc() > 0 then
    return false
  end
  local buf = api.nvim_get_current_buf()
  if api.nvim_buf_get_name(buf) ~= "" then
    return false
  end
  if vim.bo[buf].modified or vim.bo[buf].buftype ~= "" then
    return false
  end
  if api.nvim_buf_line_count(buf) > 1 then
    return false
  end
  local first = api.nvim_buf_get_lines(buf, 0, 1, false)[1] or ""
  return first == ""
end

local function ensure_window_autocmds()
  if win_autocmds_registered then
    return
  end
  win_autocmds_registered = true

  api.nvim_create_autocmd("WinNew", {
    group = AUGROUP,
    callback = function()
      local win = api.nvim_get_current_win()
      local buf = api.nvim_win_get_buf(win)
      if vim.bo[buf].filetype == "weld_dashboard" and default_win_opts and not saved_win_opts[win] then
        saved_win_opts[win] = vim.deepcopy(default_win_opts)
      end
    end,
  })

  api.nvim_create_autocmd({ "BufWinEnter", "BufEnter" }, {
    group = AUGROUP,
    callback = function()
      local win = api.nvim_get_current_win()
      if not api.nvim_win_is_valid(win) then
        return
      end
      local cur_buf = api.nvim_win_get_buf(win)
      if vim.bo[cur_buf].filetype ~= "weld_dashboard" and saved_win_opts[win] then
        restore_win_opts(win)
      end
    end,
  })

  api.nvim_create_autocmd("WinClosed", {
    group = AUGROUP,
    callback = function(ev)
      local closed_win = tonumber(ev.match)
      if closed_win then
        saved_win_opts[closed_win] = nil
      end
    end,
  })
end

function M.open()
  refresh_highlights()
  ensure_window_autocmds()

  local win = api.nvim_get_current_win()
  local cur_buf = api.nvim_get_current_buf()
  local buf

  if vim.bo[cur_buf].filetype == "weld_dashboard" then
    buf = cur_buf
  else
    buf = api.nvim_create_buf(false, true)
    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].buflisted = false
    vim.bo[buf].swapfile = false
    vim.bo[buf].modifiable = false
    vim.bo[buf].filetype = "weld_dashboard"
    api.nvim_win_set_buf(win, buf)
  end

  save_and_clear_win_opts(win)
  render(buf, win)
  bind_keymaps(buf)

  api.nvim_create_autocmd("BufWinLeave", {
    group = AUGROUP,
    buffer = buf,
    callback = function(ev)
      local left_buf = ev.buf
      vim.schedule(function()
        for w, _ in pairs(saved_win_opts) do
          if not api.nvim_win_is_valid(w) then
            saved_win_opts[w] = nil
          else
            local wbuf = api.nvim_win_get_buf(w)
            if wbuf ~= left_buf and vim.bo[wbuf].filetype ~= "weld_dashboard" then
              restore_win_opts(w)
            end
          end
        end
      end)
    end,
  })

  return buf
end

function M.setup()
  refresh_highlights()
  ensure_window_autocmds()
  if setup_done then
    return M
  end
  setup_done = true

  api.nvim_create_autocmd("StdinReadPre", {
    group = AUGROUP,
    callback = function()
      stdin_read = true
    end,
  })

  api.nvim_create_autocmd("ColorScheme", {
    group = AUGROUP,
    callback = refresh_highlights,
  })

  api.nvim_create_autocmd("VimEnter", {
    group = AUGROUP,
    nested = true,
    callback = function()
      if should_open_on_start() then
        M.open()
      end
    end,
  })

  api.nvim_create_autocmd("VimResized", {
    group = AUGROUP,
    callback = function()
      for _, win in ipairs(api.nvim_list_wins()) do
        local buf = api.nvim_win_get_buf(win)
        if vim.bo[buf].filetype == "weld_dashboard" then
          render(buf, win)
        end
      end
    end,
  })

  api.nvim_create_user_command("WeldDashboard", function()
    M.open()
  end, { desc = "Open weld start screen dashboard" })

  return M
end

return M
