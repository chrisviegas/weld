-- The Baseline icon of the CSS and HTML servers: how widely browsers support a property. They write it inside the
-- text as an SVG (`data:`), which would be hidden and still leave its wrapped rows as a hole. Here it is a real
-- picture in terminals with graphics, and a dot in the color of its state in the others.
local api = vim.api
local round = require("weld.round")
local M = {}

local NS = api.nvim_create_namespace("weld_baseline")
local DOT = "\u{25cf}"
local COLS = 3
local SAMPLES = 4 -- per axis and pixel
local GROUPS = {
  ["Widely available"] = "DiagnosticOk",
  ["Newly available"] = "DiagnosticInfo",
  ["Limited availability"] = "DiagnosticWarn",
}
local svgs = {} ---@type table<string, string> by state, as the servers sent them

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
    local data, state = line:match("^!%[Baseline icon%]%(data:image/svg%+xml;base64,([^)]*)%) _(%a+ %a+)")
    local ok, svg = pcall(vim.base64.decode, data or "")
    if state and ok then
      svgs[state] = svg
    end
    return (line:gsub("!%[([^%]]*)%]%(data:[^)]*%)", function(name)
      return name == "Baseline icon" and DOT or name
    end))
  end, lines)
end

--- The size of an SVG and its shapes in drawing order; nil when it has anything but filled shapes of straight lines.
---@return {width:number, height:number, shapes:{color:integer, points:number[][]}[]}?
local function parse(svg, dark)
  local width, height = svg:match('viewBox="0 0 ([%d.]+) ([%d.]+)"')
  local fills = {}
  for class, color in svg:gmatch("%.([%w-]+)%s*{%s*fill:%s*#(%x%x%x%x%x%x)") do
    fills[class] = dark and color or fills[class] or color -- the second one is for dark backgrounds
  end
  local shapes = {}
  for tag in svg:gmatch("<path.->") do
    local path = tag:match('%sd="([^"]*)"')
    local color = tag:match('fill="#(%x%x%x%x%x%x)"') or fills[tag:match('class="([^"]*)"')]
    if not (path and color and path:find("^M[%d%s.L-]+Z$")) then
      return
    end
    local points = {}
    for x, y in path:gmatch("([%d.-]+)%s+([%d.-]+)") do
      points[#points + 1] = { tonumber(x), tonumber(y) }
    end
    shapes[#shapes + 1] = { color = tonumber(color, 16), points = points }
  end
  if width and #shapes > 0 then
    return { width = tonumber(width), height = tonumber(height), shapes = shapes }
  end
end

--- RGBA pixels of `picture`, as large as fits in the middle of `width` x `height`.
local function pixels(picture, width, height)
  local scale = math.min(width / picture.width, height / picture.height) * SAMPLES
  local left = (width * SAMPLES - picture.width * scale) / 2
  local top = (height * SAMPLES - picture.height * scale) / 2
  local out = {}
  for y = 0, height - 1 do
    local sums = {}
    for x = 1, width do
      sums[x] = { 0, 0, 0, 0 }
    end
    for sample = 0, SAMPLES - 1 do
      local line, row = {}, (y * SAMPLES + sample + 0.5 - top) / scale
      for _, shape in ipairs(picture.shapes) do
        local crossings, from = {}, shape.points[#shape.points]
        for _, to in ipairs(shape.points) do
          if (from[2] > row) ~= (to[2] > row) then
            crossings[#crossings + 1] = from[1] + (row - from[2]) / (to[2] - from[2]) * (to[1] - from[1])
          end
          from = to
        end
        table.sort(crossings)
        for i = 1, #crossings, 2 do
          for x = math.ceil(crossings[i] * scale + left - 0.5), math.ceil(crossings[i + 1] * scale + left - 0.5) - 1 do
            line[x] = shape.color
          end
        end
      end
      for x, color in pairs(line) do
        local sum = sums[math.floor(x / SAMPLES) + 1]
        if sum then
          sum[1] = sum[1] + math.floor(color / 0x10000)
          sum[2] = sum[2] + math.floor(color / 0x100) % 0x100
          sum[3] = sum[3] + color % 0x100
          sum[4] = sum[4] + 1
        end
      end
    end
    for _, sum in ipairs(sums) do
      local n = math.max(sum[4], 1)
      local alpha = math.floor(sum[4] / SAMPLES ^ 2 * 255 + 0.5)
      out[#out + 1] = string.char(math.floor(sum[1] / n), math.floor(sum[2] / n), math.floor(sum[3] / n), alpha)
    end
  end
  return table.concat(out)
end
M._parse, M._pixels = parse, pixels

local function picture(state)
  local dark = vim.o.background == "dark"
  local parsed = round.filled() and svgs[state] and parse(svgs[state], dark)
  if parsed then
    return round.picture(("baseline:%s:%s"):format(state, dark), COLS, function(width, height)
      return pixels(parsed, width, height)
    end)
  end
end

--- Put the icon, or its color, on the dots that `replace` left in `buf`.
function M.paint(buf)
  api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  for row, line in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
    local state = line:match("^" .. DOT .. " _(%a+ %a+)")
    if GROUPS[state] then
      local chunks = picture(state)
      api.nvim_buf_set_extmark(buf, NS, row - 1, 0, {
        end_col = #DOT,
        hl_group = GROUPS[state],
        conceal = chunks and "" or nil,
        virt_text = chunks,
        virt_text_pos = chunks and "inline" or nil,
      })
    end
  end
end

return M
