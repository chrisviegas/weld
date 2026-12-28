-- Derived from nvim-treesitter (Apache-2.0): download, compile and install parsers with curl, tar and the tree-sitter CLI
local M = {}
local uv, fs = vim.uv, vim.fs

local MAX_JOBS = 100
local TIERS = { "stable", "unstable", "unmaintained", "unsupported" }

-- weld's own parsers first, then the ones LazyVim left behind (read only): each has queries that only fit its own
-- revisions, so replacing a parser there would break the other.
M.dir = fs.joinpath(vim.fn.stdpath("data"), "weld", "treesitter")
M.shared = fs.joinpath(vim.fn.stdpath("data"), "site")

local messages = {}
local levels = { trace = "DiagnosticHint", info = "MoreMsg", warn = "WarningMsg", error = "ErrorMsg" }

local function log(level, ctx, msg, ...)
  msg = select("#", ...) > 0 and msg:format(...) or msg
  messages[#messages + 1] = { level, ctx, msg }
  if level ~= "trace" then
    local prefix = ctx and ("[treesitter/%s]"):format(ctx) or "[treesitter]"
    local sev = level == "info" and "" or (level == "warn" and " warning" or " error")
    vim.api.nvim_echo({ { prefix .. sev .. ": " .. msg, levels[level] } }, true, {})
  end
end

function M.show_log()
  for _, l in ipairs(messages) do
    local level, ctx, msg = l[1], l[2], l[3]
    vim.api.nvim_echo({ { ctx and ("%s(%s): %s"):format(level, ctx, msg) or ("%s: %s"):format(level, msg), levels[level] } }, false, {})
  end
end

local function parsers()
  return require("weld.treesitter.parsers")
end

local function path(kind, name)
  local dir = fs.joinpath(M.dir, kind)
  vim.fn.mkdir(dir, "p")
  return name and fs.joinpath(dir, name) or dir
end

function M.installed()
  local ret = {}
  for _, dir in ipairs({ M.dir, M.shared }) do
    for name in fs.dir(fs.joinpath(dir, "parser")) do
      ret[vim.fn.fnamemodify(name, ":r")] = true
    end
  end
  return ret
end

-- The installed parser of the revision our queries were written for
---@return string?
function M.current(lang)
  local info = parsers()[lang]
  for _, dir in ipairs(info and info.revision and { M.dir, M.shared } or {}) do
    local file = fs.joinpath(dir, "parser", lang .. ".so")
    local f = uv.fs_stat(file) and io.open(fs.joinpath(dir, "parser-info", lang .. ".revision"))
    local revision = f and f:read("*l")
    if f then
      f:close()
    end
    if revision == info.revision then
      return file
    end
  end
end

-- The languages whose parser is absent or of another revision; some only have queries, which weld brings itself
---@param langs string[]
function M.outdated(langs)
  return vim.tbl_filter(function(lang)
    return parsers()[lang] ~= nil and parsers()[lang].url ~= nil and not M.current(lang)
  end, langs)
end

function M.available()
  local ret = vim.tbl_keys(parsers())
  table.sort(ret)
  return ret
end

-- Expand "all" and the tier names, drop unknown languages, add dependencies
local function normalize(langs, only_installed, no_deps)
  local installed, seen, ret = M.installed(), {}, {}
  local function add(lang, explicit)
    local info = parsers()[lang]
    if not info then
      log("warn", nil, "skipping unsupported language: " .. lang)
    elseif not seen[lang] and (not only_installed or installed[lang] or not explicit) and (info.tier ~= 4 or no_deps) then
      seen[lang] = true
      ret[#ret + 1] = lang
      for _, dep in ipairs(no_deps and {} or info.requires or {}) do
        add(dep, false)
      end
    end
  end
  for _, lang in ipairs(langs) do
    local tier = vim.fn.index(TIERS, lang) + 1
    if lang == "all" or tier > 0 then
      for _, l in ipairs(M.available()) do
        if tier == 0 or parsers()[l].tier == tier then
          add(l, true)
        end
      end
    else
      add(lang, true)
    end
  end
  return ret
end

-- Must run inside a coroutine; resumes on the main loop
local function system(ctx, cmd, opts)
  log("trace", ctx, "running job: (cwd=%s) %s", opts and opts.cwd or uv.cwd(), table.concat(cmd, " "))
  local co = coroutine.running()
  local ok, err = pcall(vim.system, cmd, opts or {}, vim.schedule_wrap(function(r)
    coroutine.resume(co, r)
  end))
  if not ok then
    return { code = 125, stderr = err }
  end
  local r = coroutine.yield()
  for _, stream in ipairs({ "stdout", "stderr" }) do
    if (r[stream] or "") ~= "" then
      log("trace", ctx, "%s -> %s", stream, r[stream])
    end
  end
  return r
end

-- Returns an error message or nil
local function install_lang(ctx, lang, generate)
  local info = parsers()[lang]
  if info.url then
    local cache = vim.fn.stdpath("cache")
    local name = "tree-sitter-" .. lang
    local project, tmp = fs.joinpath(cache, name), fs.joinpath(cache, name .. "-tmp")
    local tarball = project .. ".tar.gz"
    local function cleanup()
      vim.fn.delete(project, "rf")
      vim.fn.delete(tmp, "rf")
      vim.fn.delete(tarball)
    end
    cleanup()

    local function build()
      log("info", ctx, "Downloading %s...", name)
      local url = info.url:gsub("%.git$", "")
      local r = system(ctx, {
        "curl", "--silent", "--fail", "--show-error", "--retry", "7", "-L",
        ("%s/archive/%s.tar.gz"):format(url, info.revision), "--output", tarball,
      })
      if r.code > 0 then
        return "Error during download: " .. r.stderr
      end
      vim.fn.mkdir(tmp, "p")
      r = system(ctx, { "tar", "-xzf", name .. ".tar.gz", "-C", name .. "-tmp" }, { cwd = cache })
      if r.code > 0 then
        return "Error during tarball extraction: " .. r.stderr
      end
      local rev = info.revision:find("^v%d") and info.revision:sub(2) or info.revision
      local ok, err = uv.fs_rename(fs.joinpath(tmp, url:match("[^/]-$") .. "-" .. rev), project)
      if not ok then
        return "Could not rename temp: " .. err
      end

      local cwd = info.location and fs.joinpath(project, info.location) or project
      if info.generate or generate then
        log("info", ctx, "Generating parser.c from grammar.json...")
        r = system(ctx, {
          "tree-sitter", "generate", "--abi", tostring(vim.treesitter.language_version), "src/grammar.json",
        }, { cwd = cwd, env = { TREE_SITTER_JS_RUNTIME = "native" } })
        if r.code > 0 then
          return 'Error during "tree-sitter generate": ' .. r.stderr
        end
      end

      log("info", ctx, "Compiling parser")
      r = system(ctx, { "tree-sitter", "build", "-o", "parser.so" }, { cwd = cwd })
      if r.code > 0 then
        return 'Error during "tree-sitter build": ' .. r.stderr
      end

      log("info", ctx, "Installing parser")
      -- A running nvim may have the old parser mapped: write next to it and swap atomically
      local target = path("parser", lang .. ".so")
      local new = target .. uv.hrtime()
      ok, err = uv.fs_copyfile(fs.joinpath(cwd, "parser.so"), new)
      if ok then
        ok, err = uv.fs_rename(new, target)
      end
      if not ok then
        uv.fs_unlink(new)
        return "Error during parser installation: " .. err
      end
      vim.fn.writefile({ info.revision }, path("parser-info", lang .. ".revision"), "b")
    end

    local err = build()
    cleanup()
    if err then
      return err
    end
  end

  log("info", ctx, "Language installed")
end

local installing = {}

---@param langs string[]
---@param opts? {force?: boolean, generate?: boolean}
function M.install(langs, opts)
  opts = opts or {}
  local missing = {}
  for _, tool in ipairs({ "tree-sitter", "curl", "tar", vim.env.CC or "cc" }) do
    if vim.fn.executable(tool) == 0 then
      missing[#missing + 1] = tool
    end
  end
  if #missing > 0 then
    return vim.notify("Cannot install parsers, missing: " .. table.concat(missing, ", "), vim.log.levels.ERROR, { title = "weld treesitter" })
  end

  local queue = {}
  langs = normalize(langs)
  for _, lang in ipairs(langs) do
    if parsers()[lang].url and (opts.force or not M.current(lang)) and not installing[lang] then
      queue[#queue + 1] = lang
      installing[lang] = true
    end
  end
  local total, done, left = #queue, 0, #queue
  if total == 0 then
    return #langs > 1 and log("info", nil, "All parsers are already installed")
  end

  local function next_job()
    local lang = table.remove(queue, 1)
    if not lang then
      return
    end
    coroutine.wrap(function()
      local ctx = "install/" .. lang
      local ok, err = xpcall(install_lang, debug.traceback, ctx, lang, opts.generate)
      installing[lang] = nil
      if ok and not err then
        done = done + 1
      else
        log("error", ctx, "%s", err)
      end
      left = left - 1
      if left == 0 then
        require("weld.treesitter").refresh()
        if done > 0 then
          require("weld.treesitter").reload()
        end
        if #langs > 1 then
          log("info", nil, "Installed %d/%d languages", done, total)
        end
      end
      next_job()
    end)()
  end
  for _ = 1, math.min(MAX_JOBS, total) do
    next_job()
  end
end

function M.update(langs)
  langs = M.outdated(normalize(#langs > 0 and langs or { "all" }, true))
  if #langs == 0 then
    return log("info", nil, "All parsers are up-to-date")
  end
  M.install(langs, { force = true })
end

function M.uninstall(langs)
  local installed, done, total = M.installed(), 0, 0
  for _, lang in ipairs(normalize(langs, false, true)) do
    if not installed[lang] then
      if not vim.tbl_contains(langs, "all") then
        log("warn", nil, "Parser for " .. lang .. " is not managed by weld")
      end
    else
      total = total + 1
      local failed
      -- The shared one too, or it would take over; LazyVim only installs it again if its queries are gone as well
      local shared = { fs.joinpath(M.shared, "parser", lang .. ".so"), fs.joinpath(M.shared, "queries", lang) }
      for _, file in ipairs({ path("parser", lang .. ".so"), unpack(shared) }) do
        local stat = uv.fs_lstat(file)
        if stat and vim.fn.delete(file, stat.type == "directory" and "rf" or "") ~= 0 then
          failed = file
        end
      end
      if failed then
        log("error", "uninstall/" .. lang, "Could not delete %s", failed)
      else
        done = done + 1
        log("info", "uninstall/" .. lang, "Language uninstalled")
      end
    end
  end
  require("weld.treesitter").refresh()
  if total > 1 then
    log("info", nil, "Uninstalled %d/%d languages", done, total)
  end
end

return M
