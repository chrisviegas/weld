local M = {}
local api = vim.api
local pipelines = {
  go = { "goimports", "gofumpt" },
  python = { "ruff_fix", "ruff_format" },
  sh = { "shfmt" },
  bash = { "shfmt" },
  lua = { "stylua" },
  sql = { "sqlfluff" },
}
for _, ft in ipairs({
  "javascript",
  "typescript",
  "javascriptreact",
  "typescriptreact",
  "html",
  "css",
  "scss",
  "less",
  "json",
  "jsonc",
  "yaml",
  "markdown",
}) do
  pipelines[ft] = { "prettier" }
end

local extensions = {
  javascript = "js",
  typescript = "ts",
  javascriptreact = "jsx",
  typescriptreact = "tsx",
  markdown = "md",
  python = "py",
}

local function commands(buf, info)
  local ft = vim.bo[buf].filetype
  local file = api.nvim_buf_get_name(buf)
  if file == "" then
    file = "stdin." .. (extensions[ft] or ft)
  end
  local definitions = {
    ruff_fix = { "ruff", "check", "--fix", "--exit-zero", "--stdin-filename", file, "-" },
    ruff_format = { "ruff", "format", "--stdin-filename", file, "-" },
    prettier = { "prettier", "--stdin-filepath", file },
    shfmt = { "shfmt", "-filename", file, "-" },
    stylua = { "stylua", "--stdin-filepath", file, "-" },
    sqlfluff = { "sqlfluff", "format", "--dialect", "ansi", "-" },
  }
  local result = {}
  for _, name in ipairs(pipelines[ft] or {}) do
    local cmd = definitions[name] or { name }
    local available = vim.fn.executable(cmd[1]) == 1
    if available then
      table.insert(result, cmd)
    end
    if info then
      table.insert(info, name .. "  " .. (available and vim.fn.exepath(cmd[1]) or "missing"))
    end
  end
  return result
end

local function enabled(buf)
  local override = vim.b[buf].autoformat
  if override ~= nil then
    return override
  end
  return vim.g.autoformat ~= false
end

local function apply(buf, original, output)
  if original == output then
    return
  end
  local lines = vim.split(output:gsub("\n$", ""), "\n", { plain = true })
  if vim.deep_equal(lines, api.nvim_buf_get_lines(buf, 0, -1, false)) then
    return
  end
  local views = {}
  for _, win in ipairs(vim.fn.win_findbuf(buf)) do
    views[win] = api.nvim_win_call(win, vim.fn.winsaveview)
  end
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  for win, view in pairs(views) do
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
      api.nvim_win_call(win, function()
        vim.fn.winrestview(view)
      end)
    end
  end
end

function M.format(opts)
  opts = opts or {}
  local buf = opts.bufnr or opts.buf
  if not buf or buf == 0 then
    buf = api.nvim_get_current_buf()
  end
  if not api.nvim_buf_is_loaded(buf) or vim.bo[buf].buftype ~= "" or not vim.bo[buf].modifiable then
    return
  end

  local function supports(method)
    return #vim.lsp.get_clients({ bufnr = buf, method = "textDocument/" .. method }) > 0
  end
  local mode = api.nvim_get_mode().mode
  local visual = mode == "v" or mode == "V"
  local range = (opts.range or visual) and supports("rangeFormatting")
  if visual and not range then
    vim.cmd("normal! \27")
  end
  local pipeline = commands(buf)
  if opts.lsp or range or #pipeline == 0 then
    if range or supports("formatting") then
      vim.lsp.buf.format({ bufnr = buf, timeout_ms = 2500, range = range and opts.range or nil })
    end
    return
  end

  local tick = api.nvim_buf_get_changedtick(buf)
  local original = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n") .. "\n"
  local deadline = vim.uv.hrtime() + (opts.timeout_ms or 3000) * 1e6
  local function step(index, input)
    if not api.nvim_buf_is_loaded(buf) or api.nvim_buf_get_changedtick(buf) ~= tick or not vim.bo[buf].modifiable then
      return
    end
    local cmd = pipeline[index]
    if not cmd then
      return apply(buf, original, input)
    end
    local remaining = math.floor((deadline - vim.uv.hrtime()) / 1e6)
    if remaining <= 0 then
      return
    end
    local function finish(res)
      if res.code == 0 and res.signal == 0 and res.stdout then
        step(index + 1, res.stdout)
      else
        vim.notify(
          cmd[1] .. ": " .. (vim.trim(res.stderr or "") ~= "" and vim.trim(res.stderr) or "format failed or timed out"),
          vim.log.levels.WARN
        )
      end
    end
    local ok, job = pcall(
      vim.system,
      cmd,
      { stdin = input, text = true, timeout = remaining },
      opts.async and vim.schedule_wrap(finish) or nil
    )
    if not ok then
      return vim.notify(tostring(job), vim.log.levels.WARN)
    end
    if not opts.async then
      finish(job:wait(remaining))
    end
  end
  step(1, original)
end

function M.info()
  local buf = api.nvim_get_current_buf()
  local lines = {
    "Autoformat global: " .. tostring(vim.g.autoformat ~= false),
    "Buffer: "
      .. (vim.b[buf].autoformat == nil and "inherit" or tostring(vim.b[buf].autoformat))
      .. " (effective: "
      .. tostring(enabled(buf))
      .. ")",
    "",
    "Formatters",
  }
  if #commands(buf, lines) == 0 then
    table.insert(lines, "LSP fallback")
  end
  for _, client in ipairs(vim.lsp.get_clients({ bufnr = buf, method = "textDocument/formatting" })) do
    table.insert(lines, "LSP  " .. client.name)
  end
  vim.lsp.util.open_floating_preview(lines, "plaintext", { border = "rounded", title = " Weld Format " })
end

local function manual()
  M.format({ async = true })
end

function M.setup()
  local group = api.nvim_create_augroup("WeldFormat", { clear = true })
  api.nvim_create_autocmd("BufWritePre", {
    group = group,
    callback = function(ev)
      if enabled(ev.buf) then
        M.format({ bufnr = ev.buf, timeout_ms = 2500 })
      end
    end,
  })
  vim.keymap.set({ "n", "v" }, "<leader>cf", manual, { desc = "Format buffer or selection" })
  vim.keymap.set({ "n", "v" }, "<leader>cF", function()
    M.format({ lsp = true })
  end, { desc = "Format via LSP" })
  -- weld.lsp also installs buffer-local format mappings during attach.
  api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(ev)
      vim.schedule(function()
        if api.nvim_buf_is_loaded(ev.buf) then
          vim.keymap.set({ "n", "v" }, "<leader>cf", manual, { buffer = ev.buf, desc = "Format buffer or selection" })
        end
      end)
    end,
  })
  api.nvim_create_user_command("WeldFormat", manual, {})
  api.nvim_create_user_command("WeldFormatInfo", M.info, {})
end

return M
