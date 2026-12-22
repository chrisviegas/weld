local bridge = require("weld.bridge")

local M = {}

local NS_RESULTS = vim.api.nvim_create_namespace("weld_picker_results")
local NS_PREVIEW = vim.api.nvim_create_namespace("weld_picker_preview")
local NS_PROMPT = vim.api.nvim_create_namespace("weld_picker_prompt")

local MAX_DISPLAY = 500
local MAX_PREVIEW_LINES = 5000
local MAX_PREVIEW_BYTES = 1024 * 1024 -- 1 MiB
local GREP_DEBOUNCE_MS = 40
local PREVIEW_DEBOUNCE_MS = 20

local active_session = nil
local last_state = nil
local highlights_initialized = false

function M.setup_highlights()
  if highlights_initialized then
    return
  end
  highlights_initialized = true

  local links = {
    WeldPickerPrompt = "FloatTitle",
    WeldPickerBorder = "FloatBorder",
    WeldPickerMatch = "IncSearch",
    WeldPickerDir = "Comment",
    WeldPickerLineNr = "LineNr",
    WeldPickerPreviewLine = "CursorLine",
    WeldPickerSelection = "Visual",
  }
  for group, target in pairs(links) do
    vim.api.nvim_set_hl(0, group, { link = target, default = true })
  end
end

local function utf8_char_len(str, byte_idx_1based)
  local b = string.byte(str, byte_idx_1based)
  if not b then
    return 0
  end
  if b < 0x80 then
    return 1
  elseif b < 0xE0 then
    return 2
  elseif b < 0xF0 then
    return 3
  else
    return 4
  end
end

local function sanitize_line(s)
  if type(s) ~= "string" then
    return ""
  end
  return (s:gsub("[\r\n]", " "))
end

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

local function resolve_path(item, root)
  if not item or not item.path or item.path == "" then
    return nil
  end
  local p = item.path
  if vim.startswith(p, "/") or p:match("^%a:[/\\]") then
    return p
  end
  if root and root ~= "" then
    return vim.fs.normalize(root .. "/" .. p)
  end
  return vim.fs.normalize(p)
end

local function is_binary_lines(lines)
  local checked = 0
  for i = 1, math.min(#lines, 20) do
    local l = lines[i]
    if l:find("\0", 1, true) then
      return true
    end
    checked = checked + #l
    if checked >= 2048 then
      break
    end
  end
  return false
end

local function compute_layout(want_preview)
  local cols = math.max(20, vim.o.columns)
  local lines = math.max(10, vim.o.lines)

  local total_w = math.min(math.max(math.floor(cols * 0.85), 40), math.max(20, cols - 4))
  local total_h = math.min(math.max(math.floor((lines - 2) * 0.80), 10), math.max(8, lines - 4))

  local start_col = math.max(0, math.floor((cols - total_w) / 2))
  local start_row = math.max(0, math.floor((lines - total_h) / 2) - 1)

  local show_preview = want_preview and cols >= 90 and total_w >= 60

  local prompt_h = 1
  local prompt_outer_h = prompt_h + 2
  local results_h = math.max(1, total_h - prompt_outer_h - 2)

  if show_preview then
    local left_outer = math.max(24, math.floor(total_w * 0.45))
    local gap = 0
    local right_outer = math.max(24, total_w - left_outer - gap)
    local left_w = math.max(10, left_outer - 2)
    local right_w = math.max(10, right_outer - 2)
    local preview_h = math.max(1, total_h - 2)

    return {
      show_preview = true,
      prompt = {
        relative = "editor",
        row = start_row,
        col = start_col,
        width = left_w,
        height = prompt_h,
        style = "minimal",
        border = "rounded",
        zindex = 50,
      },
      results = {
        relative = "editor",
        row = start_row + prompt_outer_h,
        col = start_col,
        width = left_w,
        height = results_h,
        style = "minimal",
        border = "rounded",
        zindex = 50,
      },
      preview = {
        relative = "editor",
        row = start_row,
        col = start_col + left_outer + gap,
        width = right_w,
        height = preview_h,
        style = "minimal",
        border = "rounded",
        zindex = 50,
      },
    }
  end

  local full_w = math.max(10, total_w - 2)
  return {
    show_preview = false,
    prompt = {
      relative = "editor",
      row = start_row,
      col = start_col,
      width = full_w,
      height = prompt_h,
      style = "minimal",
      border = "rounded",
      zindex = 50,
    },
    results = {
      relative = "editor",
      row = start_row + prompt_outer_h,
      col = start_col,
      width = full_w,
      height = results_h,
      style = "minimal",
      border = "rounded",
      zindex = 50,
    },
    preview = nil,
  }
end

local Session = {}
Session.__index = Session

function Session:is_valid(gen)
  if self.closed then
    return false
  end
  if gen ~= nil and gen ~= self.gen then
    return false
  end
  return true
end

function Session:track_job(job_id)
  if self.active_job_id and self.active_job_id ~= job_id then
    pcall(bridge.cancel, self.active_job_id)
  end
  self.active_job_id = job_id
end

function Session:cancel_job()
  if self.active_job_id then
    pcall(bridge.cancel, self.active_job_id)
    self.active_job_id = nil
  end
end

function Session:get_selected()
  if not self.filtered or #self.filtered == 0 then
    return nil
  end
  local idx = math.max(1, math.min(self.selected, #self.filtered))
  return self.filtered[idx]
end

function Session:update_prompt_title()
  if self.closed or not self.prompt_win or not vim.api.nvim_win_is_valid(self.prompt_win) then
    return
  end

  local title = self.spec.title or "Picker"
  local count_str
  if self.loading then
    count_str = "loading..."
  elseif self.status_msg and self.status_msg ~= "" then
    count_str = self.status_msg
  elseif self.spec.mode == "live" then
    count_str = tostring(#self.filtered) .. (self.truncated and "+" or "")
  else
    local total = #self.items
    if total > 0 and #self.filtered ~= total then
      count_str = string.format("%d/%d%s", #self.filtered, total, self.truncated and "+" or "")
    else
      count_str = tostring(#self.filtered) .. (self.truncated and "+" or "")
    end
  end

  local root_label = ""
  if self.spec.root and self.spec.root ~= "" then
    local base = vim.fn.fnamemodify(self.spec.root, ":t")
    if base ~= "" then
      root_label = " [" .. base .. "]"
    end
  end

  local full_title = string.format(" %s (%s)%s ", title, count_str, root_label)
  pcall(vim.api.nvim_win_set_config, self.prompt_win, {
    title = { { full_title, "WeldPickerPrompt" } },
    title_pos = "left",
  })
end

function Session:set_loading(flag)
  if self.closed then
    return
  end
  self.loading = flag and true or false
  self:update_prompt_title()
end

function Session:set_status(msg)
  if self.closed then
    return
  end
  self.status_msg = msg
  self:update_prompt_title()
end

function Session:render_preview_now()
  if self.closed or not self.preview_win or not vim.api.nvim_win_is_valid(self.preview_win) then
    return
  end
  if not self.preview_buf or not vim.api.nvim_buf_is_valid(self.preview_buf) then
    return
  end

  local item = self:get_selected()
  vim.api.nvim_buf_clear_namespace(self.preview_buf, NS_PREVIEW, 0, -1)
  pcall(vim.treesitter.stop, self.preview_buf)

  local function set_preview_lines(lines, title, ft, target_line, col_start, col_end)
    if self.closed or not vim.api.nvim_buf_is_valid(self.preview_buf) then
      return
    end
    vim.bo[self.preview_buf].modifiable = true
    vim.api.nvim_buf_set_lines(self.preview_buf, 0, -1, false, lines)
    vim.bo[self.preview_buf].modifiable = false

    pcall(vim.api.nvim_win_set_config, self.preview_win, {
      title = { { " " .. (title or "Preview") .. " ", "WeldPickerPrompt" } },
      title_pos = "left",
    })

    if ft and ft ~= "" then
      local lang = vim.treesitter.language.get_lang(ft) or ft
      local ok_ts = pcall(vim.treesitter.start, self.preview_buf, lang)
      if not ok_ts then
        pcall(function()
          vim.bo[self.preview_buf].syntax = ft
        end)
      end
    else
      pcall(function()
        vim.bo[self.preview_buf].syntax = ""
      end)
    end

    local line_count = #lines
    if target_line and target_line >= 1 and line_count > 0 then
      local clamped = math.max(1, math.min(target_line, line_count))
      pcall(vim.api.nvim_buf_set_extmark, self.preview_buf, NS_PREVIEW, clamped - 1, 0, {
        line_hl_group = "WeldPickerPreviewLine",
        priority = 100,
      })

      if col_start and col_end and col_end > col_start then
        local line_str = lines[clamped] or ""
        local s0 = math.max(0, math.min(col_start - 1, #line_str))
        local e0 = math.max(s0, math.min(col_end - 1, #line_str))
        if e0 > s0 then
          pcall(vim.api.nvim_buf_set_extmark, self.preview_buf, NS_PREVIEW, clamped - 1, s0, {
            end_row = clamped - 1,
            end_col = e0,
            hl_group = "WeldPickerMatch",
            priority = 200,
          })
        end
      end

      pcall(vim.api.nvim_win_set_cursor, self.preview_win, { clamped, 0 })
      pcall(vim.api.nvim_win_call, self.preview_win, function()
        vim.cmd("normal! zz")
      end)
    else
      pcall(vim.api.nvim_win_set_cursor, self.preview_win, { 1, 0 })
    end
  end

  if not item then
    set_preview_lines({ "" }, "Preview", nil, nil)
    return
  end

  if item.preview_lines then
    set_preview_lines(
      item.preview_lines,
      item.preview_title or "Preview",
      item.preview_ft,
      item.line,
      item.col,
      item.end_col
    )
    return
  end

  local abs_path = resolve_path(item, self.spec.root)
  local rel_title = item.preview_title
  if not rel_title then
    if abs_path and self.spec.root and vim.startswith(abs_path, self.spec.root .. "/") then
      rel_title = abs_path:sub(#self.spec.root + 2)
    elseif abs_path then
      rel_title = vim.fn.fnamemodify(abs_path, ":~:.")
    elseif item.bufnr then
      rel_title = "[Buffer " .. tostring(item.bufnr) .. "]"
    else
      rel_title = "Preview"
    end
  end

  -- Prefer loaded buffer if bufnr is given and loaded
  if item.bufnr and vim.api.nvim_buf_is_valid(item.bufnr) and vim.api.nvim_buf_is_loaded(item.bufnr) then
    local total = vim.api.nvim_buf_line_count(item.bufnr)
    local capped = math.min(total, MAX_PREVIEW_LINES)
    local lines = vim.api.nvim_buf_get_lines(item.bufnr, 0, capped, false)
    local ft = vim.bo[item.bufnr].filetype
    if (not ft or ft == "") and abs_path then
      ft = vim.filetype.match({ filename = abs_path, buf = self.preview_buf })
    end
    set_preview_lines(lines, rel_title, ft, item.line, item.col, item.end_col)
    return
  end

  if not abs_path then
    set_preview_lines({ item.display or item.text or "" }, rel_title, nil, nil)
    return
  end

  local stat = vim.uv.fs_stat(abs_path)
  if not stat or stat.type ~= "file" then
    set_preview_lines({ "[Not a readable file]" }, rel_title, nil, nil)
    return
  end

  if stat.size and stat.size > MAX_PREVIEW_BYTES then
    local ok_head, head_lines = pcall(vim.fn.readfile, abs_path, "", 200)
    if ok_head and type(head_lines) == "table" then
      table.insert(head_lines, 1, string.format("[File truncated: %.1f MiB]", stat.size / (1024 * 1024)))
      set_preview_lines(head_lines, rel_title, nil, nil)
    else
      set_preview_lines({ "[File too large to preview]" }, rel_title, nil, nil)
    end
    return
  end

  local ok_read, lines = pcall(vim.fn.readfile, abs_path, "", MAX_PREVIEW_LINES)
  if not ok_read or type(lines) ~= "table" then
    set_preview_lines({ "[Unable to read file]" }, rel_title, nil, nil)
    return
  end

  if is_binary_lines(lines) then
    set_preview_lines({ "[Binary file]" }, rel_title, nil, nil)
    return
  end

  local ft = vim.filetype.match({ filename = abs_path, buf = self.preview_buf })
  set_preview_lines(lines, rel_title, ft, item.line, item.col, item.end_col)
end

function Session:schedule_preview()
  if self.closed or not self.preview_win then
    return
  end
  self.preview_timer = stop_timer(self.preview_timer)
  local timer = vim.uv.new_timer()
  self.preview_timer = timer
  timer:start(PREVIEW_DEBOUNCE_MS, 0, function()
    self.preview_timer = stop_timer(self.preview_timer)
    vim.schedule(function()
      if not self.closed then
        self:render_preview_now()
      end
    end)
  end)
end

function Session:render_results()
  if self.closed or not self.results_buf or not vim.api.nvim_buf_is_valid(self.results_buf) then
    return
  end

  local count = #self.filtered
  local lines = {}
  if count == 0 then
    lines[1] = ""
    self.selected = 1
  else
    self.selected = math.max(1, math.min(self.selected, count))
    for i = 1, count do
      local item = self.filtered[i]
      lines[i] = sanitize_line(item.display or item.text or "")
    end
  end

  vim.bo[self.results_buf].modifiable = true
  vim.api.nvim_buf_set_lines(self.results_buf, 0, -1, false, lines)
  vim.bo[self.results_buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(self.results_buf, NS_RESULTS, 0, -1)

  for i = 1, count do
    local item = self.filtered[i]
    local line_str = lines[i]
    local line_len = #line_str

    if item.highlights then
      for _, hl in ipairs(item.highlights) do
        local s = math.max(0, math.min(hl[1] or 0, line_len))
        local e = math.max(s, math.min(hl[2] or 0, line_len))
        if e > s and hl[3] then
          pcall(vim.api.nvim_buf_set_extmark, self.results_buf, NS_RESULTS, i - 1, s, {
            end_row = i - 1,
            end_col = e,
            hl_group = hl[3],
            priority = 100,
          })
        end
      end
    end

    local positions = item.positions
    if positions and #positions > 0 then
      local offset = item.match_offset or 0
      for _, pos in ipairs(positions) do
        local col_s = pos + offset
        if col_s >= 0 and col_s < line_len then
          local clen = utf8_char_len(line_str, col_s + 1)
          local col_e = math.min(col_s + math.max(1, clen), line_len)
          pcall(vim.api.nvim_buf_set_extmark, self.results_buf, NS_RESULTS, i - 1, col_s, {
            end_row = i - 1,
            end_col = col_e,
            hl_group = "WeldPickerMatch",
            priority = 200,
          })
        end
      end
    end
  end

  if self.results_win and vim.api.nvim_win_is_valid(self.results_win) then
    pcall(vim.api.nvim_win_set_cursor, self.results_win, { self.selected, 0 })
  end

  self:update_prompt_title()
  self:schedule_preview()
end

function Session:apply_fuzzy_filter()
  if self.closed then
    return
  end

  local q = self.query or ""
  if q == "" then
    local out = {}
    local limit = math.min(#self.items, MAX_DISPLAY)
    for i = 1, limit do
      out[i] = self.items[i]
    end
    self.filtered = out
    self.selected = 1
    self:render_results()
    return
  end

  if #self.item_texts == 0 then
    self.filtered = {}
    self.selected = 1
    self:render_results()
    return
  end

  local ok, ranked = pcall(bridge.fuzzy_rank, q, self.item_texts, MAX_DISPLAY)
  if not ok or type(ranked) ~= "table" then
    self.filtered = {}
    self.selected = 1
    self:render_results()
    return
  end

  local out = {}
  for i = 1, #ranked do
    local r = ranked[i]
    local orig = self.items[r.index]
    if orig then
      local copy = vim.tbl_extend("keep", { positions = r.positions or {} }, orig)
      out[#out + 1] = copy
    end
  end

  self.filtered = out
  self.selected = 1
  self:render_results()
end

function Session:set_items(items, opts)
  if self.closed then
    return
  end
  opts = opts or {}
  self.items = items or {}
  self.item_texts = {}
  for i = 1, #self.items do
    self.item_texts[i] = self.items[i].text or self.items[i].display or ""
  end
  self.truncated = opts.truncated or false
  self.loading = false
  self:apply_fuzzy_filter()
end

function Session:set_filtered(items, opts)
  if self.closed then
    return
  end
  opts = opts or {}
  self.filtered = items or {}
  self.truncated = opts.truncated or false
  self.loading = false
  self.selected = 1
  self:render_results()
end

function Session:move_selection(delta)
  if self.closed or #self.filtered == 0 then
    return
  end
  local count = #self.filtered
  local next_idx = ((self.selected - 1 + delta) % count) + 1
  self.selected = next_idx
  if self.results_win and vim.api.nvim_win_is_valid(self.results_win) then
    pcall(vim.api.nvim_win_set_cursor, self.results_win, { self.selected, 0 })
  end
  self:schedule_preview()
end

function Session:jump_selection(idx)
  if self.closed or #self.filtered == 0 then
    return
  end
  self.selected = math.max(1, math.min(idx, #self.filtered))
  if self.results_win and vim.api.nvim_win_is_valid(self.results_win) then
    pcall(vim.api.nvim_win_set_cursor, self.results_win, { self.selected, 0 })
  end
  self:schedule_preview()
end

function Session:scroll_preview(direction)
  if self.closed or not self.preview_win or not vim.api.nvim_win_is_valid(self.preview_win) then
    return
  end
  local height = vim.api.nvim_win_get_height(self.preview_win)
  local step = math.max(1, math.floor(height / 2)) * direction
  pcall(vim.api.nvim_win_call, self.preview_win, function()
    local line_count = vim.api.nvim_buf_line_count(self.preview_buf)
    local cur = vim.api.nvim_win_get_cursor(self.preview_win)[1]
    local target = math.max(1, math.min(line_count, cur + step))
    vim.api.nvim_win_set_cursor(self.preview_win, { target, 0 })
    vim.cmd("normal! zz")
  end)
end

function Session:on_prompt_change()
  if self.closed or not self.prompt_buf or not vim.api.nvim_buf_is_valid(self.prompt_buf) then
    return
  end

  local lines = vim.api.nvim_buf_get_lines(self.prompt_buf, 0, -1, false)
  if #lines > 1 then
    local joined = table.concat(lines, " ")
    vim.api.nvim_buf_set_lines(self.prompt_buf, 0, -1, false, { joined })
    lines = { joined }
  end
  local query = lines[1] or ""
  if query == self.query and self._query_initialized then
    return
  end
  self._query_initialized = true
  self.query = query

  if last_state and (self.source_name or self.source_resume_fn) then
    last_state.query = query
  end

  if self.spec.mode == "live" then
    self.query_timer = stop_timer(self.query_timer)
    self:cancel_job()
    self.gen = self.gen + 1
    local gen = self.gen

    if query == "" then
      self.status_msg = nil
      self:set_filtered({})
      return
    end

    local timer = vim.uv.new_timer()
    self.query_timer = timer
    timer:start(GREP_DEBOUNCE_MS, 0, function()
      self.query_timer = stop_timer(self.query_timer)
      vim.schedule(function()
        if self:is_valid(gen) and type(self.spec.on_query) == "function" then
          self.spec.on_query(self, query, gen)
        end
      end)
    end)
  else
    self:apply_fuzzy_filter()
  end
end

function Session:set_query(query)
  if self.closed or not self.prompt_buf or not vim.api.nvim_buf_is_valid(self.prompt_buf) then
    return
  end
  local clean = sanitize_line(query or "")
  vim.api.nvim_buf_set_lines(self.prompt_buf, 0, -1, false, { clean })
  if self.prompt_win and vim.api.nvim_win_is_valid(self.prompt_win) then
    pcall(vim.api.nvim_win_set_cursor, self.prompt_win, { 1, #clean })
  end
  self:on_prompt_change()
end

function Session:confirm(cmd)
  local item = self:get_selected()
  if not item then
    self:close()
    return
  end

  local was_insert = vim.api.nvim_get_mode().mode:sub(1, 1) == "i"
  local spec = self.spec
  local orig_win = self.orig_win
  local abs_path = resolve_path(item, spec.root)

  self:close()

  if orig_win and vim.api.nvim_win_is_valid(orig_win) then
    pcall(vim.api.nvim_set_current_win, orig_win)
  end

  if type(spec.on_confirm) == "function" then
    spec.on_confirm(item, cmd or "edit")
    return
  end

  cmd = cmd or "edit"
  if item.bufnr and vim.api.nvim_buf_is_valid(item.bufnr) then
    if cmd == "split" then
      vim.cmd("split")
      vim.api.nvim_win_set_buf(0, item.bufnr)
    elseif cmd == "vsplit" then
      vim.cmd("vsplit")
      vim.api.nvim_win_set_buf(0, item.bufnr)
    elseif cmd == "tabedit" then
      vim.cmd("tab split")
      vim.api.nvim_win_set_buf(0, item.bufnr)
    else
      vim.api.nvim_win_set_buf(0, item.bufnr)
    end
  elseif abs_path then
    vim.cmd(cmd .. " " .. vim.fn.fnameescape(abs_path))
  end

  if item.line and item.line >= 1 then
    local target_win = vim.api.nvim_get_current_win()
    local function place_cursor()
      if not vim.api.nvim_win_is_valid(target_win) then
        return
      end
      local buf = vim.api.nvim_win_get_buf(target_win)
      local total = vim.api.nvim_buf_line_count(buf)
      local lnum = math.max(1, math.min(item.line, total))
      local line_str = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
      local col0 = math.max(0, math.min((item.col or 1) - 1, math.max(0, #line_str - 1)))
      pcall(vim.api.nvim_win_set_cursor, target_win, { lnum, col0 })
      pcall(vim.api.nvim_win_call, target_win, function()
        vim.cmd("normal! zz")
      end)
    end
    place_cursor()
    if was_insert then
      -- Re-apply after Neovim finishes exiting Insert mode so the -1 col shift doesn't stick.
      vim.schedule(place_cursor)
    end
  end
end

function Session:send_to_quickfix()
  if self.closed then
    return
  end

  local qf_items = {}
  for _, item in ipairs(self.filtered) do
    local abs_path = resolve_path(item, self.spec.root)
    local entry = {
      lnum = item.line or 1,
      col = item.col or 1,
      text = (item.data and item.data.line_text) or item.display or item.text or "",
    }
    if item.bufnr and vim.api.nvim_buf_is_valid(item.bufnr) then
      entry.bufnr = item.bufnr
    elseif abs_path then
      entry.filename = abs_path
    end
    if entry.filename or entry.bufnr then
      qf_items[#qf_items + 1] = entry
    end
  end

  local title = "Weld: " .. (self.spec.title or "Picker")
  self:close()

  if #qf_items > 0 then
    vim.fn.setqflist({}, " ", { title = title, items = qf_items })
    pcall(vim.cmd, "copen")
  end
end

function Session:close()
  if self.closed then
    return
  end
  self.closed = true

  if self.source_name or self.source_resume_fn then
    last_state = {
      name = self.source_name,
      opts = self.source_opts,
      query = self.query or "",
      resume_fn = self.source_resume_fn,
    }
  end

  self.query_timer = stop_timer(self.query_timer)
  self.preview_timer = stop_timer(self.preview_timer)
  self:cancel_job()

  if self.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, self.augroup)
    self.augroup = nil
  end

  pcall(vim.cmd, "stopinsert")

  local wins = { self.prompt_win, self.results_win, self.preview_win }
  for _, win in ipairs(wins) do
    if win and vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
  self.prompt_win = nil
  self.results_win = nil
  self.preview_win = nil

  local bufs = { self.prompt_buf, self.results_buf, self.preview_buf }
  for _, buf in ipairs(bufs) do
    if buf and vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
  self.prompt_buf = nil
  self.results_buf = nil
  self.preview_buf = nil

  if active_session == self then
    active_session = nil
  end

  if self.orig_win and vim.api.nvim_win_is_valid(self.orig_win) then
    pcall(vim.api.nvim_set_current_win, self.orig_win)
  end
end

local function make_scratch_buf(ft)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].swapfile = false
  vim.bo[buf].buflisted = false
  if ft then
    vim.bo[buf].filetype = ft
  end
  return buf
end

function M.open(spec, meta)
  M.setup_highlights()

  if active_session and not active_session.closed then
    active_session:close()
  end

  meta = meta or {}
  local orig_win = vim.api.nvim_get_current_win()
  local orig_buf = vim.api.nvim_get_current_buf()

  local layout = compute_layout(spec.preview ~= false)

  local prompt_buf = make_scratch_buf("weld_picker_prompt")
  local results_buf = make_scratch_buf("weld_picker_results")
  vim.bo[results_buf].modifiable = false

  local preview_buf = nil
  if layout.show_preview then
    preview_buf = make_scratch_buf("weld_picker_preview")
    vim.bo[preview_buf].modifiable = false
  end

  local picker_winhl = "Normal:NormalFloat,NormalNC:NormalFloat,FloatBorder:FloatBorder,FloatTitle:FloatTitle,CursorLine:WeldPickerSelection"

  local results_win = vim.api.nvim_open_win(results_buf, false, layout.results)
  vim.wo[results_win].cursorline = true
  vim.wo[results_win].wrap = false
  vim.wo[results_win].number = false
  vim.wo[results_win].relativenumber = false
  vim.wo[results_win].signcolumn = "no"
  vim.wo[results_win].foldcolumn = "0"
  vim.wo[results_win].winhighlight = picker_winhl

  local preview_win = nil
  if layout.show_preview and preview_buf then
    preview_win = vim.api.nvim_open_win(preview_buf, false, layout.preview)
    vim.wo[preview_win].wrap = false
    vim.wo[preview_win].number = true
    vim.wo[preview_win].relativenumber = false
    vim.wo[preview_win].signcolumn = "no"
    vim.wo[preview_win].foldcolumn = "0"
    vim.wo[preview_win].winhighlight = picker_winhl
  end

  local prompt_win = vim.api.nvim_open_win(prompt_buf, true, layout.prompt)
  vim.wo[prompt_win].wrap = false
  vim.wo[prompt_win].number = false
  vim.wo[prompt_win].relativenumber = false
  vim.wo[prompt_win].signcolumn = "yes:1"
  vim.wo[prompt_win].foldcolumn = "0"
  vim.wo[prompt_win].winhighlight = picker_winhl

  local session = setmetatable({
    closed = false,
    gen = 1,
    active_job_id = nil,
    query_timer = nil,
    preview_timer = nil,
    orig_win = orig_win,
    orig_buf = orig_buf,
    prompt_buf = prompt_buf,
    prompt_win = prompt_win,
    results_buf = results_buf,
    results_win = results_win,
    preview_buf = preview_buf,
    preview_win = preview_win,
    items = {},
    item_texts = {},
    filtered = {},
    selected = 1,
    loading = false,
    truncated = false,
    status_msg = nil,
    query = "",
    _query_initialized = false,
    spec = spec,
    source_name = meta.name,
    source_opts = meta.opts,
    source_resume_fn = meta.resume_fn,
  }, Session)

  active_session = session

  if meta.name or meta.resume_fn then
    last_state = {
      name = meta.name,
      opts = meta.opts,
      query = spec.initial_query or "",
      resume_fn = meta.resume_fn,
    }
  end

  -- Prompt sign/prefix visual hint via extmark on column 0 (non-intrusive)
  pcall(vim.api.nvim_buf_set_extmark, prompt_buf, NS_PROMPT, 0, 0, {
    sign_text = " ",
    sign_hl_group = "WeldPickerPrompt",
  })

  -- Keymaps on prompt and results buffers
  local function bind_maps(buf)
    local opts_base = { buffer = buf, nowait = true, silent = true }

    local function map(modes, lhs, rhs)
      vim.keymap.set(modes, lhs, rhs, opts_base)
    end

    map({ "i", "n" }, "<C-j>", function() session:move_selection(1) end)
    map({ "i", "n" }, "<Down>", function() session:move_selection(1) end)
    map({ "i", "n" }, "<C-k>", function() session:move_selection(-1) end)
    map({ "i", "n" }, "<Up>", function() session:move_selection(-1) end)

    map({ "i", "n" }, "<CR>", function() session:confirm("edit") end)
    map({ "i", "n" }, "<C-s>", function() session:confirm("split") end)
    map({ "i", "n" }, "<C-v>", function() session:confirm("vsplit") end)
    map({ "i", "n" }, "<C-t>", function() session:confirm("tabedit") end)
    map({ "i", "n" }, "<C-q>", function() session:send_to_quickfix() end)

    map({ "i", "n" }, "<C-u>", function() session:scroll_preview(-1) end)
    map({ "i", "n" }, "<C-d>", function() session:scroll_preview(1) end)

    map({ "i", "n" }, "<Esc>", function() session:close() end)
    map({ "i", "n" }, "<C-c>", function() session:close() end)

    map("n", "j", function() session:move_selection(1) end)
    map("n", "k", function() session:move_selection(-1) end)
    map("n", "q", function() session:close() end)
    map("n", "G", function() session:jump_selection(#session.filtered) end)
    map("n", "gg", function() session:jump_selection(1) end)

    if spec.actions then
      for lhs, action in pairs(spec.actions) do
        local modes = action.modes or { "i", "n" }
        local fn = type(action) == "function" and action or action.fn
        if type(fn) == "function" then
          map(modes, lhs, function()
            if not session.closed then
              fn(session, session:get_selected())
            end
          end)
        end
      end
    end
  end

  bind_maps(prompt_buf)
  bind_maps(results_buf)

  -- Autocmds for prompt changes, resize, and cleanup
  local augroup = vim.api.nvim_create_augroup("WeldPicker_" .. tostring(prompt_buf), { clear = true })
  session.augroup = augroup

  vim.api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    group = augroup,
    buffer = prompt_buf,
    callback = function()
      session:on_prompt_change()
    end,
  })

  vim.api.nvim_create_autocmd("VimResized", {
    group = augroup,
    callback = function()
      if session.closed then
        return
      end
      local new_layout = compute_layout(spec.preview ~= false)
      if session.prompt_win and vim.api.nvim_win_is_valid(session.prompt_win) then
        pcall(vim.api.nvim_win_set_config, session.prompt_win, new_layout.prompt)
      end
      if session.results_win and vim.api.nvim_win_is_valid(session.results_win) then
        pcall(vim.api.nvim_win_set_config, session.results_win, new_layout.results)
      end
      if new_layout.preview then
        if not session.preview_buf or not vim.api.nvim_buf_is_valid(session.preview_buf) then
          session.preview_buf = make_scratch_buf("weld_picker_preview")
          vim.bo[session.preview_buf].modifiable = false
        end
        if not session.preview_win or not vim.api.nvim_win_is_valid(session.preview_win) then
          session.preview_win = vim.api.nvim_open_win(session.preview_buf, false, new_layout.preview)
          vim.wo[session.preview_win].wrap = false
          vim.wo[session.preview_win].number = true
          vim.wo[session.preview_win].relativenumber = false
          vim.wo[session.preview_win].signcolumn = "no"
          vim.wo[session.preview_win].foldcolumn = "0"
          vim.wo[session.preview_win].winhighlight = picker_winhl
          session:render_preview_now()
        else
          pcall(vim.api.nvim_win_set_config, session.preview_win, new_layout.preview)
        end
      else
        session.preview_timer = stop_timer(session.preview_timer)
        if session.preview_win and vim.api.nvim_win_is_valid(session.preview_win) then
          pcall(vim.api.nvim_win_close, session.preview_win, true)
        end
        session.preview_win = nil
      end
      session:update_prompt_title()
    end,
  })

  vim.api.nvim_create_autocmd("BufLeave", {
    group = augroup,
    buffer = prompt_buf,
    callback = function()
      vim.schedule(function()
        if session.closed then
          return
        end
        local cur_win = vim.api.nvim_get_current_win()
        if cur_win ~= session.prompt_win and cur_win ~= session.results_win and cur_win ~= session.preview_win then
          session:close()
        end
      end)
    end,
  })

  session:update_prompt_title()

  -- Initialize source
  if type(spec.on_open) == "function" then
    spec.on_open(session)
  end

  -- Apply initial query if provided
  if spec.initial_query and spec.initial_query ~= "" then
    session:set_query(spec.initial_query)
  end

  pcall(vim.cmd, "startinsert!")

  return session
end

function M.current()
  if active_session and not active_session.closed then
    return active_session
  end
  return nil
end

function M.get_last_state()
  return last_state
end

return M
