-- Derived from copilot.lua (MIT, Zach Birenbaum)
-- `<C-CR>` in insert mode: a split listing the solutions Copilot synthesizes for the cursor.
local api = vim.api
local M = {}

local ns = api.nvim_create_namespace("weld.copilot.panel")
local buf, win, source, panel_id
local request_count = 0
local state = { entries = {}, marks = {} }

local function report(message)
  vim.notify("Copilot: " .. tostring(message), vim.log.levels.ERROR, { title = "weld" })
end

local function copilot(bufnr)
  return vim.lsp.get_clients({ name = "copilot", bufnr = bufnr })[1]
end

local function write(edit)
  if not api.nvim_buf_is_valid(buf) then return end
  vim.bo[buf].modifiable, vim.bo[buf].readonly = true, false
  edit()
  vim.bo[buf].modifiable, vim.bo[buf].readonly = false, true
end

local HINTS = {
  { "enter", "WeldMuted" }, { " accept   ", "WeldFaint" }, { "]]", "WeldMuted" }, { " next   ", "WeldFaint" },
  { "[[", "WeldMuted" }, { " previous   ", "WeldFaint" }, { "gr", "WeldMuted" }, { " again", "WeldFaint" }, { "  " },
}

local function header()
  local count = ("   %s of %s%s"):format(
    state.received or 0, state.expected or "?",
    state.status == "loading" and ", more coming" or state.status == "error" and ", failed" or ""
  )
  api.nvim_buf_set_extmark(buf, ns, 0, 0, {
    id = 1,
    virt_text = { { "\u{25cf} ", "WeldAccent" }, { "Copilot", "Bold" }, { count, "WeldMuted" } },
    virt_text_pos = "overlay",
  })
  local fits = M.is_open() and api.nvim_win_get_width(win) >= 90
  api.nvim_buf_set_extmark(buf, ns, 0, 0, { id = 2, virt_text = fits and HINTS or {}, virt_text_pos = "right_align" })
end

local function add(solution)
  if state.entries[solution.solutionId] then return end
  state.entries[solution.solutionId] = solution
  state.shown = (state.shown or 0) + 1
  local lines = vim.split(solution.displayText, "\n", { plain = true, trimempty = true })
  local indent = math.huge
  for _, line in ipairs(lines) do indent = math.min(indent, #line:match("^%s*")) end
  for i, line in ipairs(lines) do lines[i] = line:sub(indent + 1) end
  local row = api.nvim_buf_line_count(buf)
  api.nvim_buf_set_lines(buf, -1, -1, false, vim.list_extend({ "", "" }, vim.list_extend(lines, { "" })))
  local mark = api.nvim_buf_set_extmark(buf, ns, row, 0, {
    id = row + 2,
    virt_text = { { ("Solution %d"):format(state.shown), "Bold" }, { ("   score %s"):format(solution.score), "WeldFaint" } },
    virt_text_pos = "overlay",
  })
  state.marks[mark] = solution
end

-- Both are server notifications, possibly for a panel request that was since replaced.
local handlers = {
  PanelSolution = function(_, solution)
    if solution.panelId ~= panel_id then return end
    state.received = (state.received or 0) + 1
    write(function()
      header()
      add(solution)
    end)
  end,
  PanelSolutionsDone = function(_, result)
    if result.panelId ~= panel_id then return end
    state.request = nil
    state.status = result.status == "OK" and "done" or "error"
    if state.status == "error" then report(result.message) end
    write(header)
  end,
}

--- The solution whose marker is at the cursor (0), or the next one below (1) or above (-1).
local function entry(dir)
  local row = api.nvim_win_get_cursor(win)[1] - 1
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, ns, { math.max(0, row + dir), 0 }, dir > 0 and -1 or 0, {})) do
    if state.marks[mark[1]] then return state.marks[mark[1]], mark[2] + 1 end
  end
end

local function jump(dir)
  local _, row = entry(dir)
  if row then api.nvim_win_set_cursor(win, { row, 0 }) end
end

function M.is_open()
  return win ~= nil and api.nvim_win_is_valid(win)
end

function M.close()
  if M.is_open() then api.nvim_win_close(win, true) end
end

function M.jump_next()
  if M.is_open() then jump(1) end
end

function M.jump_prev()
  if M.is_open() then jump(-1) end
end

local function refresh()
  local client = copilot(source)
  if not client or not win or not api.nvim_win_is_valid(win) or not api.nvim_buf_is_valid(source) then return end
  if state.request then client:cancel_request(state.request) end
  local inserting = api.nvim_get_current_buf() == source and api.nvim_get_mode().mode:match("^[iR]")
  request_count = request_count + 1
  panel_id = request_count .. ":" .. api.nvim_buf_get_name(buf)
  state = { entries = {}, marks = {}, status = "loading", was_insert = inserting }
  write(function()
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
    api.nvim_buf_set_lines(buf, 0, -1, false, { "", "" })
  end)

  local position = api.nvim_buf_call(source, function()
    state.line = api.nvim_get_current_line()
    local row, col = unpack(api.nvim_win_get_cursor(0))
    -- Outside insert mode the cursor sits on the last character: ask for the end of the line.
    return { line = row - 1, character = vim.str_utfindex(state.line, "utf-16", inserting and col or #state.line) }
  end)
  local uri = vim.uri_from_bufnr(source)
  local version = vim.lsp.util.buf_versions[source]
  local id, this = panel_id, state
  local _, request = client:request("getPanelCompletions", {
    doc = {
      uri = uri,
      version = version,
      relativePath = vim.fn.fnamemodify(api.nvim_buf_get_name(source), ":."),
      insertSpaces = vim.bo[source].expandtab,
      tabSize = vim.fn.shiftwidth(),
      indentSize = vim.fn.shiftwidth(),
      position = position,
    },
    textDocument = { uri = uri, version = version },
    position = position,
    panelId = id,
  }, function(err, result)
    if panel_id ~= id then return end
    if err then
      this.status = "error"
      report(err.message)
    else
      this.expected = result.solutionCountTarget
    end
    write(header)
  end, source)
  state.request = request
  if inserting then vim.cmd.stopinsert() end
end

local function accept()
  local solution = M.is_open() and entry(0)
  if not solution then return end
  local target = vim.fn.bufwinid(source)
  if not api.nvim_buf_is_loaded(source) or target == -1 then return report("Buffer was closed") end
  local row = solution.range.start.line
  if api.nvim_buf_get_lines(source, row, row + 1, false)[1] ~= state.line then
    return report("Buffer has changed since synthesizing solution")
  end
  local inserting = state.was_insert
  api.nvim_set_current_win(target)
  local client = copilot(source)
  if client then client:request("notifyAccepted", { uuid = solution.solutionId }, function() end) end
  vim.lsp.util.apply_text_edits({ { range = solution.range, newText = solution.completionText } }, source, "utf-16")
  -- The edit moves the cursor along with the text it was in; end up after the last inserted line.
  local last = row + #vim.split(solution.completionText, "\n", { plain = true })
  api.nvim_win_set_cursor(target, { math.min(last, api.nvim_buf_line_count(source)), 0 })
  vim.cmd(inserting and "startinsert!" or "normal! $")
  api.nvim_win_close(win, true)
end

M.refresh, M.accept = refresh, accept

local function ensure_buffer(name, filetype)
  if not buf or not api.nvim_buf_is_valid(buf) then
    buf = api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].undolevels = -1
    for lhs, spec in pairs({
      ["<CR>"] = { accept, "accept" },
      ["[["] = { function() jump(-1) end, "jump prev" },
      ["]]"] = { function() jump(1) end, "jump next" },
      ["gr"] = { refresh, "refresh" },
    }) do
      vim.keymap.set("n", lhs, spec[1], { buffer = buf, silent = true, nowait = true, desc = "[copilot] (panel) " .. spec[2] })
    end
  end
  api.nvim_buf_set_name(buf, name)
  vim.bo[buf].filetype = filetype
end

function M.open()
  local client = copilot(0)
  if not client then return report("not running (toggle it with <leader>ac)") end
  for method, handler in pairs(handlers) do client.handlers[method] = handler end
  source = api.nvim_get_current_buf()
  ensure_buffer("copilot://" .. vim.fs.normalize(api.nvim_buf_get_name(source)), vim.bo.filetype)
  if not win or not api.nvim_win_is_valid(win) then
    win = api.nvim_open_win(buf, false, {
      split = "below",
      win = -1,
      height = math.floor(api.nvim_win_get_height(0) * 0.4),
    })
    for name, value in pairs({
      fillchars = "eob: ", list = false, number = false, relativenumber = false, numberwidth = 1, signcolumn = "no",
      statuscolumn = "  ", cursorline = false, colorcolumn = "",
    }) do
      vim.wo[win][0][name] = value
    end
    api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(win),
      once = true,
      callback = function()
        local focused = win == api.nvim_get_current_win()
        win, panel_id, state = nil, nil, { entries = {}, marks = {} }
        if focused then vim.cmd("wincmd p") end
      end,
    })
  end
  refresh()
  api.nvim_set_current_win(win)
end

function M.toggle()
  if M.is_open() then M.close() else M.open() end
end

return M
