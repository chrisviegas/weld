-- The Baseline icon of the CSS and HTML servers: how widely browsers support a property. They write it inside the
-- text as an SVG (`data:`), which would be hidden and still leave its wrapped rows as a hole. Here it is a dot in the
-- color of its state.
local api = vim.api
local M = {}

local NS = api.nvim_create_namespace("weld_baseline")
local DOT = "\u{25cf}"
local GROUPS = {
  ["Widely available"] = "DiagnosticOk",
  ["Newly available"] = "DiagnosticInfo",
  ["Limited availability"] = "DiagnosticWarn",
}

--- `lines` of Markdown with a dot for the Baseline icon; any other picture inside the text leaves its name.
function M.replace(lines)
  local fenced = false
  return vim.tbl_map(function(line)
    if line:find("^%s*```") then
      fenced = not fenced
    end
    if fenced or not line:find("](data:", 1, true) then
      return line
    end
    return (line:gsub("!%[([^%]]*)%]%(data:[^)]*%)", function(name)
      return name == "Baseline icon" and DOT or name
    end))
  end, lines)
end

--- Color the dots that `replace` left in `buf`.
function M.paint(buf)
  api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  for row, line in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
    local state = line:match("^" .. DOT .. " _(%a+ %a+)")
    if GROUPS[state] then
      api.nvim_buf_set_extmark(buf, NS, row - 1, 0, {
        end_col = #DOT,
        hl_group = GROUPS[state],
      })
    end
  end
end

return M
