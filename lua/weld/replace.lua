-- Atomic Search & Replace UI over Rust `weld-core::replace` (`grug-far.nvim` replacement).
local bridge = require("weld.bridge")

local M = {}

local api = vim.api
local NS_FORM = api.nvim_create_namespace("weld_replace_form")
local NS_PREVIEW = api.nvim_create_namespace("weld_replace_preview")
local DEBOUNCE_MS = 60

local active = nil

local function stop_timer(t)
  if t then
    pcall(function()
      if not t:is_closing() then
        t:stop()
        t:close()
      end
    end)
  end
  return nil
end

local function get_root(opts)
  if opts and opts.cwd and opts.cwd ~= "" then
    return vim.fs.normalize(opts.cwd)
  end
  local ok, root = pcall(require, "weld.root")
  if ok and type(root.get) == "function" then
    return vim.fs.normalize(root.get())
  end
  return vim.fs.normalize(vim.uv.cwd() or vim.fn.getcwd())
end

local function get_visual_selection()
  local mode = vim.fn.mode()
  if mode ~= "v" and mode ~= "V" and mode ~= "\22" then
    return nil
  end
  local ok, lines = pcall(vim.fn.getregion, vim.fn.getpos("v"), vim.fn.getpos("."), { type = mode })
  if ok and type(lines) == "table" and #lines > 0 then
    return table.concat(lines, " "):gsub("^%s+", ""):gsub("%s+$", "")
  end
  return nil
end

local function compute_layout()
  local cols = math.max(40, vim.o.columns)
  local lines = math.max(16, vim.o.lines)
  local width = math.min(math.max(math.floor(cols * 0.82), 54), cols - 4)
  local total_h = math.min(math.max(math.floor((lines - 2) * 0.80), 12), lines - 4)
  local start_col = math.max(0, math.floor((cols - width) / 2))
  local start_row = math.max(0, math.floor((lines - total_h) / 2) - 1)
  local form_h = 3
  local preview_h = math.max(4, total_h - form_h - 4)

  return {
    form = {
      relative = "editor",
      row = start_row,
      col = start_col,
      width = width - 2,
      height = form_h,
      style = "minimal",
      border = "rounded",
      zindex = 55,
    },
    preview = {
      relative = "editor",
      row = start_row + form_h + 2,
      col = start_col,
      width = width - 2,
      height = preview_h,
      style = "minimal",
      border = "rounded",
      zindex = 55,
    },
  }
end

local function close_session(s)
  if not s or s.closed then
    return
  end
  s.closed = true
  s.timer = stop_timer(s.timer)
  if s.preview_job_id then
    pcall(bridge.cancel, s.preview_job_id)
    s.preview_job_id = nil
  end
  if s.apply_job_id then
    pcall(bridge.cancel, s.apply_job_id)
    s.apply_job_id = nil
  end
  if s.augroup then
    pcall(api.nvim_del_augroup_by_id, s.augroup)
  end
  pcall(vim.cmd, "stopinsert")
  for _, w in ipairs({ s.form_win, s.preview_win }) do
    if w and api.nvim_win_is_valid(w) then
      pcall(api.nvim_win_close, w, true)
    end
  end
  for _, b in ipairs({ s.form_buf, s.preview_buf }) do
    if b and api.nvim_buf_is_valid(b) then
      pcall(api.nvim_buf_delete, b, { force = true })
    end
  end
  if active == s then
    active = nil
  end
  if s.orig_win and api.nvim_win_is_valid(s.orig_win) then
    pcall(api.nvim_set_current_win, s.orig_win)
  end
end

local function read_form(s)
  if not s.form_buf or not api.nvim_buf_is_valid(s.form_buf) then
    return "", "", ""
  end
  local lines = api.nvim_buf_get_lines(s.form_buf, 0, -1, false)
  local changed = false
  while #lines < 3 do
    lines[#lines + 1] = ""
    changed = true
  end
  if #lines > 3 then
    lines = { lines[1], lines[2], lines[3] }
    changed = true
  end
  if changed and vim.bo[s.form_buf].modifiable then
    s.normalizing = true
    api.nvim_buf_set_lines(s.form_buf, 0, -1, false, lines)
    s.normalizing = false
  end
  return lines[1] or "", lines[2] or "", lines[3] or ""
end

local function paint_form_labels(s)
  if s.closed or not api.nvim_buf_is_valid(s.form_buf) then
    return
  end
  api.nvim_buf_clear_namespace(s.form_buf, NS_FORM, 0, -1)
  local labels = { "Search   ", "Replace  ", "Glob     " }
  for i, label in ipairs(labels) do
    pcall(api.nvim_buf_set_extmark, s.form_buf, NS_FORM, i - 1, 0, {
      virt_text = { { label, "WeldPickerPrompt" } },
      virt_text_pos = "inline",
      right_gravity = false,
    })
  end
end

local function update_titles(s)
  if s.closed then
    return
  end
  local mode_tag = s.fixed_strings and "Fixed" or "Regex"
  local case_tag = s.case_sensitive == true and "Case" or (s.case_sensitive == false and "NoCase" or "Smart")
  local base = vim.fn.fnamemodify(s.root, ":t")
  if api.nvim_win_is_valid(s.form_win) then
    local busy = s.applying and " [applying...]" or ""
    pcall(api.nvim_win_set_config, s.form_win, {
      title = {
        {
          string.format(" Search & Replace [%s/%s] [%s]%s ", mode_tag, case_tag, base, busy),
          "FloatTitle",
        },
      },
      title_pos = "left",
      footer = { { " <C-r> apply · <C-f> mode · <C-i> case · <Tab> preview · q/<C-c> close ", "Comment" } },
      footer_pos = "center",
    })
  end
  if api.nvim_win_is_valid(s.preview_win) then
    local status
    if s.applying then
      status = "applying..."
    elseif s.loading then
      status = "searching..."
    elseif s.err_msg then
      status = s.err_msg
    else
      status = string.format(
        "%d matches in %d files%s",
        s.total_matches or 0,
        s.files_matched or 0,
        s.truncated and "+" or ""
      )
    end
    pcall(api.nvim_win_set_config, s.preview_win, {
      title = { { " Preview (" .. status .. ") ", "FloatTitle" } },
      title_pos = "left",
    })
  end
end

local function render_preview(s, matches)
  if s.closed or not api.nvim_buf_is_valid(s.preview_buf) then
    return
  end
  local lines = {}
  local hls = {}
  local targets = {}

  if not matches or #matches == 0 then
    lines[1] = s.err_msg and ("  " .. s.err_msg) or "  Type a search pattern above to preview replacements."
    hls[1] = { 0, 0, #lines[1], s.err_msg and "DiagnosticError" or "Comment" }
  else
    local last_path = nil
    for _, m in ipairs(matches) do
      if m.path ~= last_path then
        if last_path ~= nil then
          lines[#lines + 1] = ""
        end
        last_path = m.path
        local idx = #lines + 1
        lines[idx] = "  " .. m.path
        hls[#hls + 1] = { idx - 1, 0, #lines[idx], "Directory" }
        targets[idx] = { path = m.path, line = m.line, col = m.column }
      end

      local lprefix = string.format("  %5d - ", m.line)
      local bidx = #lines + 1
      lines[bidx] = lprefix .. (m.before or "")
      hls[#hls + 1] = { bidx - 1, 0, #lprefix, "WeldPickerLineNr" }
      hls[#hls + 1] = { bidx - 1, #lprefix, #lines[bidx], "DiffDelete" }
      targets[bidx] = { path = m.path, line = m.line, col = m.column }

      local aprefix = string.format("  %5d + ", m.line)
      local aidx = #lines + 1
      lines[aidx] = aprefix .. (m.after or "")
      hls[#hls + 1] = { aidx - 1, 0, #aprefix, "WeldPickerLineNr" }
      hls[#hls + 1] = { aidx - 1, #aprefix, #lines[aidx], "DiffAdd" }
      targets[aidx] = { path = m.path, line = m.line, col = m.column }
    end
  end

  s.targets = targets
  vim.bo[s.preview_buf].modifiable = true
  api.nvim_buf_set_lines(s.preview_buf, 0, -1, false, lines)
  vim.bo[s.preview_buf].modifiable = false

  api.nvim_buf_clear_namespace(s.preview_buf, NS_PREVIEW, 0, -1)
  for _, h in ipairs(hls) do
    local row, cs, ce, group = h[1], h[2], h[3], h[4]
    if group and ce > cs then
      pcall(api.nvim_buf_set_extmark, s.preview_buf, NS_PREVIEW, row, cs, {
        end_row = row,
        end_col = ce,
        hl_group = group,
      })
    end
  end
  update_titles(s)
end

local function trigger_preview(s)
  if s.closed or s.applying or s.normalizing then
    return
  end
  s.timer = stop_timer(s.timer)
  if s.preview_job_id then
    pcall(bridge.cancel, s.preview_job_id)
    s.preview_job_id = nil
  end
  s.preview_gen = s.preview_gen + 1
  local gen = s.preview_gen

  local pattern, replacement, glob = read_form(s)
  paint_form_labels(s)

  if pattern == "" then
    s.loading = false
    s.err_msg = nil
    s.files_matched = 0
    s.total_matches = 0
    s.truncated = false
    render_preview(s, {})
    return
  end

  s.loading = true
  s.err_msg = nil
  update_titles(s)

  local timer = vim.uv.new_timer()
  s.timer = timer
  timer:start(DEBOUNCE_MS, 0, function()
    s.timer = stop_timer(s.timer)
    vim.schedule(function()
      if s.closed or s.applying or s.preview_gen ~= gen then
        return
      end
      s.preview_job_id = bridge.submit_replace_preview({
        root = s.root,
        pattern = pattern,
        replacement = replacement,
        glob = glob ~= "" and glob or nil,
        fixed_strings = s.fixed_strings,
        case_sensitive = s.case_sensitive,
        max_matches = 600,
      }, function(ev)
        if s.closed or s.preview_gen ~= gen then
          return
        end
        s.preview_job_id = nil
        s.loading = false
        if not ev.ok then
          s.err_msg = ev.error or "search error"
          s.files_matched = 0
          s.total_matches = 0
          s.truncated = false
          render_preview(s, {})
          return
        end
        if ev.cancelled then
          return
        end
        s.err_msg = nil
        s.files_matched = ev.files_matched or 0
        s.total_matches = ev.total_matches or 0
        s.truncated = ev.truncated == true
        render_preview(s, ev.matches or {})
      end)
    end)
  end)
end

local function apply_all(s)
  if s.closed or s.applying then
    return
  end
  local pattern, replacement, glob = read_form(s)
  if pattern == "" then
    vim.notify("Enter a search pattern first", vim.log.levels.WARN, { title = "weld.replace" })
    return
  end

  s.timer = stop_timer(s.timer)
  if s.preview_job_id then
    pcall(bridge.cancel, s.preview_job_id)
    s.preview_job_id = nil
  end
  s.applying = true
  if api.nvim_buf_is_valid(s.form_buf) then
    vim.bo[s.form_buf].modifiable = false
  end
  update_titles(s)

  local root = s.root
  s.apply_job_id = bridge.submit_replace_apply({
    root = root,
    pattern = pattern,
    replacement = replacement,
    glob = glob ~= "" and glob or nil,
    fixed_strings = s.fixed_strings,
    case_sensitive = s.case_sensitive,
  }, function(ev)
    s.apply_job_id = nil
    s.applying = false
    if not s.closed and api.nvim_buf_is_valid(s.form_buf) then
      vim.bo[s.form_buf].modifiable = true
    end
    if not ev.ok then
      vim.notify("Replace failed: " .. tostring(ev.error), vim.log.levels.ERROR, { title = "weld.replace" })
      if not s.closed then
        update_titles(s)
      end
      return
    end
    vim.cmd("silent! checktime")
    pcall(function()
      require("weld.git").refresh(0)
    end)
    local msg = string.format("Replaced %d occurrences across %d files", ev.replacements or 0, ev.files_changed or 0)
    if ev.errors and #ev.errors > 0 then
      msg = msg .. string.format(" (%d errors)", #ev.errors)
    end
    vim.notify(msg, vim.log.levels.INFO, { title = "weld.replace" })
    if not s.closed then
      trigger_preview(s)
    end
  end)
end

function M.close()
  if active then
    close_session(active)
  end
end

function M.open(opts)
  opts = opts or {}
  if active and not active.closed then
    close_session(active)
  end

  local orig_win = api.nvim_get_current_win()
  local root = get_root(opts)
  local layout = compute_layout()

  local form_buf = api.nvim_create_buf(false, true)
  vim.bo[form_buf].bufhidden = "wipe"
  vim.bo[form_buf].buftype = "nofile"
  vim.bo[form_buf].swapfile = false
  vim.bo[form_buf].filetype = "weld_replace_form"
  api.nvim_buf_set_lines(form_buf, 0, -1, false, {
    opts.search or "",
    opts.replacement or "",
    opts.glob or "",
  })

  local preview_buf = api.nvim_create_buf(false, true)
  vim.bo[preview_buf].bufhidden = "wipe"
  vim.bo[preview_buf].buftype = "nofile"
  vim.bo[preview_buf].swapfile = false
  vim.bo[preview_buf].modifiable = false
  vim.bo[preview_buf].filetype = "weld_replace_preview"

  local preview_win = api.nvim_open_win(preview_buf, false, layout.preview)
  vim.wo[preview_win].cursorline = true
  vim.wo[preview_win].wrap = false
  vim.wo[preview_win].winhighlight = "Normal:NormalFloat,NormalNC:NormalFloat,FloatBorder:FloatBorder,FloatTitle:FloatTitle,CursorLine:WeldPickerSelection"

  local form_win = api.nvim_open_win(form_buf, true, layout.form)
  vim.wo[form_win].wrap = false
  vim.wo[form_win].winhighlight = "Normal:NormalFloat,NormalNC:NormalFloat,FloatBorder:FloatBorder,FloatTitle:FloatTitle"

  local s = {
    closed = false,
    preview_gen = 1,
    preview_job_id = nil,
    apply_job_id = nil,
    applying = false,
    normalizing = false,
    root = root,
    fixed_strings = opts.fixed_strings == true,
    case_sensitive = opts.case_sensitive,
    orig_win = orig_win,
    form_buf = form_buf,
    form_win = form_win,
    preview_buf = preview_buf,
    preview_win = preview_win,
    targets = {},
    files_matched = 0,
    total_matches = 0,
    truncated = false,
    loading = false,
  }
  active = s

  local function bind_common(buf)
    local bopts = { buffer = buf, nowait = true, silent = true }
    vim.keymap.set({ "n", "i" }, "<C-c>", function() close_session(s) end, bopts)
    vim.keymap.set("n", "<Esc>", function() close_session(s) end, bopts)
    vim.keymap.set("n", "q", function() close_session(s) end, bopts)
    vim.keymap.set({ "n", "i" }, "<C-r>", function() apply_all(s) end, bopts)
    vim.keymap.set({ "n", "i" }, "<C-f>", function()
      s.fixed_strings = not s.fixed_strings
      trigger_preview(s)
    end, bopts)
    vim.keymap.set({ "n", "i" }, "<C-i>", function()
      if s.case_sensitive == nil then
        s.case_sensitive = true
      elseif s.case_sensitive == true then
        s.case_sensitive = false
      else
        s.case_sensitive = nil
      end
      trigger_preview(s)
    end, bopts)
    vim.keymap.set({ "n", "i" }, "<Tab>", function()
      if api.nvim_get_current_win() == s.form_win and api.nvim_win_is_valid(s.preview_win) then
        vim.cmd("stopinsert")
        api.nvim_set_current_win(s.preview_win)
      elseif api.nvim_win_is_valid(s.form_win) then
        api.nvim_set_current_win(s.form_win)
      end
    end, bopts)
  end

  bind_common(form_buf)
  bind_common(preview_buf)

  -- Protect the 3-field form structure from Backspace/Delete/dd/o/O joining or deleting rows
  vim.keymap.set("i", "<BS>", function()
    local row, col = unpack(api.nvim_win_get_cursor(s.form_win))
    if col == 0 then
      if row > 1 then
        local prev_line = api.nvim_buf_get_lines(form_buf, row - 2, row - 1, false)[1] or ""
        api.nvim_win_set_cursor(s.form_win, { row - 1, #prev_line })
      end
      return ""
    end
    return "<BS>"
  end, { buffer = form_buf, expr = true, nowait = true, silent = true })

  vim.keymap.set("i", "<Del>", function()
    local row, col = unpack(api.nvim_win_get_cursor(s.form_win))
    local line = api.nvim_buf_get_lines(form_buf, row - 1, row, false)[1] or ""
    if col >= #line then
      return ""
    end
    return "<Del>"
  end, { buffer = form_buf, expr = true, nowait = true, silent = true })

  vim.keymap.set("n", "dd", function()
    if s.applying then return end
    local row = api.nvim_win_get_cursor(s.form_win)[1]
    api.nvim_buf_set_lines(form_buf, row - 1, row, false, { "" })
    paint_form_labels(s)
    trigger_preview(s)
  end, { buffer = form_buf, nowait = true, silent = true })

  vim.keymap.set("n", "o", "<Nop>", { buffer = form_buf, nowait = true, silent = true })
  vim.keymap.set("n", "O", "<Nop>", { buffer = form_buf, nowait = true, silent = true })

  -- Navigate between the 3 form fields cleanly with Enter
  vim.keymap.set("i", "<CR>", function()
    read_form(s)
    local row = api.nvim_win_get_cursor(s.form_win)[1]
    if row < 3 then
      local next_line = api.nvim_buf_get_lines(form_buf, row, row + 1, false)[1] or ""
      api.nvim_win_set_cursor(s.form_win, { row + 1, #next_line })
    else
      vim.cmd("stopinsert")
      if api.nvim_win_is_valid(s.preview_win) then
        api.nvim_set_current_win(s.preview_win)
      end
    end
  end, { buffer = form_buf, nowait = true, silent = true })

  -- Open file from preview on <CR>
  vim.keymap.set("n", "<CR>", function()
    local row = api.nvim_win_get_cursor(s.preview_win)[1]
    local target = s.targets[row]
    if not target then
      return
    end
    local path = vim.fs.joinpath(s.root, target.path)
    close_session(s)
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    pcall(api.nvim_win_set_cursor, 0, { target.line, math.max(0, (target.col or 1) - 1) })
    pcall(vim.cmd, "normal! zz")
  end, { buffer = preview_buf, nowait = true, silent = true })

  s.augroup = api.nvim_create_augroup("WeldReplace_" .. form_buf, { clear = true })
  api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    group = s.augroup,
    buffer = form_buf,
    callback = function()
      trigger_preview(s)
    end,
  })
  api.nvim_create_autocmd("VimResized", {
    group = s.augroup,
    callback = function()
      if s.closed then return end
      local nl = compute_layout()
      if api.nvim_win_is_valid(s.form_win) then
        pcall(api.nvim_win_set_config, s.form_win, nl.form)
      end
      if api.nvim_win_is_valid(s.preview_win) then
        pcall(api.nvim_win_set_config, s.preview_win, nl.preview)
      end
      update_titles(s)
    end,
  })

  paint_form_labels(s)
  trigger_preview(s)

  local initial_row = (opts.search and opts.search ~= "") and 2 or 1
  local initial_line = api.nvim_buf_get_lines(form_buf, initial_row - 1, initial_row, false)[1] or ""
  api.nvim_win_set_cursor(form_win, { initial_row, #initial_line })
  pcall(vim.cmd, "startinsert!")

  return s
end

function M.setup()
  vim.keymap.set({ "n", "x" }, "<leader>sr", function()
    local sel = get_visual_selection()
    if sel then
      local esc = api.nvim_replace_termcodes("<Esc>", true, false, true)
      api.nvim_feedkeys(esc, "nx", false)
    end
    M.open({ search = sel or "" })
  end, { desc = "Search and Replace" })

  vim.api.nvim_create_user_command("WeldReplace", function(cmd)
    M.open({ search = vim.trim(cmd.args or "") })
  end, { nargs = "?", desc = "Open Rust-powered Search & Replace" })

  return M
end

return M
