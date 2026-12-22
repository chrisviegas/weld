local M = {}

local cached = nil

local function lib_ext()
  if jit and jit.os then
    local os_name = jit.os:lower()
    if os_name == "osx" or os_name == "mac" then
      return ".dylib"
    elseif os_name == "windows" then
      return ".dll"
    end
  end
  return ".so"
end

local function repo_root()
  local src = debug.getinfo(1, "S").source
  if src:sub(1, 1) == "@" then
    src = src:sub(2)
  end
  return vim.fs.normalize(vim.fn.fnamemodify(src, ":p:h:h:h"))
end

function M.load()
  if cached then
    return cached
  end

  local root = repo_root()
  local ext = lib_ext()
  local candidates = {
    root .. "/target/release/libweld_nvim" .. ext,
    root .. "/target/debug/libweld_nvim" .. ext,
  }

  local last_err = nil
  for _, path in ipairs(candidates) do
    if vim.uv.fs_stat(path) then
      local loader, err = package.loadlib(path, "luaopen_weld_nvim")
      if loader then
        local ok, mod = pcall(loader)
        if ok then
          cached = mod
          return cached
        end
        last_err = tostring(mod)
      else
        last_err = tostring(err)
      end
    end
  end

  error(
    "weld: native library libweld_nvim"
      .. ext
      .. " not found or failed to load. Build with `cargo build --release`. Last error: "
      .. tostring(last_err)
  )
end

return M
