local M = {}
local api, fn = vim.api, vim.fn
local ns = api.nvim_create_namespace("WeldFlash")
local alphabet = "asdghklqwertyuiopzxcvbnmfj"

local function highlights()
  local function hl(name)
    return api.nvim_get_hl(0, { name = name, link = false })
  end
  api.nvim_set_hl(0, "WeldFlashBackdrop", { fg = hl("Comment").fg })
  api.nvim_set_hl(0, "WeldFlashMatch", { link = vim.tbl_isempty(hl("IncSearch")) and "Search" or "IncSearch" })
  local label = hl("CurSearch")
  if not label.bg then label = hl("Search") end
  label.bold = true
  api.nvim_set_hl(0, "WeldFlashLabel", label)
end

local function label(buf, row, col, key)
  api.nvim_buf_set_extmark(buf, ns, row, col, {
    virt_text = { { key, "WeldFlashLabel" } }, virt_text_pos = "inline", priority = 300,
  })
end

local function session(draw)
  local buffers = {}
  local function clear()
    for buf in pairs(buffers) do
      if api.nvim_buf_is_valid(buf) then api.nvim_buf_clear_namespace(buf, ns, 0, -1) end
    end
  end
  local function prompt()
    local query = ""
    while true do
      clear()
      local targets = draw(buffers, query)
      if not targets then return end
      vim.cmd.redraw()
      local key = fn.getcharstr()
      if key == "\27" or key == "\3" then return end
      if targets[key] then return targets[key] end
      if key == vim.keycode("<BS>") or key == "\8" or key == "\127" then
        query = fn.strcharpart(query, 0, math.max(0, fn.strchars(query) - 1))
      elseif fn.strchars(key) == 1 and fn.char2nr(key) >= 32 then
        query = query .. key
      end
    end
  end
  local ok, target = pcall(prompt)
  clear()
  vim.cmd.redraw()
  if not ok then
    if not tostring(target):match("Interrupt") then error(target) end
    return
  end
  return target
end

-- A buffer may be visible in several splits. Label each position only once.
local function visible()
  local current = api.nvim_get_current_win()
  local wins, lines, seen = { current }, {}, {}
  if fn.mode(1) == "n" then
    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
      if win ~= current then wins[#wins + 1] = win end
    end
  end
  for _, win in ipairs(wins) do
    local buf = api.nvim_win_get_buf(win)
    if api.nvim_win_get_config(win).relative == "" and vim.bo[buf].buftype == "" then
      seen[buf] = seen[buf] or {}
      api.nvim_win_call(win, function()
        local lnum, bottom = fn.line("w0"), fn.line("w$")
        while lnum <= bottom do
          local folded = fn.foldclosedend(lnum)
          if folded == -1 and not seen[buf][lnum] then
            seen[buf][lnum] = true
            lines[#lines + 1] = { win = win, buf = buf, row = lnum - 1, text = fn.getline(lnum) }
          end
          lnum = math.max(lnum, folded) + 1
        end
      end)
    end
  end
  return lines
end

function M.jump()
  local lines = visible()
  local target = session(function(buffers, query)
    if query == "" then return {} end
    local pattern = "\\V" .. (query == fn.tolower(query) and "\\c" or "\\C") .. fn.escape(query, "\\")
    local matches, blocked, targets = {}, {}, {}
    for _, line in ipairs(lines) do
      local buf, row, text = line.buf, line.row, line.text
      buffers[buf] = true
      api.nvim_buf_set_extmark(buf, ns, row, 0, {
        end_col = #text, hl_group = "WeldFlashBackdrop", priority = 150,
      })
      local offset = 0
      while offset < #text do
        local _, start, finish = unpack(fn.matchstrpos(text, pattern, offset))
        if start < 0 then break end
        api.nvim_buf_set_extmark(buf, ns, row, start, {
          end_col = finish, hl_group = "WeldFlashMatch", priority = 200,
        })
        blocked[text:sub(finish + 1, finish + 1):lower()] = true
        matches[#matches + 1] = { line = line, col = start, finish = finish }
        offset = start + #fn.strcharpart(text:sub(start + 1), 0, 1)
      end
    end
    local i = 1
    for key in alphabet:gmatch(".") do
      local match = matches[i]
      if not match then break end
      if not blocked[key] then
        targets[key] = match
        label(match.line.buf, match.line.row, match.finish, key)
        i = i + 1
      end
    end
    return targets
  end)
  if target and api.nvim_win_is_valid(target.line.win) then
    vim.cmd("normal! m'")
    api.nvim_set_current_win(target.line.win)
    api.nvim_win_set_cursor(0, { target.line.row + 1, target.col })
  end
end

function M.treesitter()
  local ok, node = pcall(vim.treesitter.get_node)
  if not ok or not node then return end
  local buf, nodes = api.nvim_get_current_buf(), {}
  while node and #nodes < #alphabet do
    local sr, sc, er, ec = node:range()
    if sr ~= er or sc ~= ec then
      nodes[#nodes + 1] = { sr, sc, er, ec }
    end
    node = node:parent()
  end
  if #nodes == 0 then return end
  local target = session(function(buffers)
    buffers[buf] = true
    local targets = {}
    for i, range in ipairs(nodes) do
      local sr, sc, er, ec = unpack(range)
      local key = alphabet:sub(i, i)
      targets[key] = range
      label(buf, sr, sc, key)
      if ec == 0 then er, ec = er - 1, #fn.getline(er) end
      label(buf, er, ec, key)
    end
    return targets
  end)
  if not target then return end
  local sr, sc, er, ec = unpack(target)
  if fn.mode():match("[vV\22]") then vim.cmd("normal! \27") end
  api.nvim_win_set_cursor(0, { sr + 1, sc })
  vim.cmd("normal! v")
  if ec == 0 then
    er, ec = er - 1, #fn.getline(er)
  end
  if vim.o.selection ~= "exclusive" and ec > 0 then
    local prefix = fn.getline(er + 1):sub(1, ec)
    ec = fn.byteidx(prefix, fn.strchars(prefix, true) - 1)
  end
  api.nvim_win_set_cursor(0, { er + 1, ec })
end

function M.setup()
  highlights()
  api.nvim_create_autocmd("ColorScheme", {
    group = api.nvim_create_augroup("WeldFlash", { clear = true }), callback = highlights,
  })
  vim.keymap.set({ "n", "x", "o" }, "s", M.jump, { desc = "Flash jump" })
  vim.keymap.set({ "n", "x", "o" }, "S", M.treesitter, { desc = "Flash syntax node" })
end

return M
