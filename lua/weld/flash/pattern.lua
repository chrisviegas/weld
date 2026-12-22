-- Derived from flash.nvim (Apache-2.0, Folke Lemaitre)
local Util = require("weld.flash.util")

local M = {}
M.__index = M

function M.new(pattern, mode, trigger)
  local self = setmetatable({}, M)
  self.mode = mode
  self.trigger = trigger or ""
  self:set(pattern or "")
  return self
end

function M:__eq(other)
  return other and other.pattern == self.pattern and other.mode == self.mode
end

function M:clone()
  return M.new(self.pattern, self.mode, self.trigger)
end

function M:empty()
  return self.pattern == ""
end

function M:set(pattern)
  if pattern ~= self.pattern then
    self.pattern = pattern
    if pattern == "" then
      self.search = ""
      self.skip = ""
    else
      if self.trigger ~= "" and pattern:sub(-1) == self.trigger then
        pattern = pattern:sub(1, -2)
      end
      self.search, self.skip = M._get(pattern, self.mode)
    end
    return false
  end
  return true
end

function M:extend(char)
  if char == Util.BS then
    return self.pattern:sub(1, -2)
  end
  return self.pattern .. char
end

function M:__call()
  return self.pattern
end

function M._get(pattern, mode)
  local skip
  if type(mode) == "function" then
    pattern, skip = mode(pattern)
  elseif mode == "exact" then
    pattern, skip = M._exact(pattern)
  elseif mode == "fuzzy" then
    pattern, skip = M._fuzzy(pattern)
  end
  return pattern, skip or pattern
end

function M._exact(pattern)
  return "\\V" .. pattern:gsub("\\", "\\\\")
end

function M._fuzzy(pattern, opts)
  opts = vim.tbl_deep_extend("force", {
    ignorecase = vim.go.ignorecase,
    whitespace = false,
  }, opts or {})

  local sep = opts.whitespace and ".\\{-}" or "\\[^\\ ]\\{-}"

  local chars = vim.tbl_map(function(c)
    return c == "\\" and "\\\\" or c
  end, vim.fn.split(pattern, "\\zs"))

  local ret = "\\V" .. table.concat(chars, sep) .. (opts.ignorecase and "\\c" or "\\C")
  return ret, ret .. sep
end

return M
