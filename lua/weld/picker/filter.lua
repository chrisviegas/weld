-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/core/filter.lua
local api = vim.api
local U = require("weld.picker.util")

local M = {}
M.__index = M

local function normalize(path)
  return vim.fs.normalize(path, { expand_env = false })
end

function M.new(picker)
  local opts = picker.opts
  local self = setmetatable({}, M)
  self.current_buf = api.nvim_get_current_buf()
  self.current_win = api.nvim_get_current_win()
  local function get(v)
    return type(v) == "function" and v(picker) or v or ""
  end
  self.pattern = get(opts.pattern)
  self.search = get(opts.search)
  self.opts = opts.filter or {}
  local cwd = self.opts.cwd
  self:set_cwd(type(cwd) == "string" and cwd or opts.cwd or vim.fn.getcwd(0))
  self.buf = self.opts.buf == true and self.current_buf or self.opts.buf
  self.file = self.buf and normalize(api.nvim_buf_get_name(self.buf))
  self.paths = {}
  for path, want in pairs(self.opts.paths or {}) do
    table.insert(self.paths, { path = normalize(path), want = want })
  end
  return self
end

function M:set_cwd(cwd)
  self.cwd = normalize(cwd)
end

-- A view of the filter whose pattern and search no longer change.
function M:clone(opts)
  local trim = opts and opts.trim and vim.trim or function(s)
    return s
  end
  return setmetatable({ pattern = trim(self.pattern), search = trim(self.search) }, { __index = self })
end

function M:match(item)
  if self.buf and item.buf ~= self.buf and item.file ~= self.file then
    return false
  end
  if not self.opts.cwd and #self.paths == 0 then
    return true
  end
  local path = U.path(item)
  if not path then
    return false
  end
  if self.opts.cwd and path ~= self.cwd and not vim.startswith(path, self.cwd .. "/") then
    return false
  end
  for _, p in ipairs(self.paths) do
    if vim.startswith(path, p.path) ~= p.want then
      return false
    end
  end
  return true
end

function M:filter(items)
  return vim.tbl_filter(function(item)
    return self:match(item)
  end, items)
end

return M
