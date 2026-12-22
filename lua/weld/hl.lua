-- Highlight groups that a colorscheme may define itself: weld only fills the gaps, again after each `:hi clear`.
local api = vim.api

local M = {}
local groups = {} ---@type table<string, string|table|fun(): table>

local function define(name, value)
  local spec = type(value) == "function" and value() or type(value) == "string" and { link = value } or vim.deepcopy(value)
  spec.default = true
  api.nvim_set_hl(0, name, spec)
end

--- `values`: a link target, a definition, or a function that computes one from the current groups.
function M.set(prefix, values)
  if not next(groups) then
    api.nvim_create_autocmd("ColorScheme", {
      group = api.nvim_create_augroup("WeldHighlights", { clear = true }),
      callback = function()
        for name, value in pairs(groups) do
          define(name, value)
        end
      end,
    })
  end
  for name, value in pairs(values) do
    groups[prefix .. name] = value
    define(prefix .. name, value)
  end
end

return M
