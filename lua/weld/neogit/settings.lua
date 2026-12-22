-- Derived from neogit (MIT, NeogitOrg)
-- Switches and options survive a restart, per working directory.
local M = {}

local values, path

local function load()
  if not values then
    path = vim.fn.stdpath("state") .. "/weld/neogit/" .. vim.uv.cwd():gsub("/", "%%")
    local f = io.open(path, "rb")
    local ok, decoded = pcall(vim.mpack.decode, f and f:read("*a") or "")
    if f then
      f:close()
    end
    values = ok and type(decoded) == "table" and decoded or {}
  end
  return values
end

function M.get(key, default)
  local v = load()[key]
  if v == nil then
    return default
  end
  return v
end

function M.set(key, value)
  load()
  if value == "" then
    value = nil
  end
  values[key] = value
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = io.open(path, "wb")
  if f then
    f:write(vim.mpack.encode(values))
    f:close()
  end
end

return M
