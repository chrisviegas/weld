-- Python virtual environments: what venv-selector.nvim does under LazyVim's python extra.
-- Selections are remembered per project in venv-selector's own cache file.
local M = {}
local api = vim.api

local CACHE = vim.fn.expand("~/.cache/venv-selector/venvs2.json")
local TIMEOUT = 5000

-- fd searches, best source first. $CWD, $FILE_DIR and $WORKSPACE stand for the project being edited.
local HOME_VENVS = { "--no-ignore-vcs" }
local PROJECT = { "-HI", "-a", "-L", "-E", "/proc" }
local PYTHON = "/bin/python$"
local SEARCHES = {
  { name = "workspace", icon = "💼", pattern = PYTHON, dirs = { "$WORKSPACE" }, args = PROJECT },
  { name = "file", icon = "📄", pattern = PYTHON, dirs = { "$FILE_DIR" }, args = PROJECT },
  {
    name = "pixi",
    pattern = PYTHON,
    dirs = { "~/.pixi/envs", "$PIXI_HOME", "$CWD/.pixi/envs", "$WORKSPACE/.pixi/envs" },
    args = { "-HI" },
    type = "anaconda",
  },
  { name = "poetry", icon = "📜", pattern = PYTHON, dirs = { "~/.cache/pypoetry/virtualenvs" } },
  { name = "pipenv", pattern = PYTHON, dirs = { "~/.local/share/virtualenvs" } },
  { name = "virtualenvs", pattern = "/python$", dirs = { "~/.virtualenvs" } },
  {
    name = "pyenv",
    icon = "⚙️",
    pattern = PYTHON,
    dirs = { "~/.pyenv/versions" },
    args = { "--no-ignore-vcs", "-L", "-E", "pkgs/", "-E", "envs/" },
  },
  {
    name = "hatch",
    icon = "🥚",
    pattern = "/python$",
    dirs = { "~/.local/share/hatch" },
    args = { "--no-ignore-vcs", "-E", "*-build*" },
  },
  { name = "anaconda_envs", icon = "🐊", pattern = PYTHON, dirs = { "~/.conda/envs" }, type = "anaconda" },
  { name = "anaconda_base", icon = "🐊", pattern = "/python$", dirs = { "/opt/anaconda/bin" }, type = "anaconda" },
  { name = "miniconda_envs", icon = "🔬", pattern = PYTHON, dirs = { "~/miniconda3/envs" }, type = "anaconda" },
  { name = "miniconda_base", icon = "🔬", pattern = "/python$", dirs = { "~/miniconda3/bin" }, type = "anaconda" },
  { name = "pipx", icon = "📦", pattern = PYTHON, dirs = { "~/.local/share/pipx/venvs", "~/.local/pipx/venvs" } },
  {
    name = "cwd",
    icon = "🏠",
    pattern = PYTHON,
    dirs = { "$CWD" },
    args = { "-HI", "-a", "-L", "-E", "/proc", "-E", ".git/", "-E", ".wine/", "-E", ".steam/", "-E", "Steam/", "-E", "site-packages/" },
  },
}

---@class weld.Venv
---@field python string
---@field type "venv"|"anaconda"|"uv"
---@field source? string

local active ---@type weld.Venv?

local function is_python(buf)
  return api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == "" and vim.bo[buf].filetype == "python"
end

-- Clients made for python, not the ones that also happen to handle it.
local function python_clients(filter)
  return vim.tbl_filter(function(client)
    local filetypes = client.config.filetypes or {}
    return vim.list_contains(filetypes, "python") and #filetypes <= 8 and not client:is_stopped()
  end, vim.lsp.get_clients(filter))
end

-- Deepest language server root, else the directory of the file.
local function project(buf)
  local root
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf })) do
    local dir = client.config.root_dir
    if type(dir) == "string" and #dir > #(root or "") then
      root = dir
    end
  end
  local file = api.nvim_buf_get_name(buf)
  return root or file ~= "" and vim.fs.dirname(file) or nil
end

local function read_cache()
  local ok, cache = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(CACHE), "\n"))
  end)
  return ok and type(cache) == "table" and cache or {}
end

local function write_cache(cache)
  vim.fn.mkdir(vim.fs.dirname(CACHE), "p")
  if vim.fn.writefile({ vim.json.encode(cache) }, CACHE) ~= 0 then
    vim.notify("Could not write " .. CACHE, vim.log.levels.WARN)
  end
end

local function set_environment(venv)
  local old = active and vim.fs.dirname(active.python)
  local bin = vim.fs.dirname(venv.python)
  local entries = vim.tbl_filter(function(entry)
    return entry ~= bin and entry ~= old
  end, vim.split(vim.env.PATH, ":", { plain = true }))
  vim.env.PATH = table.concat(vim.list_extend({ bin }, entries), ":")
  vim.env.VIRTUAL_ENV = venv.type == "venv" and vim.fs.dirname(bin) or nil
  vim.env.CONDA_PREFIX = venv.type == "anaconda" and vim.fs.dirname(bin) or nil
end

-- Restart the python servers of the project that run with another interpreter.
local function restart_servers(venv, buf)
  local root = project(buf)
  local dir = vim.fs.dirname(vim.fs.dirname(venv.python))
  for _, client in ipairs(python_clients()) do
    local config = client.config
    local mine = config.root_dir and config.root_dir == root or not config.root_dir and client.attached_buffers[buf]
    if mine and vim.tbl_get(config, "settings", "python", "pythonPath") ~= venv.python then
      config.settings = vim.tbl_deep_extend("force", config.settings or {}, {
        python = { pythonPath = venv.python, venv = vim.fs.basename(dir), venvPath = vim.fs.dirname(dir) },
      })
      config.cmd_env = vim.tbl_extend("force", config.cmd_env or {}, {
        [venv.type == "anaconda" and "CONDA_PREFIX" or "VIRTUAL_ENV"] = dir,
      })
      client:_restart()
    end
  end
end

---@param venv weld.Venv
---@param buf integer
function M.activate(venv, buf)
  if vim.fn.executable(venv.python) == 0 then
    return
  end
  if not active or active.python ~= venv.python or active.type ~= venv.type then
    set_environment(venv)
    active = venv
  end
  restart_servers(venv, buf)
end

-- PEP 723: the script declares its own dependencies between `# /// script` and `# ///`.
local function is_uv_script(buf)
  local started = false
  for _, line in ipairs(api.nvim_buf_get_lines(buf, 0, 200, false)) do
    if started and line:match("^%s*#%s*///%s*$") then
      return true
    end
    started = started or line:match("^%s*#%s*///%s*script%s*$") ~= nil
  end
  return false
end

local uv_state = {} ---@type table<integer, {tick?: integer, python?: string, running?: boolean}>

local function activate_uv(buf)
  local state = uv_state[buf] or {}
  uv_state[buf] = state
  local function apply()
    if state.python and buf == api.nvim_get_current_buf() then
      M.activate({ python = state.python, type = "uv" }, buf)
    end
  end
  local tick = api.nvim_buf_get_changedtick(buf)
  if state.running or state.tick == tick or vim.fn.executable("uv") == 0 then
    return apply()
  end
  state.running, state.tick = true, tick
  local file = api.nvim_buf_get_name(buf)
  local opts = { text = true, cwd = vim.fs.dirname(file) }
  local function done(python)
    state.running, state.python = false, python or state.python
    if is_python(buf) then
      apply()
    end
  end
  vim.system({ "uv", "sync", "--script", file }, opts, vim.schedule_wrap(function(sync)
    if sync.code ~= 0 then
      vim.notify(vim.trim(sync.stderr), vim.log.levels.ERROR, { title = "VenvSelect" })
      return done()
    end
    vim.system({ "uv", "python", "find", "--script", file }, opts, vim.schedule_wrap(function(find)
      done(find.code == 0 and vim.trim(find.stdout) or nil)
    end))
  end))
end

-- Bring back what was chosen for the project of `buf`.
local function restore(buf)
  if not is_python(buf) or api.nvim_buf_get_name(buf) == "" then
    return
  end
  if is_uv_script(buf) then
    return activate_uv(buf)
  end
  local root = project(buf)
  local cache = read_cache()
  local entry = cache[root]
  if type(entry) ~= "table" or type(entry.value) ~= "string" then
    return
  end
  if vim.fn.filereadable(entry.value) == 0 then
    cache[root] = nil
    return write_cache(cache)
  end
  M.activate({ python = entry.value, type = entry.type, source = entry.source }, buf)
end

---@param buf integer
---@param command? string shell command listing interpreters, instead of the built-in searches
---@param on_results fun(found: weld.Venv[], done: boolean)
---@return fun() stop
function M.search(buf, command, on_results)
  local vars = { CWD = { vim.fn.getcwd() }, FILE_DIR = { vim.fs.dirname(api.nvim_buf_get_name(buf)) }, WORKSPACE = {} }
  for _, client in ipairs(python_clients({ bufnr = buf })) do
    for _, folder in ipairs(client.workspace_folders or {}) do
      if not vim.list_contains(vars.WORKSPACE, folder.name) then
        table.insert(vars.WORKSPACE, folder.name)
      end
    end
  end

  local jobs, found, pending = {}, {}, 1
  local function finish(search, stdout)
    pending = pending - 1
    for python in (stdout or ""):gmatch("[^\r\n]+") do
      local venv = { python = python, type = search.type or "venv", source = search.name, icon = search.icon or "🐍" }
      venv.rank = search.rank
      table.insert(found, venv)
    end
    on_results(found, pending == 0)
  end
  local function run(search, cmd)
    pending = pending + 1
    jobs[#jobs + 1] = vim.system(cmd, { text = true, timeout = TIMEOUT }, vim.schedule_wrap(function(res)
      if res.code == 124 then
        vim.notify(
          ("Search '%s' took more than 5 seconds and was stopped. Avoid using VenvSelect in $HOME directory."):format(search.name),
          vim.log.levels.ERROR,
          { title = "VenvSelect" }
        )
      end
      finish(search, res.stdout)
    end))
  end

  if command then
    local shell = vim.list_extend({ vim.o.shell }, vim.split(vim.o.shellcmdflag, "%s+"))
    run({ name = "interactive", rank = 0 }, vim.list_extend(shell, { (command:gsub("%$CWD", vim.fn.getcwd())) }))
  end
  for rank, search in ipairs(command and {} or SEARCHES) do
    search.rank = rank
    local dirs = {}
    for _, dir in ipairs(search.dirs) do
      local var = dir:match("^%$([%u_]+)")
      for _, value in ipairs(var and (vars[var] or { vim.env[var] }) or { "" }) do
        local path = vim.fs.normalize(var and value .. dir:sub(#var + 2) or dir)
        if vim.fn.isdirectory(path) == 1 then
          table.insert(dirs, path)
        end
      end
    end
    if #dirs > 0 then
      local cmd = { "fd", "--full-path", "--color", "never" }
      vim.list_extend(cmd, search.args or HOME_VENVS)
      run(search, vim.list_extend(vim.list_extend(cmd, { search.pattern }), dirs))
    end
  end
  finish({}, nil)
  return function()
    vim.iter(jobs):each(function(job)
      job:kill("sigterm")
    end)
  end
end

-- Active first, then by source and closeness to the file. One entry per interpreter.
local function arrange(found, dir)
  local best = {}
  for _, venv in ipairs(found) do
    local other = best[venv.python]
    -- `workspace` and `cwd` overlap with the dedicated searches, which say more about the environment.
    local weight = ({ cwd = 3, workspace = 2, file = 1 })[venv.source] or 0
    if not other or weight < other.weight then
      best[venv.python] = vim.tbl_extend("force", venv, { weight = weight })
    end
  end
  local here = vim.split(dir, "/")
  local function closeness(venv)
    local parts, n = vim.split(venv.python, "/"), 0
    while parts[n + 1] and parts[n + 1] == here[n + 1] do
      n = n + 1
    end
    return n
  end
  local ret = vim.tbl_values(best)
  table.sort(ret, function(a, b)
    local a_active, b_active = active and a.python == active.python, active and b.python == active.python
    if a_active ~= b_active then
      return a_active or false
    elseif a.rank ~= b.rank then
      return a.rank < b.rank
    elseif closeness(a) ~= closeness(b) then
      return closeness(a) > closeness(b)
    end
    return a.python < b.python
  end)
  return ret
end

function M.select(command)
  if vim.fn.executable("fd") == 0 then
    return vim.notify("VenvSelect needs `fd`", vim.log.levels.ERROR)
  end
  local buf = api.nvim_get_current_buf()
  local dir = vim.fs.dirname(api.nvim_buf_get_name(buf))
  local session, items
  local stop
  stop = M.search(buf, command, function(found, done)
    if session and session.closed then
      return stop and stop()
    end
    if #found == 0 then
      return done and vim.notify("No virtual environments found", vim.log.levels.WARN, { title = "VenvSelect" })
    end
    items = vim.tbl_map(function(venv)
      local current = active and venv.python == active.python
      local prefix = ("%s  %s  "):format(current and "✔" or " ", venv.icon)
      local text = ("%-15s  %s"):format(venv.source, venv.python)
      return {
        text = text,
        match_offset = #prefix,
        display = prefix .. text,
        highlights = current and { { 0, #"✔", "VenvSelectMarker" } } or {},
        data = venv,
      }
    end, arrange(found, dir))
    if session then
      return session:set_items(items)
    end
    vim.api.nvim_set_hl(0, "VenvSelectMarker", { link = "WeldAccent" })
    session = require("weld.picker.ui").open({
      title = "Virtual environments",
      mode = "static",
      preview = false,
      on_open = function(self)
        self:set_items(items)
      end,
      on_confirm = function(item)
        local venv = item.data
        if not api.nvim_buf_is_valid(buf) then
          return
        end
        M.activate(venv, buf)
        local root = project(buf)
        if root then
          local cache = read_cache()
          cache[root] = { value = venv.python, type = venv.type, source = venv.source }
          write_cache(cache)
        end
      end,
    })
  end)
end

function M.setup()
  local group = api.nvim_create_augroup("WeldVenv", { clear = true })
  local timer = assert(vim.uv.new_timer())
  api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = "python",
    callback = function(ev)
      vim.keymap.set("n", "<leader>cv", "<cmd>VenvSelect<cr>", { buffer = ev.buf, desc = "Select VirtualEnv" })
      restore(ev.buf)
    end,
  })
  api.nvim_create_autocmd({ "BufEnter", "BufWritePost" }, {
    group = group,
    callback = function(ev)
      restore(ev.buf)
    end,
  })
  api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(ev)
      if is_python(ev.buf) then
        -- Let the other servers of the buffer attach, so one pass covers them all.
        timer:start(300, 0, vim.schedule_wrap(function()
          restore(ev.buf)
        end))
      end
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(ev)
      uv_state[ev.buf] = nil
    end,
  })
  api.nvim_create_user_command("VenvSelect", function(args)
    M.select(args.args ~= "" and args.args or nil)
  end, { nargs = "*", desc = "Activate venv" })
end

return M
