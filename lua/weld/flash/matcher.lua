-- Derived from flash.nvim (Apache-2.0, Folke Lemaitre)
local Pos = require("weld.flash.pos")

local M = {}
M.__index = M

function M.new(win)
  local self = setmetatable({}, M)
  self.matches = {}
  self.win = win
  return self
end

function M.from(fn)
  return function(win, state)
    local ret = M.new(win)
    ret.get = function(self, opts)
      local matches = fn(win, state, opts)
      if state.opts.filter then
        matches = state.opts.filter(matches, state) or matches
      end
      self:set(matches)
      return M.get(self, opts)
    end

    return ret
  end
end

function M.defaults(...)
  local other = vim.tbl_filter(function(k)
    return k ~= nil
  end, { ... })

  local opts = vim.tbl_extend("force", {
    pos = vim.api.nvim_win_get_cursor(0),
    forward = true,
    wrap = true,
    count = 1,
  }, {}, unpack(other))
  opts.pos = Pos(opts.pos)
  return opts
end

function M:find(opts)
  opts = M.defaults(opts)

  if opts.count == 0 then
    for _, match in ipairs(self.matches) do
      if match.pos == opts.pos then
        return match
      end
    end
    return
  end

  local idx

  if opts.match then
    for m, match in ipairs(self.matches) do
      if match.pos == opts.match.pos and match.end_pos == opts.match.end_pos then
        idx = m + (opts.forward and 1 or -1)
        break
      end
    end
  elseif opts.forward then
    for i = 1, #self.matches, 1 do
      if self.matches[i].pos > opts.pos then
        idx = i
        break
      end
    end
  else
    for i = #self.matches, 1, -1 do
      if self.matches[i].pos < opts.pos then
        idx = i
        break
      end
    end
  end

  if not idx then
    if not opts.wrap then
      return
    end
    idx = opts.forward and 1 or #self.matches
  end

  if opts.forward then
    idx = idx + opts.count - 1
  else
    idx = idx - opts.count + 1
  end

  if opts.wrap then
    idx = (idx - 1) % #self.matches + 1
  end
  return self.matches[idx]
end

function M:labels(labels)
  return labels
end

function M:get(opts)
  return M.filter(self.matches, opts)
end

function M.filter(matches, opts)
  opts = opts or {}
  opts.from = opts.from and Pos(opts.from)
  opts.to = opts.to and Pos(opts.to)
  return vim.tbl_filter(function(match)
    if opts.from and match.end_pos < opts.from then
      return false
    end
    if opts.to and match.pos > opts.to then
      return false
    end
    return true
  end, matches)
end

function M:set(matches)
  for _, match in ipairs(matches) do
    match.pos = Pos(match.pos)
    match.end_pos = Pos(match.end_pos)
    match.win = match.win or self.win
  end

  table.sort(matches, function(a, b)
    if a.win ~= b.win then
      return a.win < b.win
    end
    if a.pos ~= b.pos then
      return a.pos < b.pos
    end
    local da = a.depth or 0
    local db = b.depth or 0
    if da ~= db then
      return da < db
    end
    return a.end_pos < b.end_pos
  end)
  self.matches = matches
end

return M
