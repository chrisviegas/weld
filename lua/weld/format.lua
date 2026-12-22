-- Derived from conform.nvim (MIT, Steven Arcangeli) and LazyVim (Apache-2.0, Folke Lemaitre)
local M = {}
local api = vim.api

M.formatters_by_ft = {
  lua = { "stylua" },
  fish = { "fish_indent" },
  sh = { "shfmt" },
  go = { "goimports", "gofumpt" },
  python = { "ruff_fix", "ruff_format" },
  markdown = { "prettier", "markdownlint-cli2", "markdown-toc" },
  ["markdown.mdx"] = { "prettier", "markdownlint-cli2", "markdown-toc" },
}
for _, ft in ipairs({ "sql", "mysql", "plsql" }) do
  M.formatters_by_ft[ft] = { "sqlfluff" }
end
for _, ft in ipairs({
  "css", "graphql", "handlebars", "html", "javascript", "javascriptreact", "json", "jsonc",
  "less", "scss", "typescript", "typescriptreact", "vue", "yaml",
}) do
  M.formatters_by_ft[ft] = { "prettier" }
end

local extensions = {
  graphql = "gql",
  javascript = "js",
  javascriptreact = "jsx",
  markdown = "md",
  python = "py",
  typescript = "ts",
  typescriptreact = "tsx",
}

local function root_file(markers)
  return function(ctx)
    return vim.fs.root(ctx.dirname, markers)
  end
end

local function offsets(ctx)
  local function offset(pos)
    return api.nvim_buf_get_offset(ctx.buf, pos[1] - 1) + pos[2]
  end
  return offset(ctx.range.start), offset(ctx.range["end"])
end

local python_root = root_file({ "pyproject.toml", "ruff.toml", ".ruff.toml" })

local prettier_configs = { "package.json" }
for _, ext in ipairs({ "", ".json", ".yml", ".yaml", ".json5", ".js", ".cjs", ".mjs", ".ts", ".cts", ".mts", ".toml" }) do
  table.insert(prettier_configs, ".prettierrc" .. ext)
end
for _, ext in ipairs({ "js", "cjs", "mjs", "ts", "cts", "mts" }) do
  table.insert(prettier_configs, "prettier.config." .. ext)
end

local has_parser = {} ---@type table<string, boolean>

---@class weld.format.Ctx
---@field buf integer
---@field ft string
---@field filename string
---@field dirname string
---@field shiftwidth integer
---@field expandtab boolean
---@field range? {start: integer[], end: integer[]} (1,0)-indexed

-- Formatters read stdin and write stdout unless `tmpfile` is set, in which case they edit ctx.filename.
M.formatters = {
  stylua = {
    args = function(ctx)
      return { "--search-parent-directories", "--respect-ignores", "--stdin-filepath", ctx.filename, "-" }
    end,
    range_args = function(ctx)
      local first, last = offsets(ctx)
      return {
        "--search-parent-directories", "--stdin-filepath", ctx.filename,
        "--range-start", tostring(first), "--range-end", tostring(last), "-",
      }
    end,
    cwd = root_file({ ".stylua.toml", "stylua.toml" }),
  },
  fish_indent = {},
  shfmt = {
    args = function(ctx)
      local args = { "-filename", ctx.filename }
      -- shfmt only reads .editorconfig when no style flag is given.
      if ctx.expandtab and not vim.fs.root(ctx.dirname, ".editorconfig") then
        vim.list_extend(args, { "-i", tostring(ctx.shiftwidth) })
      end
      return args
    end,
  },
  goimports = {
    args = function(ctx)
      return { "-srcdir", ctx.dirname }
    end,
  },
  gofumpt = {},
  ruff_fix = {
    command = "ruff",
    args = function(ctx)
      return { "check", "--fix", "--force-exclude", "--exit-zero", "--no-cache", "--stdin-filename", ctx.filename, "-" }
    end,
    cwd = python_root,
  },
  ruff_format = {
    command = "ruff",
    args = function(ctx)
      return { "format", "--force-exclude", "--stdin-filename", ctx.filename, "-" }
    end,
    range_args = function(ctx)
      local first, last = ctx.range.start, ctx.range["end"]
      local range = ("%d:%d-%d:%d"):format(first[1], first[2] + 1, last[1], last[2] + 1)
      return { "format", "--force-exclude", "--range", range, "--stdin-filename", ctx.filename, "-" }
    end,
    cwd = python_root,
  },
  sqlfluff = {
    args = function()
      return { "format", "--dialect=ansi", "-" }
    end,
    cwd = root_file({ ".sqlfluff", "pep8.ini", "pyproject.toml", "setup.cfg", "tox.ini" }),
  },
  prettier = {
    command = function(ctx)
      for _, dir in ipairs(vim.fs.find("node_modules", { upward = true, path = ctx.dirname, limit = math.huge })) do
        if vim.fn.executable(dir .. "/.bin/prettier") == 1 then
          return dir .. "/.bin/prettier"
        end
      end
      return "prettier"
    end,
    args = function(ctx)
      return { "--stdin-filepath", ctx.filename }
    end,
    range_args = function(ctx)
      local first, last = offsets(ctx)
      return { "--stdin-filepath", ctx.filename, "--range-start=" .. first, "--range-end=" .. last }
    end,
    cwd = function(ctx)
      return vim.fs.root(ctx.dirname, function(name, path)
        if name ~= "package.json" then
          return vim.list_contains(prettier_configs, name)
        end
        local ok, package = pcall(function()
          return vim.json.decode(table.concat(vim.fn.readfile(path .. "/" .. name), "\n"))
        end)
        return ok and type(package) == "table" and package.prettier ~= nil
      end)
    end,
    condition = function(ctx)
      if vim.list_contains(M.formatters_by_ft[ctx.ft] or {}, "prettier") then
        return true
      end
      if has_parser[ctx.filename] == nil then
        local ok, info = pcall(function()
          return vim.json.decode(vim.system({ "prettier", "--file-info", ctx.filename }):wait().stdout)
        end)
        has_parser[ctx.filename] = ok and type(info.inferredParser) == "string"
      end
      return has_parser[ctx.filename]
    end,
  },
  ["markdownlint-cli2"] = {
    tmpfile = true,
    -- 1: fixed what it could, some findings remain
    exit_codes = { 0, 1 },
    args = function(ctx)
      return { "--fix", ctx.filename }
    end,
    condition = function(ctx)
      return vim.iter(vim.diagnostic.get(ctx.buf)):any(function(d)
        return d.source == "markdownlint"
      end)
    end,
  },
  ["markdown-toc"] = {
    tmpfile = true,
    args = function(ctx)
      return { "--indent=" .. (ctx.expandtab and (" "):rep(ctx.shiftwidth) or "\t"), "-i", ctx.filename }
    end,
    condition = function(ctx)
      return vim.iter(api.nvim_buf_get_lines(ctx.buf, 0, -1, false)):any(function(line)
        return line:find("<!%-%- toc %-%->") ~= nil
      end)
    end,
  },
  injected = {
    range_args = true,
    condition = function(ctx)
      return (pcall(vim.treesitter.get_string_parser, "", vim.treesitter.language.get_lang(ctx.ft)))
    end,
    format = function(...)
      return require("weld.format.injected").format(...)
    end,
  },
}

---@return weld.format.Ctx
local function context(buf, range)
  local bo = vim.bo[buf]
  local file = bo.buftype == "" and api.nvim_buf_get_name(buf) or ""
  local dirname = file ~= "" and vim.fs.dirname(file) or vim.fn.getcwd()
  if file == "" then
    file = dirname .. "/unnamed_temp" .. (bo.filetype ~= "" and "." .. (extensions[bo.filetype] or bo.filetype) or "")
  end
  return {
    buf = buf,
    ft = bo.filetype,
    filename = file,
    dirname = dirname,
    shiftwidth = bo.shiftwidth > 0 and bo.shiftwidth or bo.tabstop,
    expandtab = bo.expandtab,
    eol = bo.eol,
    range = range,
  }
end

local function command(name, ctx)
  local cmd = M.formatters[name].command or name
  return type(cmd) == "function" and cmd(ctx) or cmd
end

---@return string? reason the formatter cannot run for `ctx`
local function unavailable(name, ctx)
  local def = M.formatters[name]
  if not def.format and vim.fn.executable(command(name, ctx)) == 0 then
    return ("Command '%s' not found"):format(command(name, ctx))
  end
  if def.condition and not def.condition(ctx) then
    return "Condition failed"
  end
end

-- Formatters configured for a filetype: the whole name first, then its dotted parts, most specific first.
local function configured(ft)
  local parts = vim.split(ft, ".", { plain = true })
  for _, name in ipairs(vim.list_extend({ ft }, vim.iter(parts):rev():totable())) do
    if M.formatters_by_ft[name] then
      return M.formatters_by_ft[name]
    end
  end
  return {}
end

local function available(names, ctx)
  return vim.tbl_filter(function(name)
    return not unavailable(name, ctx)
  end, names)
end

local errored = {} ---@type table<string, boolean>
local last_error ---@type string?

-- Chain `names` over `lines`. `job` holds what the caller needs when it stops waiting: the last good
-- output (`lines`), the running processes and the temp files.
local function run(names, ctx, lines, job, done)
  local err
  job.lines, job.native_range = lines, true
  local function step(i)
    local name = names[i]
    if not name then
      return done(err, job.lines)
    end
    local def = M.formatters[name]
    job.current = name
    job.native_range = job.native_range and def.range_args ~= nil
    local function finish(message, output)
      if job.cancelled then
        return
      end
      if message then
        err = { message = ("Formatter '%s' error: %s"):format(name, message), repeated = errored[name] }
      end
      errored[name] = message ~= nil
      job.lines = output or job.lines
      step(i + 1)
    end
    if def.format then
      return def.format(ctx, job.lines, job, finish)
    end

    local input = table.concat(job.lines, "\n") .. (ctx.eol and "\n" or "")
    local fctx = ctx
    if def.tmpfile then
      local tmp = (".conform.%d.%s"):format(math.random(1000000, 9999999), vim.fs.basename(ctx.filename))
      fctx = vim.tbl_extend("force", ctx, { filename = ctx.dirname .. "/" .. tmp })
      local fd, open_err = vim.uv.fs_open(fctx.filename, "wx", tonumber("600", 8))
      if not fd then
        return finish(open_err)
      end
      table.insert(job.tmpfiles, fctx.filename)
      vim.uv.fs_write(fd, input)
      vim.uv.fs_close(fd)
    end
    local args = ctx.range and def.range_args or def.args
    local cmd = vim.list_extend({ command(name, ctx) }, args and args(fctx) or {})
    local ok, proc = pcall(vim.system, cmd, {
      cwd = def.cwd and def.cwd(ctx) or nil,
      stdin = not def.tmpfile and input or nil,
      text = true,
    }, vim.schedule_wrap(function(res)
      if job.cancelled then
        return
      end
      if not vim.list_contains(def.exit_codes or { 0 }, res.code) or res.signal ~= 0 then
        local text = vim.trim(res.stderr or "")
        text = text ~= "" and text or vim.trim(res.stdout or "")
        return finish(text ~= "" and text or "unknown error")
      end
      local text = res.stdout or ""
      if def.tmpfile then
        local file = io.open(fctx.filename, "rb")
        if not file then
          return finish("temporary file disappeared")
        end
        text = file:read("*a")
        file:close()
      end
      local output = vim.split(text, "\r?\n")
      if ctx.eol and #output > 1 and output[#output] == "" then
        table.remove(output)
      end
      finish(nil, output)
    end))
    if not ok then
      return finish(proc)
    end
    table.insert(job.procs, proc)
  end
  step(1)
end
M.run, M.available = run, available

local function common_len(a, b, from_end)
  local max = math.min(#a, #b)
  for i = 1, max do
    local pos = from_end and -i or i
    if a:byte(pos) ~= b:byte(pos) then
      return i - 1
    end
  end
  return max
end

-- Apply `new` as minimal text edits so cursor, marks and extmarks outside the changes survive. With
-- `range`, only the hunks touching it are applied.
local function apply(buf, old, new, range)
  local old_text, new_text = table.concat(old, "\n") .. "\n", table.concat(new, "\n") .. "\n"
  -- Some formatters print nothing for excluded files.
  if not new_text:find("%S") and old_text:find("%S") then
    return
  end
  local eol = ({ dos = "\r\n", mac = "\r" })[vim.bo[buf].fileformat] or "\n"
  local last = range and range["end"][1]
  local edits = {}
  local hunks = vim.text.diff(old_text, new_text, { result_type = "indices", algorithm = "histogram" })
  for _, hunk in ipairs(hunks --[[@as integer[][] ]]) do
    local first, removed, new_first, added = unpack(hunk)
    local insert = removed == 0
    local stop = insert and first + 1 or first + removed - (added > 0 and 1 or 0)
    if not range or (first <= last and range.start[1] <= stop) then
      local text = vim.list_slice(new, new_first, new_first + added - 1)
      local from, to = { first - 1, 0 }, { stop - 1, 0 }
      if insert and first < #old then
        from, to = { first, 0 }, { first, 0 }
        table.insert(text, "")
      elseif insert then
        -- Past the end: anchor to the last line, apply_text_edits strips a trailing empty line otherwise.
        from = { #old - 1, #old[#old] }
        to = from
        table.insert(text, 1, "")
      elseif added > 0 then
        local prefix = common_len(old[first], text[1])
        local old_last = old[stop]
        from[2] = prefix
        text[1] = text[1]:sub(prefix + 1)
        local suffix = common_len(old_last, text[#text], true)
        if first == stop then
          suffix = math.min(suffix, #old_last - prefix)
        end
        to[2] = #old_last - suffix
        text[#text] = text[#text]:sub(1, #text[#text] - suffix)
      end
      table.insert(edits, {
        newText = table.concat(text, eol),
        range = {
          start = { line = from[1], character = from[2] },
          ["end"] = { line = to[1], character = to[2] },
        },
      })
      -- A change is often a delete hunk next to an insert hunk: once one is in, take the other too.
      last = last and math.max(last, stop + 1)
    end
  end
  vim.lsp.util.apply_text_edits(edits, buf, "utf-8")
end

local function lsp_format(buf, clients, range, timeout)
  local util = vim.lsp.util
  for _, client in ipairs(clients) do
    local params = api.nvim_buf_call(buf, util.make_formatting_params)
    if range then
      params.range = util.make_given_range_params(range.start, range["end"], buf, client.offset_encoding).range
    end
    local method = range and "textDocument/rangeFormatting" or "textDocument/formatting"
    local tick = api.nvim_buf_get_changedtick(buf)
    local res, err = client:request_sync(method, params, timeout, buf)
    err = err or res and res.err and res.err.message
    if err then
      return vim.notify(("[LSP][%s] %s"):format(client.name, err), vim.log.levels.WARN)
    end
    local edits = res and res.result
    if edits and #edits > 0 and tick == api.nvim_buf_get_changedtick(buf) then
      local first = edits[1].range
      local whole = #edits == 1 and first.start.line == 0 and first.start.character == 0
      if whole and first["end"].line >= api.nvim_buf_line_count(buf) and first["end"].character == 0 then
        local new = vim.split(edits[1].newText, "\r?\n")
        if #new > 1 and new[#new] == "" then
          table.remove(new)
        end
        apply(buf, api.nvim_buf_get_lines(buf, 0, -1, false), new)
      else
        util.apply_text_edits(edits, buf, client.offset_encoding)
      end
    end
  end
end

local function selection(buf)
  local mode = api.nvim_get_mode().mode
  if buf ~= api.nvim_get_current_buf() or (mode ~= "v" and mode ~= "V") then
    return
  end
  local first, last = vim.fn.getpos("v"), vim.fn.getpos(".")
  if first[2] > last[2] or (first[2] == last[2] and first[3] > last[3]) then
    first, last = last, first
  end
  if mode == "V" then
    first[3], last[3] = 1, #vim.fn.getline(last[2])
  end
  return { start = { first[2], first[3] - 1 }, ["end"] = { last[2], math.max(last[3] - 1, 0) } }
end

local reported = {} ---@type table<string, boolean>

--- Format synchronously with the buffer's formatters, or with its language servers when it has none.
---@param opts {bufnr?: integer, formatters?: string[], range?: table, name?: string, timeout_ms?: integer}
---@return boolean ran whether anything could format the buffer
function M.apply_formatters(opts)
  local buf = opts.bufnr and opts.bufnr ~= 0 and opts.bufnr or api.nvim_get_current_buf()
  local timeout = opts.timeout_ms or 3000
  local range = opts.range or selection(buf)
  local ctx = context(buf, range)
  local wanted = opts.formatters or configured(ctx.ft)
  local names = available(wanted, ctx)
  if #names == 0 then
    local clients = vim.lsp.get_clients({
      bufnr = buf,
      name = opts.name,
      method = range and "textDocument/rangeFormatting" or "textDocument/formatting",
    })
    if #clients > 0 then
      lsp_format(buf, clients, range, timeout)
    elseif #wanted > 0 and not reported[ctx.ft] then
      reported[ctx.ft] = true
      vim.notify(("Formatters unavailable for %s file"):format(ctx.ft), vim.log.levels.WARN)
    end
    return #clients > 0
  end

  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local tick = api.nvim_buf_get_changedtick(buf)
  local job = { procs = {}, tmpfiles = {} }
  local finished, err = false, nil
  run(names, ctx, lines, job, function(e)
    finished, err = true, e
  end)
  local _, reason = vim.wait(timeout, function()
    return finished
  end, 5)
  if not finished then
    job.cancelled = true
    for _, proc in ipairs(job.procs) do
      proc:kill("sigterm")
    end
    local what = reason == -1 and "timeout" or "was interrupted"
    vim.notify(("Formatter '%s' %s"):format(job.current, what), vim.log.levels.WARN)
  end
  vim.iter(job.tmpfiles):each(os.remove)
  if err then
    last_error = err.message
    if not err.repeated then
      vim.notify("Formatter failed. See :ConformInfo for details", vim.log.levels.ERROR)
    end
  end
  if api.nvim_buf_is_valid(buf) and tick == api.nvim_buf_get_changedtick(buf) then
    apply(buf, lines, job.lines, not job.native_range and range or nil)
  end
  return true
end

function M.formatexpr()
  -- Also called while typing past 'textwidth': let the internal formatter wrap.
  if vim.list_contains({ "i", "R", "ic", "ix" }, vim.fn.mode()) then
    return 1
  end
  local first, count = vim.v.lnum, vim.v.count
  local last = first + count - 1
  local range = count ~= vim.fn.line("$") and { start = { first, 0 }, ["end"] = { last, #vim.fn.getline(last) } } or nil
  M.apply_formatters({ range = range })
  return 0
end

local function lsp_sources(name)
  return function(buf)
    return vim.iter(vim.lsp.get_clients({ bufnr = buf, name = name })):filter(function(client)
      return client:supports_method("textDocument/formatting") or client:supports_method("textDocument/rangeFormatting")
    end):map(function(client)
      return client.name
    end):totable()
  end
end

-- By priority. Only the first `primary` one with sources runs.
local registry = {
  { name = "eslint: lsp", client = "eslint", sources = lsp_sources("eslint") },
  {
    name = "conform.nvim",
    primary = true,
    sources = function(buf)
      local ctx = context(buf)
      return available(configured(ctx.ft), ctx)
    end,
  },
  { name = "LSP", primary = true, sources = lsp_sources() },
}

local function resolve(buf)
  local have_primary = false
  return vim.tbl_map(function(entry)
    local sources = entry.sources(buf)
    local active = #sources > 0 and not (entry.primary and have_primary)
    have_primary = have_primary or (active and entry.primary) or false
    return { name = entry.name, client = entry.client, sources = sources, active = active }
  end, registry)
end

--- Whether `buf` is formatted on save.
function M.enabled(buf)
  local override = vim.b[buf or 0].autoformat
  if override ~= nil then
    return override
  end
  return vim.g.autoformat ~= false
end

--- Turn format on save on or off, for the current buffer when `buf` is true, globally otherwise.
---@param state? boolean
---@param buf? boolean
function M.enable(state, buf)
  if buf then
    vim.b.autoformat = state ~= false
  else
    vim.g.autoformat = state ~= false
    vim.b.autoformat = nil
  end
  M.info()
end

---@param opts? {force?: boolean, buf?: integer}
function M.format(opts)
  opts = opts or {}
  local buf = opts.buf or api.nvim_get_current_buf()
  if not (opts.force or M.enabled(buf)) then
    return
  end
  local done = false
  for _, entry in ipairs(resolve(buf)) do
    if entry.active then
      done = true
      local ok, err = pcall(M.apply_formatters, { bufnr = buf, name = entry.client })
      if not ok then
        vim.notify(("Formatter `%s` failed\n%s"):format(entry.name, err), vim.log.levels.ERROR)
      end
    end
  end
  if not done and opts.force then
    vim.notify("No formatter available", vim.log.levels.WARN)
  end
end

function M.info()
  local buf = api.nvim_get_current_buf()
  local global, override, enabled = vim.g.autoformat ~= false, vim.b.autoformat, M.enabled(buf)
  local lines = {
    "# Status",
    ("- [%s] global **%s**"):format(global and "x" or " ", global and "enabled" or "disabled"),
    ("- [%s] buffer **%s**"):format(
      enabled and "x" or " ",
      override == nil and "inherit" or override and "enabled" or "disabled"
    ),
  }
  for _, entry in ipairs(resolve(buf)) do
    if #entry.sources > 0 then
      table.insert(lines, "\n# " .. entry.name .. (entry.active and " ***(active)***" or ""))
      for _, source in ipairs(entry.sources) do
        table.insert(lines, ("- [%s] **%s**"):format(entry.active and "x" or " ", source))
      end
    end
  end
  if #lines == 3 then
    table.insert(lines, "\n***No formatters available for this buffer.***")
  end
  vim.notify(table.concat(lines, "\n"), enabled and vim.log.levels.INFO or vim.log.levels.WARN, {
    title = "LazyFormat (" .. (enabled and "enabled" or "disabled") .. ")",
  })
end

-- Every formatter with its state for this buffer, and the last error in full.
local function details()
  local ctx = context(api.nvim_get_current_buf())
  local lines, seen = { "Formatters for this buffer:" }, {}
  local function add(name)
    seen[name] = true
    local reason = unavailable(name, ctx)
    local path = M.formatters[name].format and "" or " " .. vim.fn.exepath(command(name, ctx))
    table.insert(lines, reason and ("%s unavailable: %s"):format(name, reason) or name .. " ready" .. path)
  end
  local clients = lsp_sources()(ctx.buf)
  if #clients > 0 then
    table.insert(lines, "LSP: " .. table.concat(clients, ", "))
  end
  vim.iter(configured(ctx.ft)):each(add)
  if #lines == 1 then
    table.insert(lines, "<none>")
  end
  vim.list_extend(lines, { "", "Other formatters:" })
  for name in vim.spairs(M.formatters) do
    if not seen[name] then
      add(name)
    end
  end
  if last_error then
    vim.list_extend(lines, { "", "Last error:" })
    vim.list_extend(lines, vim.split(last_error, "\n"))
  end
  vim.lsp.util.open_floating_preview(lines, "conform-info", {
    border = "rounded",
    title = " Formatters ",
    focus_id = "weld-conform-info",
    max_width = vim.o.columns - 6,
    max_height = vim.o.lines - 6,
  })
end

function M.setup()
  api.nvim_create_autocmd("BufWritePre", {
    group = api.nvim_create_augroup("WeldFormat", { clear = true }),
    callback = function(ev)
      M.format({ buf = ev.buf })
    end,
  })
  vim.o.formatexpr = "v:lua.require'weld.format'.formatexpr()"

  local function force()
    M.format({ force = true })
  end
  vim.keymap.set({ "n", "x" }, "<leader>cf", force, { desc = "Format" })
  vim.keymap.set({ "n", "x" }, "<leader>cF", function()
    M.apply_formatters({ formatters = { "injected" } })
  end, { desc = "Format Injected Langs" })
  for _, prefix in ipairs({ "Lazy", "Weld" }) do
    api.nvim_create_user_command(prefix .. "Format", force, { desc = "Format selection or buffer" })
    api.nvim_create_user_command(prefix .. "FormatInfo", M.info, {
      desc = "Show info about the formatters for the current buffer",
    })
  end
  api.nvim_create_user_command("ConformInfo", details, { desc = "Show information about formatters" })
end

return M
