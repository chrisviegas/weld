-- Value animation. Derived from snacks.nvim animate (Apache-2.0, Folke Lemaitre).
local M = {}

M.easing = {
  linear = function(t, b, c, d)
    return c * t / d + b
  end,
  outQuad = function(t, b, c, d)
    t = t / d
    return -c * t * (t - 2) + b
  end,
}

local active = {}

-- vim.g/b.snacks_animate and vim.g/b.snacks_animate_<name>, buffer first, on by default.
function M.enabled(buf, name)
  for _, key in ipairs({ "snacks_animate", "snacks_animate_" .. name }) do
    local value = vim.b[buf][key]
    if value == nil then
      value = vim.g[key]
    end
    if value == false then
      return false
    end
  end
  return true
end

function M.stop(id)
  if active[id] then
    active[id]:stop()
    active[id]:close()
    active[id] = nil
  end
end

-- Animate integers `from` -> `to`; cb(value, done). opts: id, step (ms per unit), total (max ms), easing.
function M.run(from, to, cb, opts)
  M.stop(opts.id)
  if from == to then
    return cb(from, true)
  end
  local distance = math.abs(to - from)
  local duration = math.min(opts.step * distance, opts.total)
  local count = math.max(math.floor(duration / math.max(duration / distance, 1000 / 120) + 0.5), 1)
  if opts.easing ~= "linear" then
    count = math.max(count, 10)
  end
  local easing, i = M.easing[opts.easing], 0
  local timer = assert(vim.uv.new_timer())
  active[opts.id] = timer
  timer:start(0, math.max(1, math.floor(duration / count)), vim.schedule_wrap(function()
    if active[opts.id] ~= timer then
      return
    end
    i = i + 1
    local done = i >= count
    if done then
      M.stop(opts.id)
    end
    cb(done and to or math.floor(easing(i, from, to - from, count) + 0.5), done)
  end))
end

return M
