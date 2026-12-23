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
end)
if not ok then
  io.stderr:write(tostring(err) .. "\n")
  vim.cmd.cquit()
end
