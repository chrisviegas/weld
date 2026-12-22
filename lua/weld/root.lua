local M = {}
local cache = {}

function M.cwd()
  return vim.uv.cwd() or vim.fn.getcwd()
end

local function detect(buf)
  local root
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
    local dir = client.root_dir
    if client.name ~= "copilot" and dir and dir ~= "" and (not root or #dir > #root) then
      root = dir
    end
  end
  return root or vim.fs.root(buf, { { ".git", "lua" } }) or M.cwd()
end

function M.get(opts)
  opts = opts or {}
  local buf = opts.buf
  if not buf or buf == 0 then
    buf = vim.api.nvim_get_current_buf()
  end
  cache[buf] = cache[buf] or detect(buf)
  return opts.normalize == false and cache[buf] or vim.fs.normalize(cache[buf])
end

function M.git()
  return vim.fs.root(0, ".git") or M.cwd()
end

function M.setup()
  cache = {}
  vim.api.nvim_create_autocmd({ "LspAttach", "LspDetach", "BufWritePost", "DirChanged", "BufEnter", "BufDelete", "BufFilePost", "BufWipeout" }, {
    group = vim.api.nvim_create_augroup("WeldRoot", { clear = true }),
    callback = function(ev)
      if ev.event == "DirChanged" then
        cache = {}
      else
        cache[ev.buf] = nil
      end
    end,
  })
end

return M
