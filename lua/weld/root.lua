-- Derived from LazyVim (Apache-2.0, folke): lazyvim.util.root
local M = {}

M.spec = { "lsp", { ".git", "lua" }, "cwd" }
local cache = {}

local function realpath(path)
  if path and path ~= "" then
    return vim.fs.normalize(vim.uv.fs_realpath(path) or path)
  end
end

function M.cwd()
  return realpath(vim.uv.cwd()) or ""
end

local detectors = {}

function detectors.cwd()
  return { vim.uv.cwd() }
end

function detectors.lsp(buf)
  local file = realpath(vim.api.nvim_buf_get_name(buf))
  if not file then
    return {}
  end
  local roots = {}
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
    if not vim.list_contains(vim.g.root_lsp_ignore or {}, client.name) then
      for _, folder in ipairs(client.workspace_folders or {}) do
        roots[#roots + 1] = vim.uri_to_fname(folder.uri)
      end
      roots[#roots + 1] = client.root_dir
    end
  end
  return vim.tbl_filter(function(path)
    return vim.fs.relpath(realpath(path) or path, file) ~= nil
  end, roots)
end

local function pattern(buf, patterns)
  patterns = type(patterns) == "string" and { patterns } or patterns
  local found = vim.fs.find(function(name)
    for _, p in ipairs(patterns) do
      if name == p or (p:sub(1, 1) == "*" and vim.endswith(name, p:sub(2))) then
        return true
      end
    end
    return false
  end, { path = realpath(vim.api.nvim_buf_get_name(buf)) or vim.uv.cwd(), upward = true })[1]
  return found and { vim.fs.dirname(found) } or {}
end

local function current_spec()
  return type(vim.g.root_spec) == "table" and vim.g.root_spec or M.spec
end

-- Every spec that matches, deepest path first. `all = false` stops at the first match.
function M.detect(opts)
  opts = opts or {}
  local buf = (not opts.buf or opts.buf == 0) and vim.api.nvim_get_current_buf() or opts.buf
  local ret = {}
  for _, spec in ipairs(opts.spec or current_spec()) do
    local detect = detectors[spec] or (type(spec) == "function" and spec)
    local paths = detect and detect(buf) or not detect and pattern(buf, spec) or {}
    local roots = {}
    for _, path in ipairs(type(paths) == "table" and paths or { paths }) do
      local real = realpath(path)
      if real and not vim.list_contains(roots, real) then
        roots[#roots + 1] = real
      end
    end
    table.sort(roots, function(a, b)
      return #a > #b
    end)
    if #roots > 0 then
      ret[#ret + 1] = { spec = spec, paths = roots }
      if opts.all == false then
        break
      end
    end
  end
  return ret
end

function M.get(opts)
  local buf = opts and opts.buf
  buf = (not buf or buf == 0) and vim.api.nvim_get_current_buf() or buf
  if not cache[buf] then
    local first = M.detect({ all = false, buf = buf })[1]
    cache[buf] = first and first.paths[1] or M.cwd()
  end
  return cache[buf]
end

function M.git()
  local root = M.get()
  return vim.fs.root(root, ".git") or root
end

function M.info()
  local roots = M.detect({ all = true })
  local lines = {}
  for _, root in ipairs(roots) do
    for _, path in ipairs(root.paths) do
      local spec = type(root.spec) == "table" and table.concat(root.spec, ", ") or tostring(root.spec)
      lines[#lines + 1] = ("- [%s] `%s` **(%s)**"):format(#lines == 0 and "x" or " ", path, spec)
    end
  end
  vim.list_extend(lines, { "```lua" })
  vim.list_extend(lines, vim.split("vim.g.root_spec = " .. vim.inspect(current_spec()), "\n"))
  lines[#lines + 1] = "```"
  vim.notify(table.concat(lines, "\n"), vim.log.levels.INFO, { title = "LazyVim Roots" })
  return roots[1] and roots[1].paths[1] or M.cwd()
end

function M.setup()
  cache = {}
  vim.g.root_lsp_ignore = vim.g.root_lsp_ignore or { "copilot" }
  vim.api.nvim_create_user_command("LazyRoot", M.info, { desc = "Roots for the current buffer" })
  vim.api.nvim_create_autocmd({ "LspAttach", "BufWritePost", "DirChanged", "BufEnter" }, {
    group = vim.api.nvim_create_augroup("WeldRoot", { clear = true }),
    callback = function(ev)
      cache[ev.buf] = nil
    end,
  })
end

return M
