local M = {}
local api, levels = vim.api, vim.log.levels
local history, toasts, dialogs = {}, {}, {}
local leaving = false

local function single(text)
  return vim.trim(tostring(text):gsub("[\r\n]+", " "))
end

local function dimensions(width, height)
  return math.max(1, math.min(width, vim.o.columns - 4)), math.max(1, math.min(height, vim.o.lines - 5))
end

local function float(lines, title, width, height, opts)
  opts = opts or {}
  width, height = dimensions(width, height)
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = opts.editable == true
  local win = api.nvim_open_win(buf, not opts.toast, {
    relative = "editor",
    style = "minimal",
    border = "rounded",
    title = " " .. single(title) .. " ",
    title_pos = "left",
    row = opts.row or math.floor((vim.o.lines - height - 3) / 2),
    col = opts.toast and vim.o.columns - width - 3 or math.floor((vim.o.columns - width - 2) / 2),
    width = width,
    height = height,
    focusable = not opts.toast,
    mouse = not opts.toast,
    zindex = opts.toast and 60 or 70,
  })
  local wo = vim.wo[win]
  wo.wrap, wo.scrolloff, wo.sidescrolloff = opts.toast == true, 0, 0
  if opts.toast then
    wo.winhighlight = "Normal:NormalFloat,NormalNC:NormalFloat,FloatBorder:FloatBorder,FloatTitle:"
      .. (opts.color or "FloatTitle")
  else
    wo.winhighlight = "Normal:NormalFloat,NormalNC:NormalFloat,FloatBorder:FloatBorder,FloatTitle:FloatTitle,CursorLine:WeldPickerSelection"
  end
  return win, buf
end

local function close(win)
  if api.nvim_win_is_valid(win) then
    api.nvim_win_close(win, true)
  end
end

local function bind(buf, modes, keys, fn)
  for _, key in ipairs(keys) do
    vim.keymap.set(modes, key, fn, { buffer = buf, silent = true, nowait = true })
  end
end

local function dialog(lines, title, width, height, opts, callback)
  local previous, mode = api.nvim_get_current_win(), api.nvim_get_mode().mode
  vim.cmd.stopinsert()
  local win, buf = float(lines, title, width, height, opts)
  local function finish(...)
    if not dialogs[win] then
      return
    end
    dialogs[win] = nil
    local focused = api.nvim_get_current_win() == win
    if focused then
      vim.cmd.stopinsert()
    end
    close(win)
    if leaving then
      return
    end
    if focused and api.nvim_win_is_valid(previous) then
      api.nvim_set_current_win(previous)
      if mode:match("^[it]") then
        vim.cmd.startinsert()
      end
    end
    callback(...)
  end
  dialogs[win] = finish
  local function cancel()
    finish(nil, nil)
  end
  bind(buf, { "i", "n" }, { "<Esc>", "<C-c>" }, cancel)
  bind(buf, "n", { "q" }, cancel)
  api.nvim_create_autocmd("WinClosed", { pattern = tostring(win), once = true, callback = vim.schedule_wrap(cancel) })
  return win, buf, finish
end

local function input(opts, confirm)
  opts = opts or {}
  local value = opts.default or ""
  local win, buf, finish = dialog({ value }, opts.prompt or "Input", 60, 1, { editable = true }, function(text)
    confirm(text)
  end)
  bind(buf, { "i", "n" }, { "<CR>" }, function()
    finish(api.nvim_buf_get_lines(buf, 0, 1, false)[1])
  end)
  api.nvim_win_set_cursor(win, { 1, #value })
  vim.cmd("startinsert!")
end

local function select_item(items, opts, choose)
  if #items == 0 then
    return choose(nil, nil)
  end
  opts = opts or {}
  local labels, width = {}, 44
  for i, item in ipairs(items) do
    labels[i] = single((opts.format_item or tostring)(item))
    width = math.min(90, math.max(width, vim.fn.strdisplaywidth(labels[i]) + 4))
  end
  local max_h = math.max(1, math.min(#items, 14, vim.o.lines - vim.o.cmdheight - 8))
  local height
  width, height = dimensions(width, max_h)
  local total_h = height + 5
  local avail_h = math.max(total_h, vim.o.lines - vim.o.cmdheight - 1)
  local row = math.max(0, math.min(math.floor((avail_h - total_h) / 2), avail_h - total_h))
  local title = (opts.prompt or "Select") .. "  / filter"
  local filter
  local win, buf, finish = dialog({}, title, width, height, { row = row }, function(item, index)
    if filter then
      close(filter)
    end
    choose(item, index)
  end)
  vim.wo[win].cursorline = true
  local indices, last_query = {}, nil
  local function update(query)
    if query == last_query or not api.nvim_win_is_valid(win) then
      return
    end
    last_query = query
    local lines = {}
    indices = {}
    local function append(i)
      indices[#indices + 1] = i
      lines[#lines + 1] = "  " .. labels[i]
    end
    if query == "" then
      for i = 1, #items do
        append(i)
      end
    else
      for _, match in ipairs(require("weld.bridge").fuzzy_rank(query, labels, #labels)) do
        append(match.index)
      end
    end
    if #lines == 0 then
      lines[1] = "  No matches"
    end
    vim.bo[buf].modifiable = true
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable = false
    api.nvim_win_set_cursor(win, { 1, 0 })
  end
  -- TextChangedI can lag behind a rapid sequence of typed keys and Enter.
  local function sync(target)
    if target ~= buf then
      update(api.nvim_buf_get_lines(target, 0, 1, false)[1])
    end
  end
  local function controls(target, modes, done)
    local function move(step)
      return function()
        sync(target)
        local pos = api.nvim_win_get_cursor(win)[1]
        if #indices > 0 then
          api.nvim_win_set_cursor(win, { (pos - 1 + step) % #indices + 1, 0 })
        end
      end
    end
    bind(target, modes, { "<C-j>", "<Down>" }, move(1))
    bind(target, modes, { "<C-k>", "<Up>" }, move(-1))
    bind(target, "n", { "j" }, move(1))
    bind(target, "n", { "k" }, move(-1))
    bind(target, modes, { "<CR>" }, function()
      sync(target)
      local i = indices[api.nvim_win_get_cursor(win)[1]]
      if i then
        done(i)
      end
    end)
  end
  local function pick(i)
    finish(items[i], i)
  end
  local function search()
    if filter then
      return
    end
    local target, done
    filter, target, done = dialog({ "" }, "Filter", width, 1, { editable = true, row = row + height + 2 }, function(i)
      filter = nil
      if i then
        pick(i)
      else
        finish(nil, nil)
      end
    end)
    controls(target, { "i", "n" }, done)
    api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
      buffer = target,
      callback = function()
        sync(target)
      end,
    })
    vim.cmd.startinsert()
  end
  update("")
  controls(buf, "n", pick)
  bind(buf, "n", { "/" }, search)
  if #items > 6 then
    search()
  end
end

local styles = {
  [levels.ERROR] = { "", "DiagnosticError", "Error" },
  [levels.WARN] = { "", "DiagnosticWarn", "Warning" },
  [levels.INFO] = { "", "DiagnosticInfo", "Info" },
  [levels.DEBUG] = { "", "DiagnosticHint", "Debug" },
  [levels.TRACE] = { "", "DiagnosticHint", "Trace" },
}

local function remove(index)
  local toast = table.remove(toasts, index)
  if not toast.timer:is_closing() then
    toast.timer:close()
  end
  close(toast.win)
end

function M.dismiss()
  for i = #toasts, 1, -1 do
    remove(i)
  end
end

local function stack()
  local row = 1
  local max_bottom = vim.o.lines - vim.o.cmdheight - 1
  for i = #toasts, 1, -1 do
    local win = toasts[i].win
    if not api.nvim_win_is_valid(win) or row + api.nvim_win_get_height(win) + 2 > max_bottom then
      remove(i)
    else
      api.nvim_win_set_config(
        win,
        { relative = "editor", row = row, col = vim.o.columns - api.nvim_win_get_width(win) - 3 }
      )
      row = row + api.nvim_win_get_height(win) + 2
    end
  end
end

local function notify(msg, level, opts)
  if leaving then
    return
  end
  if vim.in_fast_event() then
    return vim.schedule(function()
      notify(msg, level, opts)
    end)
  end
  level = level or levels.INFO
  local style = styles[level] or styles[levels.INFO]
  local title = single((opts or {}).title or style[3])
  msg = tostring(msg)
  history[#history + 1] = { timestamp = os.time(), level = level, title = title, msg = msg }
  if #history > 100 then
    table.remove(history, 1)
  end
  if #api.nvim_list_uis() == 0 then
    api.nvim_echo({ { title .. ": " .. msg, style[2] } }, true, {})
    return
  end
  local raw_lines = vim.split(msg, "\n", { plain = true })
  local lines = {}
  local max_w = math.max(24, vim.fn.strdisplaywidth(title) + 5)
  for i, line in ipairs(raw_lines) do
    local padded = " " .. line .. " "
    lines[i] = padded
    max_w = math.max(max_w, vim.fn.strdisplaywidth(padded))
  end
  local width = dimensions(math.min(60, max_w), 1)
  local height = 0
  for _, line in ipairs(lines) do
    height = height + math.max(1, math.ceil(vim.fn.strdisplaywidth(line) / width))
    if height >= 6 then
      break
    end
  end
  local win =
    float(lines, style[1] .. " " .. title, width, math.min(6, math.max(1, height)), { toast = true, color = style[2], row = 1 })
  local ok_h, measured = pcall(api.nvim_win_text_height, win, {})
  if ok_h and measured and measured.all then
    local target_h = math.min(6, math.max(1, measured.all))
    if target_h ~= api.nvim_win_get_height(win) then
      pcall(api.nvim_win_set_height, win, target_h)
    end
  end
  local timer = vim.defer_fn(function()
    for i, toast in ipairs(toasts) do
      if toast.win == win then
        remove(i)
        stack()
        break
      end
    end
  end, level == levels.ERROR and 5000 or 3500)
  toasts[#toasts + 1] = { win = win, timer = timer }
  stack()
end

function M.history()
  local lines = {}
  for i = #history, 1, -1 do
    local entry = history[i]
    local style = styles[entry.level] or styles[levels.INFO]
    lines[#lines + 1] = os.date("%H:%M:%S", entry.timestamp) .. "  " .. style[1] .. "  " .. entry.title
    for _, line in ipairs(vim.split(entry.msg, "\n", { plain = true })) do
      lines[#lines + 1] = "  " .. line
    end
    lines[#lines + 1] = ""
  end
  if #lines == 0 then
    lines[1] = "  No notifications"
  end
  local win = dialog(lines, "Notifications", 88, math.min(#lines, 24), {}, function() end)
  vim.wo[win].wrap = true
end

function M.setup()
  vim.ui.input, vim.ui.select, vim.notify = input, select_item, notify
  vim.keymap.set("n", "<leader>n", M.history, { desc = "Notification History" })
  vim.keymap.set("n", "<leader>un", M.dismiss, { desc = "Dismiss Notifications" })
  local group = api.nvim_create_augroup("WeldUI", { clear = true })
  api.nvim_create_autocmd("VimResized", { group = group, callback = stack })
  api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      leaving = true
      M.dismiss()
      for _, finish in pairs(dialogs) do
        finish()
      end
    end,
  })
end

return M
