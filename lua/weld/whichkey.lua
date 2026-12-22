local M = {}
local api = vim.api
local ns = api.nvim_create_namespace("WeldWhichKey")
local active
local groups = {
  a = "ai", b = "buffer", c = "code", f = "file/find", g = "git", gh = "hunks",
  l = "live-server", q = "quit/session", s = "search", u = "ui/toggle",
  w = "windows", x = "diagnostics/quickfix", ["<Tab>"] = "tabs",
}

local function keys(lhs)
  return vim.fn.keytrans(vim.keycode(lhs))
end

function M.close()
  local state = active
  active = nil
  if state and state.win and api.nvim_win_is_valid(state.win) then
    api.nvim_win_close(state.win, true)
  end
end

local function first_key(str)
  return str:match("^<[^>]+>") or vim.fn.strcharpart(str, 0, 1)
end

local function entries(state, prefix)
  local items, exact = {}, false
  local function collect(maps, global)
    for _, map in ipairs(maps) do
      local lhs = vim.fn.keytrans(map.lhsraw)
      if lhs == prefix then exact = true end
      if vim.startswith(lhs, prefix) and (prefix ~= "" or not global or vim.startswith(lhs, state.leader)) then
        local rest = lhs:sub(#prefix + 1)
        local key = first_key(rest)
        if key ~= "" and key ~= "<Plug>" and key ~= "<SNR>" then
          local item = items[key] or { key = key, lhs = prefix .. key }
          items[key] = item
          if key == rest then
            item.desc = map.desc or map.rhs or "Lua callback"
          else
            item.group = true
          end
        end
      end
    end
  end
  collect(api.nvim_get_keymap("n"), true)
  collect(api.nvim_buf_get_keymap(state.buf, "n"), false)
  -- At the buffer overview local shortcuts take precedence. The full
  -- leader tree remains reachable through the leader key on collisions.
  if prefix == "" then
    local shortcuts = entries(state, state.leader)
    for _, item in ipairs(shortcuts) do
      items[item.key] = items[item.key] or item
    end
  end
  local list = {}
  local ok_ic, ic = pcall(require, "weld.icons")
  for _, key in ipairs(vim.fn.sort(vim.tbl_keys(items))) do
    local item = items[key]
    if item.group then
      local name = item.lhs == state.leader and "leader"
        or (vim.startswith(item.lhs, state.leader) and groups[item.lhs:sub(#state.leader + 1)])
      local gname = name or key
      if ok_ic then
        local glyph, ihl = ic.wk_group(gname)
        item.icon = glyph .. " "
        item.icon_hl = ihl
      end
      item.label = "+" .. gname
    else
      item.label = item.desc:gsub("%c", " ")
    end
    table.insert(list, item)
  end
  return list, exact
end

local function layout(items)
  local width = math.min(138, vim.o.columns - 4)
  local cols = width >= 108 and 3 or width >= 68 and 2 or 1
  local rows = math.ceil(#items / cols)
  local cell = math.floor(width / cols)
  local lines, marks = {}, {}
  for row = 1, rows do
    local line = ""
    local function append_hl(str, hl_group)
      table.insert(marks, { row - 1, #line, { end_col = #line + #str, hl_group = hl_group } })
      line = line .. str
    end
    local function append(str, hl)
      append_hl(str, "WeldWhichKey" .. hl)
    end
    for col = 0, cols - 1 do
      local item = items[row + col * rows]
      if not item then break end
      line = line .. string.rep(" ", math.max(1, col * cell + 1 - vim.fn.strdisplaywidth(line)))
      append(item.key, "Key")
      append(" ➜ ", "Sep")
      if item.icon then
        append_hl(item.icon, item.icon_hl or "WeldWhichKeyGroup")
      end
      local label = item.label
      local room = math.max(1, (col + 1) * cell - vim.fn.strdisplaywidth(line) - 1)
      if vim.fn.strdisplaywidth(label) > room then
        label = vim.fn.strcharpart(label, 0, room - 1)
        while vim.fn.strdisplaywidth(label) >= room do
          label = vim.fn.strcharpart(label, 0, vim.fn.strchars(label) - 1)
        end
        label = label .. "…"
      end
      append(label, item.group and "Group" or "Desc")
    end
    lines[row] = line
  end
  return lines, marks, width
end

local IGNORE_KEYS = {
  ["<Ignore>"] = true,
  ["<FocusGained>"] = true,
  ["<FocusLost>"] = true,
  ["<MouseMove>"] = true,
  ["<CursorHold>"] = true,
}

local function render(state, prefix)
  local items, exact = entries(state, prefix)
  if #items == 0 then
    M.close()
    return nil, false
  end
  local lines, marks, width = layout(items)
  local height = math.min(#lines, math.max(1, vim.o.lines - vim.o.cmdheight - 4))
  local config = {
    relative = "editor",
    style = "minimal",
    border = "rounded",
    focusable = false,
    title = { { " Keys  " .. (prefix == "" and "Buffer" or prefix) .. " ", "FloatTitle" } },
    width = width,
    height = height,
    col = math.floor((vim.o.columns - width - 2) / 2),
    row = math.max(0, vim.o.lines - height - vim.o.cmdheight - 3),
    noautocmd = true,
  }
  if not state.scratch or not api.nvim_buf_is_valid(state.scratch) then
    state.scratch = api.nvim_create_buf(false, true)
    vim.bo[state.scratch].bufhidden = "wipe"
    vim.bo[state.scratch].filetype = "weld_whichkey"
  end
  local buf = state.scratch
  vim.bo[buf].modifiable = true
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, ns, unpack(mark))
  end
  if state.win and api.nvim_win_is_valid(state.win) then
    config.noautocmd, config.style = nil, nil
    api.nvim_win_set_config(state.win, config)
  else
    state.win = api.nvim_open_win(buf, false, config)
    vim.wo[state.win].wrap = false
    vim.wo[state.win].winhighlight = "Normal:NormalFloat,NormalNC:NormalFloat,FloatBorder:FloatBorder,FloatTitle:FloatTitle"
  end
  return items, exact
end

local function wait_loop(state, prefix)
  while active == state do
    local items, exact = render(state, prefix)
    if not items then
      return
    end
    vim.cmd("redraw")

    local by_key = {}
    for _, item in ipairs(items) do
      by_key[item.key] = item
    end

    local key
    while true do
      local ok, raw = pcall(vim.fn.getcharstr)
      if not ok or type(raw) ~= "string" or raw == "" then
        M.close()
        return
      end
      key = vim.fn.keytrans(raw)
      if not IGNORE_KEYS[key] then
        break
      end
    end

    if key == "<Esc>" or key == "<C-c>" then
      M.close()
      return
    elseif key == "<BS>" then
      local parent = table.remove(state.stack)
      if parent then
        prefix = parent
      else
        M.close()
        return
      end
    elseif key == "<CR>" and exact and prefix ~= state.leader then
      M.close()
      vim.cmd("redraw")
      api.nvim_feedkeys(vim.keycode(prefix), "mi", false)
      return
    else
      local item = by_key[key]
      if not item then
        -- Never leak unmapped keys into normal mode (e.g. `q` recording a macro).
        M.close()
        return
      elseif item.group then
        table.insert(state.stack, prefix)
        prefix = item.lhs
      else
        M.close()
        vim.cmd("redraw")
        api.nvim_feedkeys(vim.keycode(item.lhs), "mi", false)
        return
      end
    end
  end
end

function M.show(prefix, opts)
  M.close()
  local leader = keys("<leader>")
  prefix = opts and opts.buffer_local and "" or keys(prefix or "<leader>")
  local stack = {}
  local rest = prefix
  while rest ~= "" do
    rest = rest:sub(#first_key(rest) + 1)
    if rest ~= "" then table.insert(stack, prefix:sub(1, #prefix - #rest)) end
  end
  local state = { buf = api.nvim_get_current_buf(), leader = leader, stack = stack }
  active = state
  if opts and opts.no_wait then
    render(state, prefix)
    return
  end
  if #api.nvim_list_uis() > 0 or (opts and opts.wait) then
    wait_loop(state, prefix)
  else
    render(state, prefix)
  end
end

local function highlights()
  api.nvim_set_hl(0, "WeldWhichKeyKey", { bold = true, fg = api.nvim_get_hl(0, { name = "Function", link = false }).fg })
  for suffix, link in pairs({ Group = "Keyword", Desc = "NormalFloat", Sep = "Comment" }) do
    api.nvim_set_hl(0, "WeldWhichKey" .. suffix, { link = link })
  end
end

function M.setup()
  highlights()
  api.nvim_create_autocmd("ColorScheme", {
    group = api.nvim_create_augroup("WeldWhichKey", { clear = true }),
    callback = highlights,
  })
  api.nvim_create_user_command("WeldKeys", function(cmd)
    M.show(cmd.args ~= "" and cmd.args or "<leader>")
  end, { nargs = "?" })
  -- Native mapping resolution waits only for ambiguous input. Longer mappings
  -- win immediately. Leave g and brackets to native commands and operators.
  vim.keymap.set("n", "<leader>", function() M.show() end, { desc = "Show leader keys" })
  vim.keymap.set("n", "<leader>?", function() M.show(nil, { buffer_local = true }) end,
    { desc = "Show buffer and leader keys" })
end

return M
