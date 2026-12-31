-- Derived from neogit (MIT, NeogitOrg)
local popup = require("weld.neogit.popup")
local settings = require("weld.neogit.settings")

local function toggle(key, default)
  return function()
    settings.set("margin--" .. key, not settings.get("margin--" .. key, default))
  end
end

return function()
  popup.open({
    name = "NeogitMarginPopup",
    args = {
      popup.switch("o", "topo", "Order commits by", { suffix = "-order", options = {
        { display = "", value = "" },
        { display = "topo", value = "topo" },
        { display = "author-date", value = "author-date" },
        { display = "date", value = "date" },
      } }),
      popup.switch("d", "decorate", "Show refnames", { on = true, internal = true }),
    },
    actions = {
      -- Every action of a popup refreshes the status buffer afterwards.
      { "Refresh", { "g", "buffer", function() end, stay = true } },
      {
        "Margin",
        { "L", "toggle visibility", toggle("visibility", true), stay = true },
        { "l", "cycle style", function()
          settings.set("margin--date_style", settings.get("margin--date_style", 1) % 3 + 1)
        end, stay = true },
        { "d", "toggle details", toggle("details", true), stay = true },
        { "x", "toggle shortstat", toggle("shortstat", false), stay = true },
      },
    },
  })
end
