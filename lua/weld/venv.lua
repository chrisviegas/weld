local M = {}
local uv = vim.uv

local function valid(path)
  return path and path ~= "" and vim.fn.executable(path .. "/bin/python") == 1
end

-- Discovery must not execute a project-supplied interpreter just to label it.
local function version(path)
  local cfg = path .. "/pyvenv.cfg"
  if vim.fn.filereadable(cfg) == 1 then
    local ok, lines = pcall(vim.fn.readfile, cfg, "", 50)
    if ok then
      for _, line in ipairs(lines) do
        local value = line:match("^version%s*=%s*([%d.]+)") or line:match("^version_info%s*=%s*([%d.]+)")
        if value then
          return value:gsub("%.$", "")
        end
      end
    end
  end
  return (uv.fs_realpath(path .. "/bin/python") or ""):match("/python([%d.]+)$")
end

function M.discover(root)
  root = root or require("weld.root").get() or vim.fn.getcwd()
  local found, seen = {}, {}
  local function add(dir)
    local path = dir and uv.fs_realpath(dir)
    if path and not seen[path] and valid(path) then
      seen[path] = true
      table.insert(found, { path = path, version = version(path) })
    end
  end
  for _, name in ipairs({ ".venv", "venv", ".virtualenv", "env" }) do
    add(vim.fs.joinpath(root, name))
  end
  add(vim.env.VIRTUAL_ENV)
  for _, dir in ipairs({ "~/.cache/pypoetry/virtualenvs", "~/.local/share/virtualenvs", "~/.virtualenvs" }) do
    dir = vim.fs.normalize(dir)
    for name in vim.fs.dir(dir) do
      add(vim.fs.joinpath(dir, name))
    end
  end
  return found
end

local environments = {}
local saved

local function sync_environment()
  if not next(environments) then return end
  local path = environments[require("weld.root").get()]
  if saved and saved.active == path and vim.env.VIRTUAL_ENV == path then return end
  if saved then
    vim.env.VIRTUAL_ENV, vim.env.PATH = saved.venv, saved.path
    saved = nil
  end
  if not path then return end
  saved = { active = path, venv = vim.env.VIRTUAL_ENV, path = vim.env.PATH }
  local bin = path .. "/bin"
  local old = saved.venv and saved.venv .. "/bin"
  local entries = { bin }
  for _, entry in ipairs(vim.split(saved.path or "", ":", { plain = true })) do
    if entry ~= bin and entry ~= old then table.insert(entries, entry) end
  end
  vim.env.VIRTUAL_ENV, vim.env.PATH = path, table.concat(entries, ":")
end

function M.activate(venv_path)
  local path = uv.fs_realpath(venv_path)
  if not valid(path) then
    vim.notify("Invalid virtual environment " .. venv_path, vim.log.levels.ERROR)
    return false
  end
  local bin = path .. "/bin"
  local root = require("weld.root").get()
  environments[root] = path
  sync_environment()

  for _, client in ipairs(vim.lsp.get_clients()) do
    if (client.name == "basedpyright" or client.name == "pyright")
      and client.root_dir and vim.fs.normalize(client.root_dir) == root then
      -- Both servers re-read workspace/configuration on notification.
      client.settings = vim.tbl_deep_extend("force", client.settings or {}, {
        python = { pythonPath = bin .. "/python" },
      })
      client.config.settings = client.settings
      if client:notify("workspace/didChangeConfiguration", { settings = client.settings }) == false then
        vim.notify("Could not update " .. client.name .. " for " .. root, vim.log.levels.WARN)
      end
    end
  end
  vim.notify("Python virtual environment activated " .. vim.fn.fnamemodify(path, ":~"))
  return true
end

function M.select()
  local items = M.discover()
  if #items == 0 then
    vim.notify("No Python virtual environments found", vim.log.levels.WARN)
    return
  end
  vim.ui.select(items, {
    prompt = "Select Python VirtualEnv",
    format_item = function(item)
      local suffix = item.version and ("  (Python " .. item.version .. ")") or ""
      return vim.fn.fnamemodify(item.path, ":~") .. suffix
    end,
  }, function(item)
    if item then
      M.activate(item.path)
    end
  end)
end

function M.setup()
  vim.api.nvim_create_autocmd({ "BufEnter", "BufFilePost", "DirChanged", "LspAttach", "LspDetach" }, {
    group = vim.api.nvim_create_augroup("WeldVenv", { clear = true }),
    callback = function(ev)
      if ev.event == "LspDetach" then
        vim.schedule(sync_environment)
      else
        sync_environment()
      end
    end,
  })
  vim.keymap.set("n", "<leader>cv", M.select, { desc = "Select Python VirtualEnv" })
  vim.api.nvim_create_user_command("WeldVenv", M.select, {})
end

return M
