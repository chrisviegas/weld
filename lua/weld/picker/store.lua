-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/util/history.lua and picker/core/frecency.lua
local api, fn, uv = vim.api, vim.fn, vim.uv
local bridge = require("weld.bridge")

local M = {}

local HALF_LIFE = 30 * 24 * 3600 -- seconds
local LAMBDA = math.log(2) / HALF_LIFE
local MAX_FRECENCY, MAX_HISTORY = 10000, 1000

-- JSON tables kept in memory and written on exit. A file that another Neovim wrote meanwhile wins.
local stores = {}

local function store(name)
  if not stores[name] then
    local path = fn.stdpath("data") .. "/weld/picker-" .. name .. ".json"
    local ok, data = pcall(function()
      return vim.json.decode(bridge.store_read(path))
    end)
    stores[name] = { path = path, data = ok and type(data) == "table" and data or {}, loaded = os.time() }
  end
  return stores[name].data
end

local function trim_frecency(data)
  local paths = vim.tbl_keys(data)
  table.sort(paths, function(a, b)
    return data[a] > data[b]
  end)
  for i = MAX_FRECENCY + 1, #paths do
    data[paths[i]] = nil
  end
end

api.nvim_create_autocmd("VimLeavePre", {
  group = api.nvim_create_augroup("weld.picker.store", { clear = true }),
  callback = function()
    for name, s in pairs(stores) do
      local stat = uv.fs_stat(s.path)
      if next(s.data) and not (stat and stat.mtime.sec > s.loaded) then
        if name == "frecency" then
          trim_frecency(s.data)
        end
        bridge.store_write(s.path, vim.json.encode(s.data))
      end
    end
  end,
})

-- Input history of one source. A picker owns one record (`idx`), kept up to date while it is open.
local History = {}
History.__index = History

function M.history(source)
  local all = store("history")
  local data = vim.tbl_filter(function(r)
    return r.pattern ~= "" or r.search ~= ""
  end, all[source] or {})
  data = vim.list_slice(data, math.max(1, #data - MAX_HISTORY + 1))
  all[source] = data
  return setmetatable({ data = data, idx = #data + 1, cursor = #data + 1 }, History)
end

-- Browsing old records must not overwrite the current one, except on close (`force`).
function History:record(value, force)
  if (force or self.cursor == self.idx) and not vim.deep_equal(self.data[self.idx - 1], value) then
    self.data[self.idx] = value
  end
end

function History:move(step)
  self.cursor = math.max(1, math.min(self.cursor + step, self.idx))
  return self.data[self.cursor]
end

-- A frecency score decays exponentially; it is stored as the date when it reaches 1.
local function to_score(deadline, now)
  return math.exp(LAMBDA * (deadline - now))
end

local function visit(buf)
  if not api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" or not vim.bo[buf].buflisted then
    return
  end
  local file = vim.fs.normalize(api.nvim_buf_get_name(buf), { expand_env = false })
  if file == "" or not uv.fs_stat(file) then
    return
  end
  local data, now = store("frecency"), os.time()
  local score = (data[file] and to_score(data[file], now) or 0) + 1
  data[file] = now + math.log(score) / LAMBDA
end

-- Starts with the first picker that ranks by frecency.
local tracking = false
local function track_visits()
  if tracking then
    return
  end
  tracking = true
  for _, buf in ipairs(api.nvim_list_bufs()) do
    visit(buf)
  end
  api.nvim_create_autocmd("BufWinEnter", {
    group = api.nvim_create_augroup("weld.picker.frecency", { clear = true }),
    callback = function(ev)
      if api.nvim_win_get_config(0).relative == "" then
        visit(ev.buf)
      end
    end,
  })
end

-- Sum of the scores of the files below each directory: { [dir] = score }.
function M.dir_frecency(dirs)
  track_visits()
  local wanted, now = {}, os.time()
  for _, dir in ipairs(dirs) do
    wanted[dir] = 0
  end
  for file, deadline in pairs(store("frecency")) do
    for dir in vim.fs.parents(file) do
      if wanted[dir] then
        wanted[dir] = wanted[dir] + to_score(deadline, now)
      end
    end
  end
  return wanted
end

return M
