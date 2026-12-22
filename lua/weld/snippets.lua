local M = {}
local api, fn = vim.api, vim.fn
local dirs

function M.get_dirs()
  local result = {}
  for _, dir in ipairs(dirs or {
    fn.stdpath("config") .. "/snippets",
    fn.expand("~/.config/nvim/snippets"),
    fn.stdpath("data") .. "/weld/snippets",
    fn.expand("~/.local/share/nvim/lazy/friendly-snippets"),
  }) do
    if fn.isdirectory(dir) == 1 and not vim.list_contains(result, dir) then
      result[#result + 1] = dir
    end
  end
  return result
end

local fallback = {
  lua = {
    { prefix = "fn", body = "function ${1:name}($2)\n\t$0\nend", description = "Function", source = "weld" },
    { prefix = "pr", body = "print($1)$0", description = "Print", source = "weld" },
  },
  python = {
    { prefix = "def", body = "def ${1:name}($2):\n\t$0", description = "Function", source = "weld" },
  },
}

local function native(method, ...)
  local ok, bridge = pcall(require, "weld.bridge")
  if ok and bridge[method] then
    local success, entries = pcall(bridge[method], M.get_dirs(), ...)
    if success and type(entries) == "table" then return entries end
  end
end

function M.list(ft)
  ft = ft or vim.bo.filetype
  return native("snippets_for_ft", ft) or vim.deepcopy(fallback[ft] or {})
end

function M.query(ft, prefix, limit)
  ft, prefix, limit = ft or vim.bo.filetype, prefix or "", limit or 100
  local result = native("query_snippets", ft, prefix, limit)
  if result then return result end
  result = {}
  for _, entry in ipairs(M.list(ft)) do
    if #result >= limit then break end
    if vim.startswith(entry.prefix, prefix) then result[#result + 1] = entry end
  end
  return result
end

function M.expand(entry)
  local body = type(entry) == "table" and entry.body or entry
  local ok, err = pcall(vim.snippet.expand, body)
  if not ok then vim.notify(tostring(err), vim.log.levels.WARN) end
  return ok
end

local function prefix_at_cursor()
  return fn.matchstr(api.nvim_get_current_line():sub(1, fn.col(".") - 1), [[\k*$]])
end

local function replace(entry)
  local row, col = unpack(api.nvim_win_get_cursor(0))
  local start = col - #entry.prefix
  if start < 0 or api.nvim_get_current_line():sub(start + 1, col) ~= entry.prefix then return false end
  api.nvim_buf_set_text(0, row - 1, start, row - 1, col, { "" })
  api.nvim_win_set_cursor(0, { row, start })
  if M.expand(entry) then return true end
  api.nvim_buf_set_text(0, row - 1, start, row - 1, start, { entry.prefix })
  api.nvim_win_set_cursor(0, { row, col })
  return false
end

local function complete(exact_only)
  local prefix = prefix_at_cursor()
  if exact_only and prefix == "" then return false end
  local items = {}
  for _, entry in ipairs(M.query(vim.bo.filetype, prefix)) do
    if prefix ~= "" and entry.prefix == prefix then return replace(entry) end
    items[#items + 1] = {
      word = entry.prefix, menu = entry.description, info = entry.body, dup = 1,
      kind = " Snippet", kind_hlgroup = "WeldIconGreen", user_data = { weld_snippet = entry },
    }
  end
  if not exact_only and #items > 0 then fn.complete(fn.col(".") - #prefix, items) end
  return false
end

function M.try_expand_at_cursor()
  return complete(true)
end

function M.pick()
  local buf, ft = api.nvim_get_current_buf(), vim.bo.filetype
  local items = {}
  for _, entry in ipairs(M.list(ft)) do
    local text = entry.prefix .. "  " .. (entry.description or "")
    items[#items + 1] = {
      text = text, display = " " .. text, entry = entry,
      preview_lines = vim.split(entry.body, "\n", { plain = true }),
      preview_title = entry.prefix, preview_ft = ft,
    }
  end
  return require("weld.picker.ui").open({
    title = "Snippets",
    on_open = function(session) session:set_items(items) end,
    on_confirm = function(item)
      vim.schedule(function()
        if api.nvim_get_current_buf() == buf then M.expand(item.entry) end
      end)
    end,
  })
end

function M.setup(opts)
  dirs = opts and opts.dirs
  api.nvim_create_user_command("WeldSnippets", M.pick, {})
  vim.keymap.set("n", "<leader>sP", M.pick, { desc = "Snippets" })
  vim.keymap.set("i", "<C-x><C-s>", function() complete(false) end, { desc = "Complete snippet" })
  api.nvim_create_autocmd("CompleteDone", {
    group = api.nvim_create_augroup("WeldSnippets", { clear = true }),
    callback = function()
      local data = vim.v.completed_item.user_data
      if vim.v.event.reason == "accept" and type(data) == "table" and data.weld_snippet then
        replace(data.weld_snippet)
      end
    end,
  })
  -- Copilot already implements both insert-mode jumps and inline acceptance.
  for key, direction in pairs({ ["<Tab>"] = 1, ["<S-Tab>"] = -1 }) do
    local function jump()
      if vim.snippet.active({ direction = direction }) then
        return ("<Cmd>lua vim.snippet.jump(%d)<CR>"):format(direction)
      end
      return key
    end
    local options = { expr = true, silent = true, desc = "Jump snippet tabstop" }
    vim.keymap.set("s", key, jump, options)
    if vim.tbl_isempty(fn.maparg(key, "i", false, true)) then vim.keymap.set("i", key, jump, options) end
  end
end

return M
