-- Rounded shapes: tones follow the colorscheme, and without graphics the panels are outlined at the same size.
local R = require("weld.round")

local function width(chunks)
  local ret = 0
  for _, chunk in ipairs(chunks) do
    ret = ret + vim.api.nvim_strwidth(chunk[1])
  end
  return ret
end

local ok, err = pcall(function()
  assert(R.mix(0x000000, 0xffffff, 0.5) == 0x808080, "mix")
  assert(R.mix(0x102030, 0xffffff, 0) == 0x102030, "mix nothing")
  assert(math.abs(R.contrast(0x000000, 0xffffff) - 21) < 0.01, "contrast")

  local seen = {}
  for _, scheme in ipairs({ "habamax", "morning", "retrobox" }) do
    vim.cmd.colorscheme(scheme)
    local c = R.colors()
    assert(R.contrast(c.accent, c.bg) >= 2, scheme .. ": accent is lost on the background")
    assert(R.contrast(c.text, c.pill) >= 3, scheme .. ": text is lost on a pill")
    assert(c.panel ~= c.bg and c.pill ~= c.panel, scheme .. ": tones are the same")
    assert(vim.api.nvim_get_hl(0, { name = "WeldPanel" }).bg == c.panel, scheme .. ": groups did not follow")
    assert(not seen[c.panel], scheme .. ": tones did not change")
    seen[c.panel] = true
  end

  assert(not R.filled(), "headless has no graphics")
  local frame = R.frame(30)
  assert(width(frame.top) == 30 and width(frame.bottom) == 30 and width({ frame.side }) == 1, "frame size")
  for _, row in ipairs(R.field(40)) do
    assert(width(row) == 40, "field size")
  end

  -- A panel in a split: rows of the window's width, its ends on screen, gone with the buffer.
  local P, api = require("weld.panel"), vim.api
  local code = api.nvim_get_current_win()
  vim.cmd("botright 8split | enew")
  local win, lines = api.nvim_get_current_win(), {}
  for i = 1, 30 do
    lines[i] = "row " .. i
  end
  api.nvim_buf_set_lines(0, 0, -1, false, lines)
  P.attach(win, "bottom")
  vim.cmd.redraw()
  local top = api.nvim_win_get_position(win)[1] + 1
  local function screen(row)
    local text = {}
    for col = 1, vim.o.columns do
      text[col] = vim.fn.screenstring(row, col)
    end
    return table.concat(text)
  end
  local rows = {}
  for row = 0, 7 do
    rows[row] = screen(top + row)
    assert(rows[row]:find("^ [╭│╰]") and api.nvim_strwidth(rows[row]) == vim.o.columns, "row " .. row .. ": " .. rows[row])
  end
  assert(rows[0]:find("╭", 1, true) and rows[7]:find("╰.*╯"), "the ends of the panel")
  assert(rows[1]:find(R.LEFT .. " row 1 ", 1, true), "the pill: " .. rows[1])
  assert(vim.o.guicursor:find("WeldPanelCursor"), "the pill is the cursor")
  vim.cmd("normal! G")
  api.nvim_exec_autocmds("CursorMoved", {})
  vim.cmd.redraw()
  assert(screen(top + 6):find("row 30", 1, true) and screen(top + 7):find("╰", 1, true), "the end of a long list")
  api.nvim_set_current_win(code)
  assert(not vim.o.guicursor:find("WeldPanelCursor"), "the cursor of the code")
  api.nvim_win_close(win, true)
  vim.wait(50)
  assert(#api.nvim_list_wins() == 1, "the covers go with the panel")

  -- Right boundary avoids a right-side explorer unconditionally without a row, or only when its panel reaches the row.
  vim.cmd("botright 40vnew")
  local tree = api.nvim_get_current_win()
  local tbuf = api.nvim_get_current_buf()
  vim.bo[tbuf].filetype = "weld_explorer"
  vim.wo[tree].winbar = "TOP"
  api.nvim_buf_set_lines(tbuf, 0, -1, false, { "a", "b", "c", "d", "e" })
  vim.cmd.redraw()
  local tpos = api.nvim_win_get_position(tree)
  local left_of_tree = tpos[2] - 1
  assert(R.right() == left_of_tree, "without row, right() avoids the tree")
  -- 1 winbar + 5 lines + 1 bottom frame = 7 rows; tpos[1] + 7 is adjacent (no air), tpos[1] + 8 has a row of air.
  assert(R.right(tpos[1] + 7) == left_of_tree, "adjacent row avoids the tree")
  assert(R.right(tpos[1] + 8) == vim.o.columns, "row below a short tree uses full width")
  local many = {}
  for i = 1, vim.o.lines + 10 do
    many[i] = "item " .. i
  end
  api.nvim_buf_set_lines(tbuf, 0, -1, false, many)
  vim.cmd.redraw()
  assert(R.right(vim.o.lines - 1) == left_of_tree, "tall tree reaching the bottom avoids the tree")
  api.nvim_win_close(tree, true)
end)
if not ok then
  io.stderr:write(tostring(err) .. "\n")
  vim.cmd.cquit()
end
