-- Thin Lua adapter over the Rust `weld-core::lint` runner: processes and output parsing stay off the main loop.
local bridge = require("weld.bridge")

local M = {}
local api = vim.api

local linters_by_ft = {
  dockerfile = "hadolint",
  fish = "fish",
  go = "golangci-lint",
  markdown = "markdownlint-cli2",
  mysql = "sqlfluff",
  plsql = "sqlfluff",
  sql = "sqlfluff",
}

-- Linters fed with the buffer text. The others read the file from disk.
local stdin_args = {
  hadolint = { "-f", "json", "-" },
  ["markdownlint-cli2"] = { "-" },
  shellcheck = { "-f", "json1", "-" },
  sqlfluff = { "lint", "--format=json", "-" },
}

local jobs = {} ---@type table<integer, integer>
local golangci_flags ---@type string[]?

local function golangci_args(file, cb)
  local function run(cmd, on_exit)
    if not pcall(vim.system, cmd, { text = true }, vim.schedule_wrap(on_exit)) then
      on_exit({ stdout = "" })
    end
  end
  local function finish()
    run({ "go", "env", "GOMOD" }, function(res)
      local gomod = vim.trim(res.stdout or "")
      -- Outside a module golangci-lint only accepts single files.
      local standalone = gomod == "" or gomod == "/dev/null"
      local args = vim.list_extend({ "run", "--allow-parallel-runners" }, golangci_flags)
      cb(vim.list_extend(args, { standalone and file or vim.fs.dirname(file) }))
    end)
  end
  if golangci_flags then
    return finish()
  end
  run({ "golangci-lint", "version" }, function(res)
    local version = (res.stdout or ""):match("version v?([%d%.]+)") or ""
    if vim.startswith(version, "1.") then
      golangci_flags = { "--out-format", "json", "--print-issued-lines=false", "--print-linter-name=false" }
    else
      golangci_flags = { "--output.json.path=stdout" }
      -- Outputs a project's .golangci.yml may turn on
      for _, output in ipairs({ "text", "tab", "html", "checkstyle", "code-climate", "junit-xml", "teamcity", "sarif" }) do
        table.insert(golangci_flags, ("--output.%s.path="):format(output))
      end
      if not vim.startswith(version, "2.0.") then
        table.insert(golangci_flags, "--path-mode=abs")
      end
    end
    vim.list_extend(golangci_flags, { "--issues-exit-code=0", "--show-stats=false" })
    finish()
  end)
end

local function linter_for(buf)
  local ft = vim.bo[buf].filetype
  if linters_by_ft[ft] then
    return linters_by_ft[ft]
  end
  for _, part in ipairs(vim.split(ft, ".", { plain = true })) do
    if linters_by_ft[part] then
      return linters_by_ft[part]
    end
  end
end

local function run(buf, name)
  local file = api.nvim_buf_get_name(buf)
  local exe = vim.fn.exepath(name)
  if exe == "" then
    local hint = require("weld.health").install_hint(name)
    return vim.notify_once(("Linter `%s` not found (%s)"):format(name, hint), vim.log.levels.WARN)
  end
  if jobs[buf] then
    bridge.cancel(jobs[buf])
    jobs[buf] = nil
  end
  local cwd = vim.fn.getcwd()
  local function submit(args, content)
    local id
    id = bridge.submit_lint({
      linter = name,
      executable = exe,
      path = file,
      cwd = cwd,
      args = args,
      content = content,
    }, function(ev)
      if jobs[buf] ~= id then
        return
      end
      jobs[buf] = nil
      if not api.nvim_buf_is_loaded(buf) or ev.cancelled then
        return
      end
      if not ev.ok then
        return vim.notify_once(tostring(ev.error), vim.log.levels.WARN)
      end
      vim.diagnostic.set(api.nvim_create_namespace("weld_lint_" .. name), buf, ev.diagnostics)
    end)
    jobs[buf] = id
  end

  if stdin_args[name] then
    submit(stdin_args[name], table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n") .. "\n")
  elseif vim.fn.filereadable(file) == 0 then
    return
  elseif name == "fish" then
    submit({ "--no-execute", file })
  else
    golangci_args(file, submit)
  end
end

--- Lint `buf` now. bash-language-server runs shellcheck itself, so that one only runs from here, when it is missing.
function M.lint(buf)
  buf = buf and buf ~= 0 and buf or api.nvim_get_current_buf()
  local name = linter_for(buf)
  if not name and vim.list_contains({ "sh", "bash" }, vim.bo[buf].filetype) then
    name = #vim.lsp.get_clients({ bufnr = buf, name = "bashls" }) == 0 and "shellcheck" or nil
  end
  if name then
    run(buf, name)
  end
end

function M.info()
  local name = linter_for(0)
  local path = name and vim.fn.exepath(name)
  vim.notify(name and ("%s: %s"):format(name, path ~= "" and path or "missing") or "No linter for this filetype", vim.log.levels.INFO, {
    title = "weld lint",
  })
end

function M.setup()
  local timer = assert(vim.uv.new_timer())
  api.nvim_create_autocmd({ "BufWritePost", "BufReadPost", "InsertLeave" }, {
    group = api.nvim_create_augroup("WeldLint", { clear = true }),
    callback = function()
      timer:start(100, 0, vim.schedule_wrap(function()
        local buf = api.nvim_get_current_buf()
        local name = linter_for(buf)
        if name then
          run(buf, name)
        end
      end))
    end,
  })
  api.nvim_create_user_command("WeldLint", function()
    M.lint()
  end, { desc = "Lint the current buffer" })
  api.nvim_create_user_command("WeldLintInfo", M.info, { desc = "Show the linter of the current buffer" })
end

return M
