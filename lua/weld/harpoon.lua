-- Per-directory file bookmarks with an editable menu, as harpoon2.
local M = {}

local api = vim.api
local state_file = vim.fn.stdpath("state") .. "/weld/harpoon.json"
local menu -- { win, buf, cwd } while the menu is open
local track_positions

local function warn(message)
  vim.notify("Harpoon: " .. message, vim.log.levels.WARN, { title = "Harpoon" })
end

--- Every list by directory, or nil when the file cannot be read (it must not be overwritten then).
local function read_store()
  local ok, raw = pcall(require("weld.bridge").store_read, state_file)
  if not ok then
    return warn(tostring(raw))
  elseif not raw or raw == "" then
    return {}
  end
  local decoded, data = pcall(vim.json.decode, raw)
  if not decoded or type(data) ~= "table" then
    return warn("cannot read " .. state_file)
  end
  return data
end

--- The items of the current directory: { path, row, col }. An empty path is a free slot.
function M.list(cwd)
  track_positions()
  local store = read_store()
  return store and store[cwd or vim.uv.cwd()] or {}
end

local function save(items, cwd)
  local store = read_store()
  if not store then
    return
  end
  while items[#items] and items[#items].path == "" do
    items[#items] = nil
  end
  store[cwd or vim.uv.cwd()] = #items > 0 and items or nil
  local ok, err = pcall(require("weld.bridge").store_write, state_file, vim.json.encode(store))
  if not ok then
    warn(tostring(err))
  end
end

local function find(items, path)
  for i, item in ipairs(items) do
    if item.path == path then
      return i, item
    end
  end
end

local function buf_path(buf)
  local name = api.nvim_buf_get_name(buf)
  return name ~= "" and (vim.fs.relpath(vim.uv.cwd(), name) or name) or ""
end

--- Remember where the cursor was when a listed file is left. Starts with the first use of a list.
function track_positions()
  track_positions = function() end
  api.nvim_create_autocmd({ "BufLeave", "VimLeavePre" }, {
    group = api.nvim_create_augroup("weld_harpoon", { clear = true }),
    callback = function()
      local buf = api.nvim_get_current_buf()
      if vim.bo[buf].buftype ~= "" then
        return
      end
      local items = M.list()
      local _, item = find(items, buf_path(buf))
      local pos = api.nvim_win_get_cursor(0)
      if item and item.path ~= "" and (item.row ~= pos[1] or item.col ~= pos[2]) then
        item.row, item.col = pos[1], pos[2]
        save(items)
      end
    end,
  })
end

--- Add the current file in the first free slot; returns the slot.
function M.add()
  local path = buf_path(0)
  if path == "" then
    return warn("the buffer has no file name")
  end
  local items = M.list()
  local index = find(items, path)
  if not index then
    index = find(items, "") or #items + 1
    local pos = api.nvim_win_get_cursor(0)
    items[index] = { path = path, row = pos[1], col = pos[2] }
    save(items)
  end
  return index
end

function M.select(index)
  local item = M.list()[index]
  if not item or item.path == "" then
    return
  end
  local file = vim.fs.normalize(vim.fs.abspath(item.path))
  local known = vim.fn.bufexists(file) == 1
  local buf = vim.fn.bufadd(file)
  if not api.nvim_buf_is_loaded(buf) then
    pcall(vim.fn.bufload, buf)
    vim.bo[buf].buflisted = true
  end
  api.nvim_set_current_buf(buf)
  if not known then
    local row = math.min(item.row, api.nvim_buf_line_count(buf))
    pcall(api.nvim_win_set_cursor, 0, { row, item.col })
  end
end

local function close_menu()
  if not menu then
    return
  end
  local open = menu
  menu = nil
  local old, items = M.list(open.cwd), {}
  for i, line in ipairs(api.nvim_buf_get_lines(open.buf, 0, -1, false)) do
    local _, item = find(old, line)
    if vim.trim(line) == "" or find(items, line) then
      item = { path = "" }
    end
    items[i] = item or { path = line, row = 1, col = 0 }
  end
  save(items, open.cwd)
  pcall(api.nvim_buf_delete, open.buf, { force = true })
  if api.nvim_win_is_valid(open.win) then
    api.nvim_win_close(open.win, true)
  end
end

--- Toggle the menu. Its lines are the list: edit, reorder or delete them.
function M.menu()
  if menu then
    return close_menu()
  end
  local height = 8
  local width = math.floor(vim.o.columns * 0.62569)
  local buf = api.nvim_create_buf(false, true)
  local win = api.nvim_open_win(buf, true, {
    relative = "editor",
    title = "Harpoon",
    title_pos = "left",
    row = math.floor((vim.o.lines - height) / 2 - 1),
    col = math.floor((vim.o.columns - width) / 2),
    width = width,
    height = height,
    style = "minimal",
    border = "single",
  })
  vim.wo[win].number = true
  menu = { win = win, buf = buf, cwd = vim.uv.cwd() }
  api.nvim_buf_set_name(buf, "__harpoon-menu__" .. buf)
  vim.bo[buf].filetype = "weld_harpoon"
  vim.bo[buf].buftype = "acwrite"
  api.nvim_buf_set_lines(buf, 0, -1, false, vim.tbl_map(function(item)
    return item.path
  end, M.list()))

  for _, lhs in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", lhs, close_menu, { buffer = buf, silent = true })
  end
  vim.keymap.set("n", "<CR>", function()
    local index = vim.fn.line(".")
    close_menu()
    M.select(index)
  end, { buffer = buf, silent = true })
  api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      vim.schedule(close_menu)
    end,
  })
  api.nvim_create_autocmd("BufLeave", { buffer = buf, callback = close_menu })
end

function M.setup(opts)
  state_file = opts and opts.state_file or state_file
  vim.keymap.set("n", "<leader>H", M.add, { desc = "Harpoon File" })
  vim.keymap.set("n", "<leader>h", M.menu, { desc = "Harpoon Quick Menu" })
  for i = 1, 9 do
    vim.keymap.set("n", "<leader>" .. i, function()
      M.select(i)
    end, { desc = "Harpoon to File " .. i })
  end
end

return M
