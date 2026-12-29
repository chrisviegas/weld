-- Where the command line, questions and prompts stand: at the top centre, on the row noice and snacks give them.
local M = {}
local api, fn = vim.api, vim.fn
local round = require("weld.round")

local TOP = 2 -- free rows above

local open = {} ---@type table<string, integer> first row below each prompt that is up

function M.leave(name)
  open[name] = nil
end

--- Row of a prompt: below the others that are up, and clear of the picker's field over the whole screen.
local function row_of(name)
  local row = TOP
  for other, bottom in pairs(open) do
    if other ~= name then
      row = math.max(row, bottom + 1)
    end
  end
  for _, win in ipairs(row == TOP and api.nvim_tabpage_list_wins(0) or {}) do
    local config = api.nvim_win_get_config(win)
    local whole = config.relative ~= "" and config.row == 0 and config.width == vim.o.columns
    if whole and vim.bo[api.nvim_win_get_buf(win)].filetype == "weld_picker_box" then
      return TOP + 1
    end
  end
  return row
end

--- A rounded panel at the centre, left of the tree, as the keys of its config, and the group for its text.
function M.panel(width, height, row)
  local columns = round.right()
  columns = columns < 50 and vim.o.columns or columns
  width = math.max(math.min(width, columns - 2), 4)
  local frame, tone = round.border(width)
  return vim.tbl_extend("error", frame, {
    relative = "editor",
    style = "minimal",
    row = row,
    col = math.min(math.floor((vim.o.columns - width - 2) / 2), columns - width - 2),
    width = width,
    height = height,
  }),
    tone
end

--- The same on the row of the prompts, taken until `leave(name)`.
function M.ask(name, width, height)
  local row = math.max(0, math.min(row_of(name), round.bottom() - height - 2))
  open[name] = row + height + 2
  return M.panel(width, height, row)
end

M.FIELD = "   \u{25cf} " -- what a field starts with
M.AIR = 3 -- cells between the text of a field and its end
M.SCROLL = fn.strdisplaywidth(M.FIELD) -- never the cursor under what stays in place

--- A field to type in, like the one of the picker; without a name it is only the shape.
function M.field(name, width)
  local config, tone
  if name then
    config, tone = M.ask(name, width, 1)
  else
    config, tone = M.panel(width, 1, 0)
  end
  return vim.tbl_extend("force", config, round.ends(config.width)), tone
end

--- Keep the dot and the air of a field in place while a text longer than it scrolls. 'sidescrolloff' has to be `M.SCROLL`.
function M.hold(buf, ns, width)
  for id, mark in ipairs({ { 0, M.FIELD, "WeldAccent" }, { width - M.AIR, (" "):rep(M.AIR) } }) do
    api.nvim_buf_set_extmark(buf, ns, 0, 0, {
      id = 1000 + id,
      virt_text = { { mark[2], mark[3] } },
      virt_text_win_col = mark[1],
      right_gravity = false,
    })
  end
end

return M
