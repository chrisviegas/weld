-- The lists of the git page: rows cut to the width of their window, with their colors.
local M = {}

local api, fn = vim.api, vim.fn

local ns = api.nvim_create_namespace("weld_git_look")

--- The group for a git status letter, or for the letters of a conflict.
function M.status(letter)
  return require("weld.neogit.hl").change(letter) or letter == "!" and "NeogitChangeUnmerged" or "NeogitChangeNewFile"
end

local function width_of(text)
  return text:find("[\128-\255]") and api.nvim_strwidth(text) or #text
end
M.width_of = width_of

--- `text` in at most `width` cells; `tail` keeps its end instead of its start.
function M.fit(text, width, tail)
  if width_of(text) <= width then
    return text
  elseif width < 1 then
    return ""
  end
  local length = fn.strchars(text)
  local count, cut = math.min(length, width) + 1, nil
  repeat
    count = count - 1
    cut = tail and fn.strcharpart(text, length - count) or fn.strcharpart(text, 0, count)
  until width_of(cut) < width
  return tail and "…" .. cut or cut .. "…"
end

local function total(segs)
  local width = 0
  for _, seg in ipairs(segs) do
    width = width + width_of(seg[1])
  end
  return width
end

--- Segments of a row in exactly `room` cells: what it has at the left, blanks, and `row.right`. The segments with `cut`
--- ("head" or "tail": the end that may go) give way, the last one first.
function M.layout(row, room)
  local right = row.right or {}
  local space = total(right)
  if space > 0 and space > room - 8 then
    right, space = {}, 0
  end
  local gap = space > 0 and 2 or 0
  local free = room - space - gap
  local over = total(row) - free
  local short = {}
  for i = #row, 1, -1 do
    local seg = row[i]
    if seg.cut and over > 0 then
      local width = width_of(seg[1])
      short[i] = M.fit(seg[1], math.max(width - over, 6), seg.cut == "head")
      over = over - width + width_of(short[i])
    end
  end
  local out = {}
  for i, seg in ipairs(row) do
    local text = M.fit(short[i] or seg[1], free)
    free = free - width_of(text)
    out[#out + 1] = { text, seg[2] }
  end
  out[#out + 1] = { (" "):rep(free + gap) }
  return vim.list_extend(out, right)
end

local lists = {} -- by buffer: {win, spans}

--- Draw rows of segments {text, group, cut = "head"|"tail"}; see layout().
function M.draw(buf, win, rows)
  local room = api.nvim_win_get_width(win) - 3 -- the sign column, and a blank cell before the separator
  local text, spans = {}, {}
  for i, row in ipairs(rows) do
    local parts, col = {}, 0
    spans[i] = {}
    for n, seg in ipairs(M.layout(row, room)) do
      parts[n] = seg[1]
      if seg[2] and seg[1] ~= "" then
        table.insert(spans[i], { col, col + #seg[1], seg[2] })
      end
      col = col + #seg[1]
    end
    text[i] = table.concat(parts)
  end
  if not lists[buf] then
    api.nvim_create_autocmd("BufWipeout", { buffer = buf, once = true, callback = function()
      lists[buf] = nil
    end })
  end
  lists[buf] = { win = win, spans = spans }
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, text)
  vim.bo[buf].modifiable = false
end

-- Only the rows on screen get their colors: a list may have thousands.
local painted
api.nvim_set_decoration_provider(ns, {
  on_win = function(_, win, buf)
    painted = lists[buf]
    return painted ~= nil and painted.win == win
  end,
  on_line = function(_, _, buf, row)
    for _, span in ipairs(painted.spans[row + 1] or {}) do
      api.nvim_buf_set_extmark(buf, ns, row, span[1], { end_col = span[2], hl_group = span[3], ephemeral = true })
    end
  end,
})

return M
