-- Lightweight viewport-only indent guides + active scope highlight (snacks.indent parity).
local M = {}

local api = vim.api
local fn = vim.fn
local uv = vim.uv

local NS = api.nvim_create_namespace("weld_indent")
local AUGROUP = api.nvim_create_augroup("WeldIndent", { clear = true })

local DEFAULT_EXCLUDED_FILETYPES = {
  help = true,
  qf = true,
  weld_dashboard = true,
  weld_explorer = true,
  weld_trouble = true,
  weld_harpoon = true,
  weld_whichkey = true,
  markdown = true,
  text = true,
  gitcommit = true,
  lazy = true,
  terminal = true,
}

local config = {
  char = "│",
  max_lines = 10000,
  max_scope_scan = 200,
  debounce = 16,
  exclude_filetypes = {},
}

local enabled = true
local setup_done = false
local highlights_ready = false
local excluded_filetypes = vim.deepcopy(DEFAULT_EXCLUDED_FILETYPES)
local pending_wins = {}
local debounce_timer = nil

local function hex_to_rgb(hex)
  local r, g, b = tostring(hex or ""):match("^#(%x%x)(%x%x)(%x%x)$")
  if not r then
    return 0, 0, 0
  end
  return tonumber(r, 16), tonumber(g, 16), tonumber(b, 16)
end

local function rgb_to_hex(r, g, b)
  local function clamp(v)
    return math.max(0, math.min(255, math.floor(v + 0.5)))
  end
  return string.format("#%02x%02x%02x", clamp(r), clamp(g), clamp(b))
end

local function blend(fg, bg, alpha)
  local fr, fg_c, fb = hex_to_rgb(fg)
  local br, bg_c, bb = hex_to_rgb(bg)
  return rgb_to_hex(
    alpha * fr + (1 - alpha) * br,
    alpha * fg_c + (1 - alpha) * bg_c,
    alpha * fb + (1 - alpha) * bb
  )
end

local function get_palette()
  local ok, theme = pcall(require, "weld.theme")
  if ok and type(theme.palette) == "function" then
    local p = theme.palette()
    if type(p) == "table" and p.background then
      return p
    end
  end
  return {
    accent = "#6e94b2",
    foreground = "#cdcdcd",
    background = "#141415",
    color4 = "#6e94b2",
    color8 = "#606079",
  }
end

local function refresh_highlights()
  local p = get_palette()
  local bg = p.background or "#141415"
  local fg = p.foreground or "#cdcdcd"
  local accent = p.accent or p.color4 or "#6e94b2"
  local is_light = vim.o.background == "light"

  local guide_fg = blend(fg, bg, is_light and 0.18 or 0.22)
  local scope_fg = blend(accent, fg, is_light and 0.08 or 0.12)

  api.nvim_set_hl(0, "WeldIndent", { fg = guide_fg, nocombine = true })
  api.nvim_set_hl(0, "WeldIndentScope", { fg = scope_fg, nocombine = true })
  highlights_ready = true
end

local function is_excluded_buf(buf)
  if not buf or not api.nvim_buf_is_valid(buf) or not api.nvim_buf_is_loaded(buf) then
    return true
  end
  if vim.bo[buf].buftype ~= "" then
    return true
  end
  local ft = vim.bo[buf].filetype
  if excluded_filetypes[ft] then
    return true
  end
  if vim.startswith(ft, "weld_picker_") or vim.startswith(ft, "weld_replace_") then
    return true
  end
  if vim.b[buf].weld_indent == false then
    return true
  end
  if api.nvim_buf_line_count(buf) > config.max_lines then
    return true
  end
  return false
end

local function get_indent_settings(buf)
  local ts = vim.bo[buf].tabstop
  if not ts or ts <= 0 then
    ts = 2
  end
  local sw = vim.bo[buf].shiftwidth
  local step = (sw and sw > 0) and sw or ts
  if step <= 0 then
    step = 2
  end
  return step, ts
end

local function analyze_line(line, ts)
  local len = #line
  local disp = 0
  local byte_at_disp = {}
  local idx = 1

  while idx <= len do
    local b = line:byte(idx)
    if b == 32 then -- ' '
      byte_at_disp[disp] = idx - 1
      disp = disp + 1
      idx = idx + 1
    elseif b == 9 then -- '\t'
      disp = disp + (ts - (disp % ts))
      idx = idx + 1
    else
      local rest = line:sub(idx)
      local is_closer = rest:match("^[}%]%)]") ~= nil or rest:match("^end%f[%W]") ~= nil
      return {
        is_blank = false,
        indent = disp,
        byte_at_disp = byte_at_disp,
        is_closer = is_closer,
      }
    end
  end

  return {
    is_blank = true,
    indent = 0,
    byte_at_disp = byte_at_disp,
    is_closer = false,
  }
end

local function compute_effective_indents(lines, scan_top, step, ts)
  local n = #lines
  local info = {}
  for i = 1, n do
    info[i] = analyze_line(lines[i], ts)
  end

  -- Forward pass: nearest non-blank line above
  local prev_ind = {}
  local prev_found = {}
  local last_ind = 0
  local seen = false
  for i = 1, n do
    if not info[i].is_blank then
      last_ind = info[i].indent
      seen = true
    end
    prev_ind[i] = last_ind
    prev_found[i] = seen
  end

  -- Backward pass: nearest non-blank line below
  local next_ind = {}
  local next_closer = {}
  local next_i = 0
  local next_c = false
  for i = n, 1, -1 do
    if not info[i].is_blank then
      next_i = info[i].indent
      next_c = info[i].is_closer
    end
    next_ind[i] = next_i
    next_closer[i] = next_c
  end

  -- Resolve effective indent for every line (blank lines inherit enclosing block indent cleanly)
  for i = 1, n do
    local item = info[i]
    if not item.is_blank then
      item.eff_indent = item.indent
    elseif not prev_found[i] then
      item.eff_indent = 0
    else
      local pi = prev_ind[i]
      local ni = next_ind[i]
      local nc = next_closer[i]
      if pi == 0 and ni == 0 then
        item.eff_indent = 0
      elseif pi > 0 and ni > 0 then
        if pi == ni then
          item.eff_indent = pi
        elseif ni > pi then
          item.eff_indent = ni
        elseif nc then
          item.eff_indent = math.min(pi, ni + step)
        else
          item.eff_indent = ni
        end
      elseif pi == 0 and ni > 0 then
        item.eff_indent = ni
      else
        -- pi > 0 and ni == 0
        item.eff_indent = nc and math.min(pi, step) or 0
      end
    end
    item.lnum = scan_top + i - 1
  end

  return info
end

local function compute_active_scope(info, scan_top, cursor_lnum, step, max_scan)
  local n = #info
  local cur_idx = cursor_lnum - scan_top + 1
  if cur_idx < 1 or cur_idx > n then
    return nil
  end

  local cur = info[cur_idx]
  local seed_idx = nil
  local target_indent = 0

  -- If cursor is on a non-blank block header (next non-blank line is strictly deeper), highlight its body scope
  if not cur.is_blank then
    local lim = math.min(n, cur_idx + max_scan)
    for j = cur_idx + 1, lim do
      if not info[j].is_blank then
        if info[j].indent > cur.indent then
          seed_idx = j
          target_indent = info[j].indent
        end
        break
      end
    end
  end

  -- If cursor is on a column-0 closing delimiter (e.g. `end` / `}`), highlight the block it closes
  if not seed_idx and not cur.is_blank and cur.indent == 0 and cur.is_closer then
    local lim = math.max(1, cur_idx - max_scan)
    for j = cur_idx - 1, lim, -1 do
      if not info[j].is_blank then
        if info[j].indent > 0 then
          seed_idx = j
          target_indent = info[j].indent
        end
        break
      end
    end
  end

  -- Otherwise use the cursor line's own enclosing indentation level
  if not seed_idx and cur.eff_indent > 0 then
    seed_idx = cur_idx
    target_indent = cur.eff_indent
  end

  if not seed_idx or target_indent <= 0 then
    return nil
  end

  local scope_col = math.floor((target_indent - 1) / step) * step
  local start_idx = seed_idx
  local up_lim = math.max(1, seed_idx - max_scan)
  while start_idx > up_lim and info[start_idx - 1].eff_indent > scope_col do
    start_idx = start_idx - 1
  end

  local end_idx = seed_idx
  local down_lim = math.min(n, seed_idx + max_scan)
  while end_idx < down_lim and info[end_idx + 1].eff_indent > scope_col do
    end_idx = end_idx + 1
  end

  return {
    start_lnum = scan_top + start_idx - 1,
    end_lnum = scan_top + end_idx - 1,
    col = scope_col,
  }
end

function M.refresh(win)
  win = win or api.nvim_get_current_win()
  if not win or not api.nvim_win_is_valid(win) then
    return
  end

  local buf = api.nvim_win_get_buf(win)
  if not buf or not api.nvim_buf_is_valid(buf) then
    return
  end

  if not enabled or is_excluded_buf(buf) then
    api.nvim_buf_clear_namespace(buf, NS, 0, -1)
    return
  end

  if not highlights_ready then
    refresh_highlights()
  end

  local line_count = api.nvim_buf_line_count(buf)
  if line_count == 0 then
    api.nvim_buf_clear_namespace(buf, NS, 0, -1)
    return
  end

  local top_lnum, bot_lnum, leftcol, cursor_lnum, win_width
  local folded_lines = {}
  api.nvim_win_call(win, function()
    top_lnum = fn.line("w0")
    bot_lnum = fn.line("w$")
    local view = fn.winsaveview()
    leftcol = (view and view.leftcol) or 0
    cursor_lnum = api.nvim_win_get_cursor(win)[1]
    local winfo = fn.getwininfo(win)[1]
    local textoff = (winfo and winfo.textoff) or 0
    win_width = math.max(0, api.nvim_win_get_width(win) - textoff)
    if top_lnum > 0 and bot_lnum >= top_lnum then
      for lnum = top_lnum, math.min(bot_lnum, line_count) do
        if fn.foldclosed(lnum) ~= -1 then
          folded_lines[lnum] = true
        end
      end
    end
  end)

  if not top_lnum or top_lnum <= 0 or not bot_lnum or bot_lnum < top_lnum or win_width <= 0 then
    api.nvim_buf_clear_namespace(buf, NS, 0, -1)
    return
  end

  top_lnum = math.max(1, top_lnum)
  bot_lnum = math.min(line_count, bot_lnum)

  local step, ts = get_indent_settings(buf)
  local max_scan = config.max_scope_scan
  local context_pad = math.max(50, max_scan)
  local scan_top = math.max(1, math.min(top_lnum, cursor_lnum) - context_pad)
  local scan_bot = math.min(line_count, math.max(bot_lnum, cursor_lnum) + context_pad)

  local lines = api.nvim_buf_get_lines(buf, scan_top - 1, scan_bot, false)
  local info = compute_effective_indents(lines, scan_top, step, ts)
  local scope = compute_active_scope(info, scan_top, cursor_lnum, step, max_scan)

  api.nvim_buf_clear_namespace(buf, NS, 0, -1)

  local guide_char = config.char
  for lnum = top_lnum, bot_lnum do
    if not folded_lines[lnum] then
      local item = info[lnum - scan_top + 1]
      if item and item.eff_indent >= step then
        local row = lnum - 1
        local in_scope = scope ~= nil and lnum >= scope.start_lnum and lnum <= scope.end_lnum
        local col = 0
        while col < item.eff_indent do
          local vcol = col - leftcol
          if vcol >= 0 and vcol < win_width then
            local hl = (in_scope and col == scope.col) and "WeldIndentScope" or "WeldIndent"
            local bcol = (not item.is_blank) and item.byte_at_disp[col] or nil
            if bcol ~= nil then
              api.nvim_buf_set_extmark(buf, NS, row, bcol, {
                virt_text = { { guide_char, hl } },
                virt_text_pos = "overlay",
                hl_mode = "combine",
                priority = 1,
              })
            else
              api.nvim_buf_set_extmark(buf, NS, row, 0, {
                virt_text = { { guide_char, hl } },
                virt_text_win_col = vcol,
                hl_mode = "combine",
                priority = 1,
              })
            end
          end
          col = col + step
        end
      end
    end
  end
end

local function refresh_all_visible()
  if not enabled then
    for _, buf in ipairs(api.nvim_list_bufs()) do
      if api.nvim_buf_is_valid(buf) and api.nvim_buf_is_loaded(buf) then
        api.nvim_buf_clear_namespace(buf, NS, 0, -1)
      end
    end
    return
  end

  local cur_win = api.nvim_get_current_win()
  for _, win in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_is_valid(win) and win ~= cur_win then
      M.refresh(win)
    end
  end
  if api.nvim_win_is_valid(cur_win) then
    M.refresh(cur_win)
  end
end

local function schedule_refresh(win)
  win = win or api.nvim_get_current_win()
  if not win or not api.nvim_win_is_valid(win) then
    return
  end
  pending_wins[win] = true

  if not debounce_timer then
    debounce_timer = uv.new_timer()
  end
  if not debounce_timer or debounce_timer:is_closing() then
    return
  end

  debounce_timer:stop()
  debounce_timer:start(config.debounce, 0, function()
    vim.schedule(function()
      local batch = pending_wins
      pending_wins = {}
      local cur_win = api.nvim_get_current_win()
      for w in pairs(batch) do
        if w ~= cur_win and api.nvim_win_is_valid(w) then
          M.refresh(w)
        end
      end
      if batch[cur_win] and api.nvim_win_is_valid(cur_win) then
        M.refresh(cur_win)
      end
    end)
  end)
end

function M.is_enabled()
  return enabled
end

function M.set_enabled(flag)
  enabled = not not flag
  refresh_all_visible()
  return enabled
end

function M.toggle()
  local next_state = M.set_enabled(not enabled)
  vim.notify(
    "Indent guides " .. (next_state and "enabled" or "disabled"),
    vim.log.levels.INFO,
    { title = "weld.indent" }
  )
  return next_state
end

function M.setup(opts)
  opts = opts or {}
  if type(opts) == "table" then
    if opts.char ~= nil then
      config.char = opts.char
    end
    if tonumber(opts.max_lines) then
      config.max_lines = tonumber(opts.max_lines)
    end
    if tonumber(opts.max_scope_scan) then
      config.max_scope_scan = tonumber(opts.max_scope_scan)
    end
    if tonumber(opts.debounce) then
      config.debounce = tonumber(opts.debounce)
    end
    if opts.enabled ~= nil then
      enabled = not not opts.enabled
    end
    if type(opts.exclude_filetypes) == "table" then
      excluded_filetypes = vim.deepcopy(DEFAULT_EXCLUDED_FILETYPES)
      for k, v in pairs(opts.exclude_filetypes) do
        if type(k) == "number" and type(v) == "string" then
          excluded_filetypes[v] = true
        elseif type(k) == "string" then
          excluded_filetypes[k] = v and true or nil
        end
      end
    end
  end

  refresh_highlights()

  if setup_done then
    refresh_all_visible()
    return M
  end
  setup_done = true

  api.nvim_create_autocmd("ColorScheme", {
    group = AUGROUP,
    callback = function()
      refresh_highlights()
      refresh_all_visible()
    end,
  })

  api.nvim_create_autocmd({ "BufWinEnter", "WinEnter", "FileType" }, {
    group = AUGROUP,
    callback = function()
      schedule_refresh(api.nvim_get_current_win())
    end,
  })

  api.nvim_create_autocmd({ "WinScrolled", "TextChanged", "TextChangedI", "CursorMoved", "CursorMovedI" }, {
    group = AUGROUP,
    callback = function()
      schedule_refresh(api.nvim_get_current_win())
    end,
  })

  api.nvim_create_autocmd("OptionSet", {
    group = AUGROUP,
    pattern = { "shiftwidth", "tabstop", "expandtab" },
    callback = function()
      schedule_refresh(api.nvim_get_current_win())
    end,
  })

  api.nvim_create_autocmd("WinClosed", {
    group = AUGROUP,
    callback = function(ev)
      local closed_win = tonumber(ev.match)
      if closed_win then
        pending_wins[closed_win] = nil
      end
    end,
  })

  api.nvim_create_autocmd("VimLeavePre", {
    group = AUGROUP,
    callback = function()
      if debounce_timer and not debounce_timer:is_closing() then
        debounce_timer:stop()
        debounce_timer:close()
      end
      debounce_timer = nil
      pending_wins = {}
    end,
  })

  api.nvim_create_user_command("WeldIndentToggle", function()
    M.toggle()
  end, { desc = "Toggle viewport indent guides and active scope" })

  refresh_all_visible()

  return M
end

return M
