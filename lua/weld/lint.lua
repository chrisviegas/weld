-- Thin Lua adapter over the Rust `weld-core::lint` multi-threaded runner & native JSON parsers.
-- All subprocess execution and JSON diagnostic parsing run off the LuaJIT main loop via `eventfd`.
local bridge = require("weld.bridge")

local M = {}
local api = vim.api

local LINTERS = {
  go = "golangci-lint",
  dockerfile = "hadolint",
  sh = "shellcheck",
  bash = "shellcheck",
  sql = "sqlfluff",
  markdown = "markdownlint-cli2",
}

local STDIN_ARGS = {
  hadolint = { "-f", "json", "-" },
  shellcheck = { "-f", "json1", "-" },
  sqlfluff = { "lint", "--format", "json", "--dialect", "ansi", "-" },
}

local namespaces, states = {}, {}
for _, name in pairs(LINTERS) do
  namespaces[name] = api.nvim_create_namespace("weld_lint_" .. name)
end

local go_flags, waiting_go
local function with_go_flags(cb)
  if go_flags then
    return cb(go_flags)
  end
  if waiting_go then
    waiting_go[#waiting_go + 1] = cb
    return
  end
  waiting_go = { cb }
  local ok = pcall(
    vim.system,
    { "golangci-lint", "version" },
    { text = true, timeout = 3000 },
    vim.schedule_wrap(function(res)
      local cbs = waiting_go
      waiting_go = nil
      if res.code ~= 0 then
        return
      end
      go_flags = res.stdout:match("version%s+v?1%.") and { "--out-format", "json" }
        or { "--output.json.path", "stdout", "--output.text.path", "/dev/null", "--show-stats=false" }
      for _, fn in ipairs(cbs) do
        fn(go_flags)
      end
    end)
  )
  if not ok then
    waiting_go = nil
  end
end

local function cancel(state)
  state.generation = state.generation + 1
  if state.timer then
    if not state.timer:is_closing() then
      state.timer:stop()
      state.timer:close()
    end
    state.timer = nil
  end
  if state.job_id then
    pcall(bridge.cancel, state.job_id)
    state.job_id = nil
  end
end

local function request(buf, debounce)
  if not api.nvim_buf_is_loaded(buf) then
    return
  end
  local name = vim.bo[buf].buftype == "" and LINTERS[vim.bo[buf].filetype] or nil
  local state = states[buf] or { generation = 0 }
  cancel(state)
  if state.name and state.name ~= name then
    vim.diagnostic.reset(namespaces[state.name], buf)
  end
  if name == "shellcheck" and #vim.lsp.get_clients({ bufnr = buf, name = "bashls" }) > 0 then
    vim.diagnostic.reset(namespaces.shellcheck, buf)
    name = nil
  end
  if not name then
    states[buf] = nil
    return
  end
  states[buf], state.name = state, name

  local generation = state.generation
  local tick = api.nvim_buf_get_changedtick(buf)
  local file = api.nvim_buf_get_name(buf)

  local function is_current()
    return states[buf] == state
      and state.generation == generation
      and api.nvim_buf_is_loaded(buf)
      and api.nvim_buf_get_changedtick(buf) == tick
      and api.nvim_buf_get_name(buf) == file
      and LINTERS[vim.bo[buf].filetype] == name
  end

  local function dispatch(args, cwd, content)
    if not is_current() then
      return
    end
    local exe = vim.fn.exepath(name)
    if exe == "" then
      return vim.diagnostic.reset(namespaces[name], buf)
    end
    state.job_id = bridge.submit_lint({
      linter = name,
      executable = exe,
      path = file ~= "" and file or (cwd .. "/stdin"),
      cwd = cwd,
      args = args,
      content = content,
    }, function(ev)
      if not is_current() then
        return
      end
      state.job_id = nil
      if not ev.ok and ev.error and not ev.cancelled then
        vim.notify_once(name .. ": " .. tostring(ev.error), vim.log.levels.WARN)
      elseif ev.ok and not ev.cancelled and type(ev.diagnostics) == "table" then
        vim.diagnostic.set(namespaces[name], buf, ev.diagnostics)
      end
    end)
  end

  local function start()
    if not is_current() then
      return
    end
    state.timer = nil
    if vim.fn.executable(name) ~= 1 then
      return vim.diagnostic.reset(namespaces[name], buf)
    end

    local cwd = (file ~= "" and vim.fs.dirname(file)) or vim.uv.cwd() or vim.fn.getcwd()
    if STDIN_ARGS[name] then
      local content = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n") .. "\n"
      dispatch(STDIN_ARGS[name], cwd, content)
    elseif vim.bo[buf].modified or vim.fn.filereadable(file) ~= 1 then
      vim.diagnostic.reset(namespaces[name], buf)
    elseif name == "markdownlint-cli2" then
      dispatch({ file }, cwd, nil)
    else
      with_go_flags(function(flags)
        local args = vim.list_extend({ "run", "--allow-parallel-runners" }, flags)
        args[#args + 1] = "."
        dispatch(args, cwd, nil)
      end)
    end
  end

  if debounce then
    state.timer = vim.defer_fn(start, 250)
  else
    start()
  end
end

function M.lint(buf)
  if not buf or buf == 0 then
    buf = api.nvim_get_current_buf()
  end
  request(buf, false)
end

function M.info()
  local name = LINTERS[vim.bo.filetype]
  local status = name and (name .. "  " .. (vim.fn.executable(name) == 1 and vim.fn.exepath(name) or "missing"))
    or "None"
  vim.lsp.util.open_floating_preview(
    { "Linters (Rust worker pool)", status },
    "plaintext",
    { border = "rounded", title = " Weld Lint " }
  )
end

function M.setup()
  local group = api.nvim_create_augroup("WeldLint", { clear = true })
  api.nvim_create_autocmd({ "BufEnter", "BufWritePost", "InsertLeave", "FileType", "BufFilePost", "LspAttach", "LspDetach" }, {
    group = group,
    callback = function(ev)
      if ev.event == "LspDetach" then
        vim.schedule(function() request(ev.buf, true) end)
      else
        request(ev.buf, true)
      end
    end,
  })
  api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    group = group,
    callback = function(ev)
      local state = states[ev.buf]
      if state then
        cancel(state)
        states[ev.buf] = nil
        vim.diagnostic.reset(namespaces[state.name], ev.buf)
      end
    end,
  })
  api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = function()
      for _, state in pairs(states) do
        cancel(state)
      end
      states = {}
    end,
  })
  api.nvim_create_user_command("WeldLint", function()
    M.lint()
  end, {})
  api.nvim_create_user_command("WeldLintInfo", M.info, {})
end

return M
