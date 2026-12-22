-- Derived from todo-comments.nvim (Apache-2.0, folke)
-- Highlight, jump to, list and search TODO-like comments.
local M = {}

local api, fn = vim.api, vim.fn
local NS = api.nvim_create_namespace("weld_todo_hl")
local THROTTLE_MS, MULTILINE_CONTEXT, MAX_LINE_LEN = 200, 10, 400

local COLORS = {
  error = { "DiagnosticError", "ErrorMsg", 0xDC2626 },
  warning = { "DiagnosticWarn", "WarningMsg", 0xFBBF24 },
  info = { "DiagnosticInfo", 0x2563EB },
  hint = { "DiagnosticHint", 0x10B981 },
  default = { "Identifier", 0x7C3AED },
  test = { "Identifier", 0xFF00FF },
}

local KEYWORDS = {
  FIX = {
    icon = " ",
    color = "error",
    alt = { "FIXME", "BUG", "FIXIT", "ISSUE" },
  },
  TODO = { icon = " ", color = "info" },
  HACK = { icon = " ", color = "warning" },
  WARN = { icon = " ", color = "warning", alt = { "WARNING", "XXX" } },
  PERF = { icon = " ", alt = { "OPTIM", "PERFORMANCE", "OPTIMIZE" } },
  NOTE = { icon = " ", color = "hint", alt = { "INFO" } },
  TEST = { icon = "⏲ ", color = "test", alt = { "TESTING", "PASSED", "FAILED" } },
}

local tags, names = {}, {}
for tag, keyword in pairs(KEYWORDS) do
  for _, name in ipairs({ tag, unpack(keyword.alt or {}) }) do
    tags[name] = tag
    names[#names + 1] = name
  end
end
table.sort(names, function(a, b)
  return #a ~= #b and #a > #b or #a == #b and a < b
end)
local HIGHLIGHT_REGEX = [[\v\C.*<(]] .. table.concat(names, "|") .. [[)\s*:]]

function M.icon(tag)
  return KEYWORDS[tag].icon
end

local function warn(msg)
  vim.notify(msg, vim.log.levels.WARN, { title = "TodoComments" })
end

---------------------------------------------------------------------------------------------------
-- Matching
---------------------------------------------------------------------------------------------------

--- Byte range (1-based, end exclusive) and name of the last keyword followed by a colon.
local function match(line)
  if #line > MAX_LINE_LEN or not line:find(":", 1, true) then
    return
  end
  local name = fn.matchlist(line, HIGHLIGHT_REGEX)[2]
  if name then
    local start = line:find(name, 1, true)
    return start, start + #name, name
  end
end

local function is_comment(buf, row, col)
  if vim.treesitter.highlighter.active[buf] then
    for _, capture in ipairs(vim.treesitter.get_captures_at_pos(buf, row, col)) do
      if capture.capture == "comment" then
        return true
      end
    end
    return false
  end
  local win = fn.bufwinid(buf)
  return win ~= -1
    and api.nvim_win_call(win, function()
      for _, id in ipairs(fn.synstack(row + 1, col)) do
        if fn.synIDattr(id, "name") == "Comment" or fn.synIDattr(fn.synIDtrans(id), "name") == "Comment" then
          return true
        end
      end
      return false
    end)
end

---------------------------------------------------------------------------------------------------
-- Highlighting
---------------------------------------------------------------------------------------------------

--- Mark rows first..last (0-based). `anywhere` also accepts keywords outside comments.
function M.highlight(buf, first, last, anywhere)
  anywhere = anywhere or vim.bo[buf].buftype == "quickfix"
  api.nvim_buf_clear_namespace(buf, NS, first, last + 1)
  local previous
  for i, line in ipairs(api.nvim_buf_get_lines(buf, first, last + 1, false)) do
    local row = first + i - 1
    local start, stop, name = match(line)
    if start and not anywhere and not is_comment(buf, row, start - 1) then
      name = nil
    elseif start then
      previous = { name = name, start = start }
    end
    local continued = false
    if not name and previous then
      if line:find("^.", previous.start) and is_comment(buf, row, previous.start) then
        name, start, stop, continued = previous.name, previous.start, previous.start, true
      else
        previous = nil
      end
    end
    if name then
      local tag = tags[name]
      if not continued then
        api.nvim_buf_set_extmark(buf, NS, row, math.max(start - 2, 0), {
          end_col = math.min(stop, #line),
          hl_group = "TodoBg" .. tag,
          priority = 500,
        })
        api.nvim_buf_set_extmark(buf, NS, row, 0, {
          sign_text = KEYWORDS[tag].icon,
          sign_hl_group = "TodoSign" .. tag,
          priority = 8,
        })
      end
      api.nvim_buf_set_extmark(buf, NS, row, stop - 1, { end_col = #line, hl_group = "TodoFg" .. tag, priority = 500 })
    end
  end
end

-- buf -> set of rows whose marks are current
local valid = {}
local scheduled = false

--- Mark the visible rows that are not current yet.
local function update()
  if scheduled then
    return
  end
  scheduled = true
  vim.defer_fn(function()
    scheduled = false
    for buf, rows in pairs(valid) do
      for _, win in ipairs(fn.win_findbuf(buf)) do
        local first
        local top, bottom = fn.line("w0", win) - 1, fn.line("w$", win) - 1
        for row = top, bottom + 1 do
          local dirty = row <= bottom and not rows[row]
          if dirty and not first then
            first = row
          elseif not dirty and first then
            M.highlight(buf, first, row - 1)
            first = nil
          end
          rows[row] = row <= bottom or rows[row]
        end
      end
    end
  end, THROTTLE_MS)
end

local function invalidate(buf, first, last)
  for row = math.max(first - MULTILINE_CONTEXT, 0), last + MULTILINE_CONTEXT do
    valid[buf][row] = nil
  end
  update()
end

local function attach(win)
  local buf = api.nvim_win_get_buf(win)
  local buftype = vim.bo[buf].buftype
  if fn.getcmdwintype() ~= "" or api.nvim_win_get_config(win).relative ~= "" or buftype ~= "" and buftype ~= "quickfix" then
    return
  end
  if not valid[buf] then
    valid[buf] = {}
    api.nvim_buf_attach(buf, false, {
      on_reload = function()
        valid[buf] = {}
        update()
      end,
      on_lines = function(_, _, _, first, last, last_new)
        if last ~= last_new then
          -- Rows below moved: their marks moved along, their row numbers did not.
          local rows, delta = {}, last_new - last
          for row in pairs(valid[buf]) do
            rows[row < last and row or row + delta] = true
          end
          valid[buf] = rows
        end
        invalidate(buf, first, last_new)
      end,
      on_detach = function()
        valid[buf] = nil
      end,
    })
    local highlighter = vim.treesitter.highlighter.active[buf]
    if highlighter then
      highlighter.tree:register_cbs({
        on_changedtree = function(changes)
          for _, change in ipairs(valid[buf] and changes or {}) do
            invalidate(buf, change[1], math.min(change[4] or change[3], api.nvim_buf_line_count(buf)))
          end
        end,
      })
    end
  end
  update()
end

---------------------------------------------------------------------------------------------------
-- Colours
---------------------------------------------------------------------------------------------------

local function luminance(color)
  local out = 0
  for i, weight in ipairs({ 0.2126, 0.7152, 0.0722 }) do
    local channel = bit.band(bit.rshift(color, 24 - 8 * i), 0xff) / 255
    out = out + weight * (channel <= 0.03928 and channel / 12.92 or ((channel + 0.055) / 1.055) ^ 2.4)
  end
  return out
end

local function contrast(a, b)
  local x, y = luminance(a), luminance(b)
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05)
end

local function setup_highlights()
  local function hl(name)
    return api.nvim_get_hl(0, { name = name, link = false })
  end
  local normal = hl("Normal")
  local dark = vim.o.background == "dark"
  local fg = normal.fg or (dark and 0xffffff or 0)
  local bg = normal.bg or (contrast(fg, 0) >= contrast(fg, 0xffffff) and 0 or 0xffffff)
  for tag, keyword in pairs(KEYWORDS) do
    local color
    for _, candidate in ipairs(COLORS[keyword.color or "default"]) do
      color = color or type(candidate) == "number" and candidate or hl(candidate).fg
    end
    local text = contrast(color, fg) > contrast(color, bg) and fg or bg
    api.nvim_set_hl(0, "TodoBg" .. tag, { bg = color, fg = text, bold = true, default = true })
    api.nvim_set_hl(0, "TodoFg" .. tag, { fg = color, default = true })
    api.nvim_set_hl(0, "TodoSign" .. tag, { fg = color, bg = hl("SignColumn").bg, default = true })
  end
end

---------------------------------------------------------------------------------------------------
-- Jump and search
---------------------------------------------------------------------------------------------------

function M.jump(step)
  local row = api.nvim_win_get_cursor(0)[1]
  local lines = api.nvim_buf_get_lines(0, 0, -1, false)
  for i = row + step, step > 0 and #lines or 1, step do
    local start = match(lines[i])
    -- Keywords outside comments count too, as in todo-comments.
    if start then
      return api.nvim_win_set_cursor(0, { i, start - 1 })
    end
  end
  warn("No more todo comments to jump to")
end

local function search_regex(keywords)
  local wanted = keywords
      and vim.tbl_filter(function(name)
        return vim.tbl_contains(keywords, name)
      end, names)
    or names
  return [[\b(]] .. table.concat(wanted, "|") .. "):"
end

--- cb({ { filename, lnum, col, line, tag, text, message } }) for every keyword under opts.cwd.
function M.search(opts, cb)
  local root = fn.fnamemodify(opts.cwd or ".", ":p"):gsub("(.)/$", "%1")
  require("weld.bridge").submit_grep(root, search_regex(opts.keywords), 0, function(ev)
    if not ev.ok then
      return vim.notify("todo search failed: " .. ev.error, vim.log.levels.ERROR, { title = "TodoComments" })
    end
    local hits = {}
    for _, hit in ipairs(ev.matches) do
      local start, stop, name = match(hit.text)
      -- Hidden files are not searched, as with plain ripgrep.
      if start and not hit.path:find("^%.") and not hit.path:find("/.", 1, true) then
        hits[#hits + 1] = {
          filename = vim.fs.joinpath(root, hit.path),
          lnum = hit.line,
          col = hit.column,
          line = hit.text,
          tag = tags[name],
          text = vim.trim(hit.text:sub(start)),
          message = vim.trim(hit.text:sub(stop + 1)),
        }
      end
    end
    if #hits == 0 then
      warn("no todos found")
    end
    cb(hits)
  end)
end

local function parse_args(args)
  local keywords = args:match("keywords=(%S+)")
  return { keywords = keywords and vim.split(keywords, ","), cwd = args:match("cwd=(%S+)") }
end

local function to_list(set, open)
  return function(cmd)
    M.search(parse_args(cmd.args), function(hits)
      set({}, " ", {
        title = "Todo",
        items = vim.tbl_map(function(hit)
          return { filename = hit.filename, lnum = hit.lnum, col = hit.col, text = hit.text }
        end, hits),
      })
      vim.cmd(open)
    end)
  end
end

function M.pick(opts)
  opts = opts or {}
  require("weld.picker").grep({
    title = "Todo Comments",
    search = search_regex(opts.keywords),
    live = false,
    cwd = opts.cwd,
    root = opts.root,
    format = function(item, picker)
      local out = {}
      local _, _, name = match(item.line or item.text)
      if name then
        local tag = tags[name]
        local pad = 6 - #tag
        out = {
          { KEYWORDS[tag].icon, "TodoFg" .. tag },
          { (" "):rep(math.floor(pad / 2)) .. tag .. (" "):rep(math.ceil(pad / 2)), "TodoBg" .. tag },
          { " " },
        }
      end
      return require("weld.picker.highlight").extend(out, require("weld.picker.format").file(item, picker))
    end,
  })
end

function M.setup()
  setup_highlights()
  local group = api.nvim_create_augroup("weld_todo", { clear = true })
  api.nvim_create_autocmd({ "BufWinEnter", "WinNew" }, {
    group = group,
    callback = function()
      attach(api.nvim_get_current_win())
    end,
  })
  api.nvim_create_autocmd("WinScrolled", { group = group, callback = update })
  api.nvim_create_autocmd("ColorScheme", { group = group, callback = vim.schedule_wrap(setup_highlights) })
  vim.tbl_map(attach, api.nvim_list_wins())

  local function map(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { desc = desc, silent = true })
  end
  map("]t", function()
    M.jump(1)
  end, "Next Todo Comment")
  map("[t", function()
    M.jump(-1)
  end, "Previous Todo Comment")
  map("<leader>xt", "<cmd>Trouble todo toggle<cr>", "Todo (Trouble)")
  map("<leader>xT", "<cmd>Trouble todo toggle filter = {tag = {TODO,FIX,FIXME}}<cr>", "Todo/Fix/Fixme (Trouble)")
  map("<leader>st", M.pick, "Todo")
  map("<leader>sT", function()
    M.pick({ keywords = { "TODO", "FIX", "FIXME" } })
  end, "Todo/Fix/Fixme")

  local function command(name, callback)
    api.nvim_create_user_command(name, callback, { nargs = "*" })
  end
  command("TodoTrouble", function(cmd)
    require("weld.trouble").execute("todo " .. cmd.args)
  end)
  command("TodoQuickFix", to_list(fn.setqflist, "copen"))
  command("TodoLocList", to_list(function(...)
    fn.setloclist(0, ...)
  end, "lopen"))
  for _, name in ipairs({ "TodoTelescope", "TodoFzfLua" }) do
    command(name, function(cmd)
      M.pick(vim.tbl_extend("force", { root = false }, parse_args(cmd.args)))
    end)
  end
end

return M
