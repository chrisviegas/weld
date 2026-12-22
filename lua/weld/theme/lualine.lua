-- Derived from lualine.nvim (MIT, shadmansaleh): `theme = "auto"`.
-- The theme named after the colorscheme (its plugin's before ours in lua/lualine/themes), or one made from its groups.
local api = vim.api
local OWN = vim.fs.dirname(debug.getinfo(1, "S").source:sub(2)):gsub("weld/theme$", "")

local function rgb(color)
  return { tonumber(color:sub(2, 3), 16), tonumber(color:sub(4, 5), 16), tonumber(color:sub(6, 7), 16) }
end

local function average(color)
  local c = rgb(color)
  return (c[1] + c[2] + c[3]) / 3 / 256
end

local function change(color, fn)
  local c = vim.tbl_map(function(channel)
    return math.min(255, math.max(0, fn(channel)))
  end, rgb(color))
  return ("#%02x%02x%02x"):format(c[1], c[2], c[3])
end

-- First color that one of the groups has.
local function pick(prop, groups)
  for _, name in ipairs(groups) do
    local hl = api.nvim_get_hl(0, { name = name, link = false })
    local color = hl[hl.reverse and (prop == "bg" and "fg" or "bg") or prop]
    if color then
      return ("#%06x"):format(color)
    end
  end
  return "#000000"
end

local function from_groups()
  local c = {
    normal = pick("bg", { "PmenuSel", "PmenuThumb", "TabLineSel" }),
    insert = pick("fg", { "String", "MoreMsg" }),
    replace = pick("fg", { "Number", "Type" }),
    visual = pick("fg", { "Special", "Boolean", "Constant" }),
    command = pick("fg", { "Identifier" }),
    back1 = pick("bg", { "Normal", "StatusLineNC" }),
    fore = pick("fg", { "Normal", "StatusLine" }),
    back2 = pick("bg", { "StatusLine" }),
  }
  local normal = api.nvim_get_hl(0, { name = "Normal", link = false }).bg
  if normal then
    local n = rgb(("#%06x"):format(normal))
    local percent = (n[1] * 2 + n[2] * 3 + n[3]) / 6 / 256 > 0.5 and -10 or 10
    for name, color in pairs(c) do
      c[name] = change(color, function(channel)
        return channel + channel * percent / 100
      end)
    end
  end

  local function contrast(hl)
    local bg = average(hl.bg)
    for _ = 2, 25 do
      if math.abs(average(hl.fg) - bg) >= 0.3 then
        break
      end
      hl.fg = change(hl.fg, function(channel)
        return channel + (bg > 0.5 and -5 or 5)
      end)
    end
    return hl
  end
  local theme = {}
  for _, mode in ipairs({ "normal", "insert", "replace", "visual", "command" }) do
    theme[mode] = {
      a = contrast({ bg = c[mode], fg = c.back1, gui = "bold" }),
      b = contrast({ bg = c.back1, fg = c[mode] }),
      c = contrast({ bg = c.back2, fg = c.fore }),
    }
  end
  theme.terminal = theme.command
  return theme
end

return function()
  local name = vim.g.colors_name or ""
  if name == "aether" or name == "weld-omarchy" then
    return require("weld.theme.aether").lualine()
  end
  local files = api.nvim_get_runtime_file("lua/lualine/themes/" .. name .. ".lua", true)
  table.sort(files, function(a, b)
    return not vim.startswith(a, OWN) and vim.startswith(b, OWN)
  end)
  local ok, theme = pcall(dofile, files[1] or "")
  return ok and type(theme) == "table" and theme or from_groups()
end
