-- Project-scoped file bookmarks with atomic JSON persistence and floating quick menu.
local M = {}

local NS_MENU = vim.api.nvim_create_namespace("weld_harpoon_menu")

local config = {
  state_file = nil,
}

local menu_state = {
  win = nil,
  buf = nil,
  orig_win = nil,
  augroup = nil,
  root = nil,
}

local function get_state_file()
  if config.state_file and config.state_file ~= "" then
    return vim.fs.normalize(config.state_file)
  end
  return vim.fs.normalize(vim.fn.stdpath("state") .. "/weld/harpoon.json")
end

local function get_root(opts)
  opts = opts or {}
  if opts.root and opts.root ~= "" then
    return vim.fs.normalize(opts.root)
  end
  local ok, root_mod = pcall(require, "weld.root")
  if ok and type(root_mod.get) == "function" then
    local detected = root_mod.get({ buf = opts.buf })
    if detected and detected ~= "" then
      return vim.fs.normalize(detected)
    end
  end
  return vim.fs.normalize(vim.uv.cwd() or vim.fn.getcwd())
end

local function to_stored_path(abs_path, root)
  local norm = vim.fs.normalize(abs_path)
  local prefix = root:sub(-1) == "/" and root or (root .. "/")
  if vim.startswith(norm, prefix) then
    return norm:sub(#prefix + 1)
  end
  return norm
end

local function resolve_path(stored_path, root)
  if not stored_path or stored_path == "" then
    return nil
  end
  if vim.startswith(stored_path, "/") or stored_path:match("^%a:[/\\]") then
    return vim.fs.normalize(stored_path)
  end
  local prefix = root:sub(-1) == "/" and root or (root .. "/")
  return vim.fs.normalize(prefix .. stored_path)
end

local function read_store()
  local path = get_state_file()
  local ok_read, raw = pcall(require("weld.bridge").store_read, path)
  if not ok_read or not raw or raw == "" then
    return {}
  end
  local ok, decoded = pcall(vim.json.decode, raw)
  if not ok or type(decoded) ~= "table" then
    return {}
  end
  return decoded
end

local function write_store(data)
  local path = get_state_file()
  local ok_enc, encoded = pcall(vim.json.encode, data)
  if not ok_enc then
    vim.notify("Harpoon: failed to encode JSON: " .. tostring(encoded), vim.log.levels.ERROR, { title = "Harpoon" })
    return false
  end
  local ok_write, err = pcall(require("weld.bridge").store_write, path, encoded)
  if not ok_write then
    vim.notify("Harpoon: failed to persist file: " .. tostring(err), vim.log.levels.ERROR, { title = "Harpoon" })
    return false
  end
  return true
end

local function normalize_list(raw_list)
  local out = {}
  if type(raw_list) ~= "table" then
    return out
  end
  for _, item in ipairs(raw_list) do
    if type(item) == "table" and type(item.path) == "string" and item.path ~= "" then
      out[#out + 1] = {
        path = item.path,
        row = tonumber(item.row) or 1,
        col = tonumber(item.col) or 0,
      }
    end
  end
  return out
end

function M.list(opts)
  local root = get_root(opts)
  local store = read_store()
  return normalize_list(store[root])
end

local function save_list(root, items)
  local store = read_store()
  if #items == 0 then
    store[root] = nil
  else
    store[root] = items
  end
  return write_store(store)
end

function M.add(opts)
  opts = opts or {}
  local buf = opts.buf or vim.api.nvim_get_current_buf()
  if not vim.api.nvim_buf_is_valid(buf) then
    return nil
  end
  if vim.bo[buf].buftype ~= "" then
    vim.notify("Harpoon: cannot bookmark special buffer", vim.log.levels.WARN, { title = "Harpoon" })
    return nil
  end

  local name = vim.api.nvim_buf_get_name(buf)
  if not name or name == "" then
    vim.notify("Harpoon: save buffer before bookmarking", vim.log.levels.WARN, { title = "Harpoon" })
    return nil
  end

  local root = get_root({ buf = buf, root = opts.root })
  local rel = to_stored_path(name, root)
  local row, col = 1, 0
  local cur_win = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_is_valid(cur_win) and vim.api.nvim_win_get_buf(cur_win) == buf then
    local pos = vim.api.nvim_win_get_cursor(cur_win)
    row, col = pos[1], pos[2]
  end

  local items = M.list({ root = root })
  for idx, item in ipairs(items) do
    if item.path == rel then
      item.row = row
      item.col = col
      save_list(root, items)
      vim.notify(string.format("Updated #%d: %s", idx, rel), vim.log.levels.INFO, { title = "Harpoon" })
      return idx
    end
  end

  items[#items + 1] = { path = rel, row = row, col = col }
  save_list(root, items)
  local idx = #items
  vim.notify(string.format("Marked #%d: %s", idx, rel), vim.log.levels.INFO, { title = "Harpoon" })
  return idx
end

function M.remove(idx, opts)
  local root = get_root(opts)
  local items = M.list({ root = root })
  if not idx or idx < 1 or idx > #items then
    return false
  end
  table.remove(items, idx)
  save_list(root, items)
  return true
end

function M.move(idx, delta, opts)
  local root = get_root(opts)
  local items = M.list({ root = root })
  local target = idx + delta
  if not idx or idx < 1 or idx > #items or target < 1 or target > #items then
    return nil
  end
  items[idx], items[target] = items[target], items[idx]
  save_list(root, items)
  return target
end

function M.clear(opts)
  local root = get_root(opts)
  save_list(root, {})
  return true
end

function M.select(idx, opts)
  opts = opts or {}
  local root = get_root(opts)
  local items = M.list({ root = root })
  local item = items[idx]
  if not item then
    vim.notify(string.format("Harpoon slot %d is empty", tonumber(idx) or 0), vim.log.levels.INFO, { title = "Harpoon" })
    return false
  end

  local full = resolve_path(item.path, root)
  if not full then
    return false
  end

  local target_win = opts.win
  if target_win and vim.api.nvim_win_is_valid(target_win) then
    pcall(vim.api.nvim_set_current_win, target_win)
  end

  local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(full))
  if not ok then
    vim.notify("Harpoon: failed to open " .. item.path .. ": " .. tostring(err), vim.log.levels.ERROR, { title = "Harpoon" })
    return false
  end

  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_win_get_buf(win)
  local line_count = math.max(1, vim.api.nvim_buf_line_count(buf))
  local row = math.max(1, math.min(item.row or 1, line_count))
  local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
  local col = math.max(0, math.min(item.col or 0, #line))
  pcall(vim.api.nvim_win_set_cursor, win, { row, col })

  return true
end

function M.close_menu()
  if menu_state.augroup then
    pcall(vim.api.nvim_del_augroup_by_id, menu_state.augroup)
    menu_state.augroup = nil
  end
  if menu_state.win and vim.api.nvim_win_is_valid(menu_state.win) then
    pcall(vim.api.nvim_win_close, menu_state.win, true)
  end
  menu_state.win = nil
  if menu_state.buf and vim.api.nvim_buf_is_valid(menu_state.buf) then
    pcall(vim.api.nvim_buf_delete, menu_state.buf, { force = true })
  end
  menu_state.buf = nil
  if menu_state.orig_win and vim.api.nvim_win_is_valid(menu_state.orig_win) then
    pcall(vim.api.nvim_set_current_win, menu_state.orig_win)
  end
  menu_state.orig_win = nil
  menu_state.root = nil
end

local function render_menu(selected_line)
  local buf = menu_state.buf
  local win = menu_state.win
  if not buf or not vim.api.nvim_buf_is_valid(buf) then
    return
  end

  local items = M.list({ root = menu_state.root })
  local lines = {}
  local hls = {}

  if #items == 0 then
    lines[1] = "  (no bookmarks — press <leader>H to mark current file)"
    hls[#hls + 1] = { 0, 0, #lines[1], "Comment" }
  else
    local ok_ic, ic = pcall(require, "weld.icons")
    for i, item in ipairs(items) do
      local num = string.format("%2d", i)
      local num_prefix = " " .. num .. "  "
      local glyph, icon_hl = "󰈙", "Comment"
      if ok_ic then
        glyph, icon_hl = ic.file(item.path)
      end
      local icon_part = glyph .. " "
      local prefix = num_prefix .. icon_part
      local text = prefix .. item.path
      lines[i] = text

      hls[#hls + 1] = { i - 1, 1, 1 + #num, "FloatTitle" }
      hls[#hls + 1] = { i - 1, #num_prefix, #prefix, icon_hl }
      local last_slash = item.path:match("^.*()/")
      if last_slash then
        hls[#hls + 1] = { i - 1, #prefix, #prefix + last_slash, "Comment" }
      end
    end
  end

  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(buf, NS_MENU, 0, -1)
  for _, hl in ipairs(hls) do
    pcall(vim.api.nvim_buf_set_extmark, buf, NS_MENU, hl[1], hl[2], {
      end_col = hl[3],
      hl_group = hl[4],
    })
  end

  if win and vim.api.nvim_win_is_valid(win) then
    local target_line = math.max(1, math.min(selected_line or 1, #lines))
    pcall(vim.api.nvim_win_set_cursor, win, { target_line, 0 })
  end
end

function M.menu(opts)
  if menu_state.win and vim.api.nvim_win_is_valid(menu_state.win) then
    M.close_menu()
    return
  end

  opts = opts or {}
  local orig_win = vim.api.nvim_get_current_win()
  local root = get_root(opts)
  local items = M.list({ root = root })

  local cols = math.max(40, vim.o.columns)
  local lines = math.max(12, vim.o.lines)
  local width = math.min(math.max(58, math.floor(cols * 0.55)), cols - 6)
  local height = math.max(6, math.min(math.max(#items + 2, 8), math.floor(lines * 0.6)))
  local row = math.max(0, math.floor((lines - height) / 2) - 1)
  local col = math.max(0, math.floor((cols - width) / 2))

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].swapfile = false
  vim.bo[buf].buflisted = false
  vim.bo[buf].filetype = "weld_harpoon"
  vim.bo[buf].modifiable = false

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = row,
    col = col,
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = " 󱡅 Harpoon ",
    title_pos = "center",
    footer = " <CR>/1-9 · d del · J/K move · q close ",
    footer_pos = "center",
    zindex = 60,
  })

  vim.wo[win].cursorline = true
  vim.wo[win].wrap = false
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  vim.wo[win].winhighlight = "Normal:NormalFloat,NormalNC:NormalFloat,FloatBorder:FloatBorder,FloatTitle:FloatTitle,CursorLine:WeldPickerSelection"

  menu_state.win = win
  menu_state.buf = buf
  menu_state.orig_win = orig_win
  menu_state.root = root

  render_menu(1)

  local map_opts = { buffer = buf, nowait = true, silent = true }
  local function jump_to(idx)
    local saved_root = menu_state.root
    local saved_orig = menu_state.orig_win
    M.close_menu()
    M.select(idx, { root = saved_root, win = saved_orig })
  end

  vim.keymap.set("n", "<CR>", function()
    local cur = vim.api.nvim_win_get_cursor(win)[1]
    local current_items = M.list({ root = menu_state.root })
    if cur >= 1 and cur <= #current_items then
      jump_to(cur)
    else
      M.close_menu()
    end
  end, map_opts)

  for i = 1, 9 do
    vim.keymap.set("n", tostring(i), function()
      jump_to(i)
    end, map_opts)
  end

  vim.keymap.set("n", "d", function()
    local cur = vim.api.nvim_win_get_cursor(win)[1]
    if M.remove(cur, { root = menu_state.root }) then
      render_menu(cur)
    end
  end, map_opts)

  vim.keymap.set("n", "J", function()
    local cur = vim.api.nvim_win_get_cursor(win)[1]
    local new_idx = M.move(cur, 1, { root = menu_state.root })
    if new_idx then
      render_menu(new_idx)
    end
  end, map_opts)

  vim.keymap.set("n", "K", function()
    local cur = vim.api.nvim_win_get_cursor(win)[1]
    local new_idx = M.move(cur, -1, { root = menu_state.root })
    if new_idx then
      render_menu(new_idx)
    end
  end, map_opts)

  vim.keymap.set("n", "c", function()
    M.clear({ root = menu_state.root })
    render_menu(1)
  end, map_opts)

  vim.keymap.set("n", "q", M.close_menu, map_opts)
  vim.keymap.set("n", "<Esc>", M.close_menu, map_opts)

  local augroup = vim.api.nvim_create_augroup("WeldHarpoonMenu_" .. tostring(buf), { clear = true })
  menu_state.augroup = augroup
  vim.api.nvim_create_autocmd("BufLeave", {
    group = augroup,
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(function()
        if menu_state.buf == buf then
          M.close_menu()
        end
      end)
    end,
  })
end

function M.setup(opts)
  opts = opts or {}
  if opts.state_file ~= nil then
    config.state_file = opts.state_file
  end

  vim.keymap.set("n", "<leader>H", function()
    M.add()
  end, { desc = "Harpoon File" })

  vim.keymap.set("n", "<leader>h", function()
    M.menu()
  end, { desc = "Harpoon Quick Menu" })

  for i = 1, 5 do
    vim.keymap.set("n", "<leader>" .. i, function()
      M.select(i)
    end, { desc = "Harpoon to File " .. i })
  end

  return M
end

return M
