-- LazyVim's treesitter setup: highlight/indent/folds per filetype, textobject moves, parser installation, bigfile.
local M = {}
local api, ts = vim.api, vim.treesitter

-- LazyVim's ensure_installed plus the enabled lang extras
local ENSURE_INSTALLED = {
  "bash", "c", "diff", "html", "javascript", "jsdoc", "json", "lua", "luadoc", "luap", "markdown", "markdown_inline",
  "printf", "python", "query", "regex", "toml", "tsx", "typescript", "vim", "vimdoc", "xml", "yaml",
  "dockerfile", "git_config", "gitcommit", "git_rebase", "gitignore", "gitattributes", "go", "gomod", "gowork", "gosum",
  "json5", "ninja", "rst", "sql", "css", "scss",
}

-- Derived from nvim-treesitter (Apache-2.0): plugin/filetypes.lua
local FILETYPES = {
  angular = { "htmlangular" }, bash = { "sh", "kitty" }, bibtex = { "bib" }, c_sharp = { "cs", "csharp" },
  commonlisp = { "lisp" }, cooklang = { "cook" }, devicetree = { "dts" }, diff = { "gitdiff" }, eex = { "eelixir" },
  elixir = { "ex" }, embedded_template = { "eruby" }, erlang = { "erl" }, facility = { "fsd" }, faust = { "dsp" },
  gdshader = { "gdshaderinc" }, git_config = { "gitconfig" }, git_rebase = { "gitrebase" },
  glimmer = { "handlebars", "html.handlebars" }, godot_resource = { "gdresource" }, haskell = { "hs" },
  haskell_persistent = { "haskellpersistent" }, idris = { "idris2" }, ini = { "confini", "dosini" },
  janet_simple = { "janet" }, javascript = { "javascriptreact", "ecma", "ecmascript", "jsx", "js" }, json = { "jsonc" },
  glimmer_javascript = { "javascript.glimmer" }, latex = { "tex" }, linkerscript = { "ld" }, m68k = { "asm68k" },
  make = { "automake" }, markdown = { "pandoc" }, muttrc = { "neomuttrc" }, ocaml_interface = { "ocamlinterface" },
  perl = { "pl" }, poe_filter = { "poefilter" }, powershell = { "ps1" }, properties = { "jproperties" },
  python = { "py", "gyp" }, qmljs = { "qml" }, runescript = { "clientscript" }, scala = { "sbt" },
  slang = { "shaderslang" }, sqp = { "mysqp" }, ssh_config = { "sshconfig" }, starlark = { "bzl" },
  surface = { "sface" }, systemverilog = { "verilog" }, t32 = { "trace32" }, tcl = { "expect" },
  terraform = { "terraform-vars" }, textproto = { "pbtxt" }, tlaplus = { "tla" },
  tsx = { "typescriptreact", "typescript.tsx" }, typescript = { "ts" }, glimmer_typescript = { "typescript.glimmer" },
  typst = { "typ" }, udev = { "udevrules" }, uxntal = { "tal", "uxn" }, v = { "vlang" }, vhs = { "tape" },
  xml = { "xsd", "xslt", "svg" }, xresources = { "xdefaults" },
}

local installed, queries, files = nil, {}, {}

-- Forget which parsers and queries exist, e.g. after an installation
function M.refresh()
  installed, queries, files = nil, {}, {}
  vim.o.rtp = vim.o.rtp -- Neovim skips directories that did not exist when it last read the runtimepath
end

---@param what string|integer|nil filetype or buffer
---@param query? string
function M.have(what, query)
  what = what or api.nvim_get_current_buf()
  what = type(what) == "number" and vim.bo[what].filetype or what
  local lang = ts.language.get_lang(what)
  installed = installed or require("weld.treesitter.install").installed()
  if not lang or not installed[lang] then
    return false
  end
  if not query then
    return true
  end
  local key = lang .. ":" .. query
  if queries[key] == nil then
    local ok, ret = pcall(ts.query.get, lang, query)
    queries[key] = ok and ret ~= nil
  end
  return queries[key]
end

local probes = 0

-- Whether our queries fit a parser. It is loaded under another name: Neovim never replaces a parser it has loaded.
local function fits(file, lang)
  probes = probes + 1
  local name = ("weld_probe_%d_%s"):format(probes, lang)
  if not pcall(ts.language.add, name, { path = file, symbol_name = lang }) then
    return false
  end
  local seen = { locals = true } -- weld does not use these
  for _, scm in ipairs(api.nvim_get_runtime_file("queries/" .. lang .. "/*.scm", true)) do
    local query = vim.fn.fnamemodify(scm, ":t:r")
    if not seen[query] then
      seen[query] = true
      local text = vim.iter(ts.query.get_files(lang, query)):map(vim.fn.readfile):flatten():join("\n")
      if not pcall(ts.query.parse, name, text) then
        return false
      end
    end
  end
  return true
end

-- The parser to load: the one of our revision, else any that our queries fit (often Neovim's own), else false
local function parser_file(lang)
  if files[lang] == nil then
    files[lang] = require("weld.treesitter.install").current(lang)
      or vim.iter(api.nvim_get_runtime_file("parser/" .. lang .. ".so", true)):find(function(file)
        return fits(file, lang)
      end)
      or false
  end
  return files[lang]
end

function M.indentexpr()
  return M.have(nil, "indents") and require("weld.treesitter.indent").get_indent(vim.v.lnum) or -1
end

local globals, defaults = {}, {}

-- LazyVim.set_default: only touch a local option that still has its global value, one of our defaults,
-- or a value set by a script in $VIMRUNTIME. Returns whether it was set.
function M.set_default(option, value)
  local l = api.nvim_get_option_value(option, { scope = "local" })
  local g = globals[option] or api.nvim_get_option_value(option, { scope = "global" })
  defaults[option .. "=" .. tostring(value)] = true
  if l ~= g and not defaults[option .. "=" .. tostring(l)] then
    local sid = api.nvim_get_option_info2(option, { scope = "local" }).last_set_sid
    local script = sid > 0 and vim.fn.getscriptinfo({ sid = sid })[1]
    if not (script and vim.startswith(script.name, vim.env.VIMRUNTIME)) then
      return false
    end
  end
  api.nvim_set_option_value(option, value, { scope = "local" })
  return true
end

local function attach(buf)
  local ft = vim.bo[buf].filetype
  if not M.have(ft) then
    return
  end
  if M.have(ft, "highlights") and not vim.b[buf].weld_ts_disabled then
    pcall(ts.start, buf)
  end
  if M.have(ft, "indents") then
    M.set_default("indentexpr", "v:lua.require'weld.treesitter'.indentexpr()")
    if ft == "html" then
      M.set_default("indentkeys", "o,O,!^F,0},0=</") -- the runtime's also move the line one is leaving
    end
  end
  -- FileType may fire again after a server that provides folds attached
  local lsp = #vim.lsp.get_clients({ bufnr = buf, method = "textDocument/foldingRange" }) > 0
  if (lsp or M.have(ft, "folds")) and M.set_default("foldmethod", "expr") then
    M.set_default("foldexpr", lsp and "v:lua.vim.lsp.foldexpr()" or "v:lua.vim.treesitter.foldexpr()")
  end
  if M.have(ft, "textobjects") then
    for key, capture in pairs({ f = "function.outer", c = "class.outer", a = "parameter.inner" }) do
      local name = capture:gsub("%..*", ""):gsub("^%l", string.upper)
      for bracket, dir in pairs({ ["["] = "Prev", ["]"] = "Next" }) do
        for suffix, edge in pairs({ [key] = "Start", [key:upper()] = "End" }) do
          local lhs = bracket .. suffix
          vim.keymap.set({ "n", "x", "o" }, lhs, function()
            if vim.wo.diff and key == "c" then
              return vim.cmd("normal! " .. lhs)
            end
            require("weld.treesitter.move").move(capture, dir == "Next", edge == "End")
          end, { buffer = buf, silent = true, desc = ("%s %s %s"):format(dir, name, edge) })
        end
      end
    end
  end
end

-- Use parsers that were just installed in the buffers already open, for the languages inside them too
function M.reload()
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) and M.have(buf) then
      if ts.highlighter.active[buf] then
        ts.get_parser(buf):invalidate(true)
        ts.stop(buf)
        ts.start(buf)
      else
        local win = vim.fn.bufwinid(buf)
        api[win == -1 and "nvim_buf_call" or "nvim_win_call"](win == -1 and buf or win, function()
          attach(buf)
        end)
      end
    end
  end
end

-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): files over 1.5MB or with very long
-- lines get the "bigfile" filetype, which has neither treesitter, LSP nor ftplugins.
local function setup_bigfile()
  vim.filetype.add({
    pattern = {
      [".*"] = function(path, buf)
        if not path or not buf or vim.bo[buf].filetype == "bigfile" or path ~= vim.fs.normalize(api.nvim_buf_get_name(buf)) then
          return
        end
        local size = vim.fn.getfsize(path)
        if size <= 0 then
          return
        end
        local lines = api.nvim_buf_line_count(buf)
        return (size > 1.5 * 1024 * 1024 or (size - lines) / lines > 1000) and "bigfile" or nil
      end,
    },
  })
  api.nvim_create_autocmd("FileType", {
    group = api.nvim_create_augroup("weld_bigfile", { clear = true }),
    pattern = "bigfile",
    callback = function(ev)
      local path = vim.fn.fnamemodify(api.nvim_buf_get_name(ev.buf), ":p:~:.")
      vim.notify(
        ("Big file detected `%s`.\nSome Neovim features have been **disabled**."):format(path),
        vim.log.levels.WARN,
        { title = "Big File" }
      )
      api.nvim_buf_call(ev.buf, function()
        if vim.fn.exists(":NoMatchParen") ~= 0 then
          vim.cmd("NoMatchParen")
        end
        for option, value in pairs({ foldmethod = "manual", statuscolumn = "", conceallevel = 0 }) do
          api.nvim_set_option_value(option, value, { scope = "local" })
        end
        vim.b.completion = false
        vim.b.minihipatterns_disable = true
        local ft = vim.filetype.match({ buf = ev.buf }) or ""
        vim.schedule(function()
          if api.nvim_buf_is_valid(ev.buf) then
            vim.bo[ev.buf].syntax = ft
          end
        end)
      end)
    end,
  })
end

local function setup_commands()
  local function command(name, nargs, bang, desc, run, candidates)
    api.nvim_create_user_command(name, function(args)
      run(require("weld.treesitter.install"), args)
    end, {
      nargs = nargs,
      bang = bang,
      bar = true,
      desc = desc,
      complete = candidates and function(lead)
        return vim.tbl_filter(function(lang)
          return lang:find(lead, 1, true) ~= nil
        end, candidates(require("weld.treesitter.install")))
      end,
    })
  end
  local function available(install)
    return install.available()
  end
  local function present(install)
    return vim.fn.sort(vim.tbl_keys(install.installed()))
  end
  command("TSInstall", "+", true, "Install treesitter parsers", function(install, args)
    install.install(args.fargs, { force = args.bang })
  end, available)
  command("TSInstallFromGrammar", "+", true, "Install treesitter parsers from grammar", function(install, args)
    install.install(args.fargs, { force = args.bang, generate = true })
  end, available)
  command("TSUpdate", "*", false, "Update installed treesitter parsers", function(install, args)
    install.update(args.fargs)
  end, present)
  command("TSUninstall", "+", false, "Uninstall treesitter parsers", function(install, args)
    install.uninstall(args.fargs)
  end, present)
  command("TSLog", 0, false, "View log messages", function(install)
    install.show_log()
  end)
end

function M.setup()
  vim.opt.rtp:prepend(require("weld.treesitter.install").dir)
  local add, start = ts.language.add, ts.start
  ts.language.add = function(lang, opts)
    if opts and opts.path or not require("weld.treesitter.parsers")[lang] then
      return add(lang, opts)
    end
    local file = parser_file(lang)
    if not file and #api.nvim_get_runtime_file("parser/" .. lang .. ".so", false) > 0 then
      -- Raised like any other parser that cannot be loaded: injections only skip a language on an error
      error(("The %s parser does not fit weld's queries, see :TSUpdate"):format(lang), 0)
    end
    return add(lang, file and vim.tbl_extend("force", opts or {}, { path = file }) or opts)
  end
  -- Only the ftplugins in $VIMRUNTIME call it without a buffer, and they expect a parser that always works
  ts.start = function(buf, lang)
    if buf then
      return start(buf, lang)
    end
    pcall(start, nil, lang)
  end

  for lang, ft in pairs(FILETYPES) do
    ts.language.register(lang, ft)
  end

  -- LazyVim extras.util.dot
  local ensure = vim.deepcopy(ENSURE_INSTALLED)
  local xdg = vim.env.XDG_CONFIG_HOME or vim.env.HOME .. "/.config"
  for dir, lang in pairs({ hypr = "hyprlang", fish = "fish", rofi = "rasi", wofi = "rasi" }) do
    if vim.uv.fs_stat(xdg .. "/" .. dir) and not vim.tbl_contains(ensure, lang) then
      ensure[#ensure + 1] = lang
    end
  end
  vim.filetype.add({
    extension = { rasi = "rasi", rofi = "rasi", wofi = "rasi" },
    filename = { vifmrc = "vim" },
    pattern = {
      [".*/waybar/config"] = "jsonc",
      [".*/mako/config"] = "dosini",
      [".*/kitty/.+%.conf"] = "kitty",
      [".*/hypr/.+%.conf"] = "hyprlang",
      ["%.env%.[%w_.-]+"] = "sh",
    },
  })

  -- Another copy of the queries in the runtime path (nvim-treesitter's) names the same base language again, and Neovim
  -- would run the patterns of that one twice.
  local get_files = ts.query.get_files
  ---@diagnostic disable-next-line: duplicate-set-field
  ts.query.get_files = function(...)
    return vim.list.unique(get_files(...))
  end

  -- Predicates used by the vendored queries
  for name, any in pairs({ ["kind-eq?"] = false, ["any-kind-eq?"] = true }) do
    ts.query.add_predicate(name, function(match, _, _, pred)
      local nodes = match[pred[2]]
      if not nodes or #nodes == 0 then
        return true
      end
      local types = { unpack(pred, 3) }
      for _, node in ipairs(nodes) do
        if vim.list_contains(types, node:type()) == any then
          return any
        end
      end
      return not any
    end, { force = true })
  end

  setup_bigfile()
  setup_commands()

  for _, option in ipairs({ "indentexpr", "indentkeys", "foldmethod", "foldexpr" }) do
    globals[option] = vim.o[option]
  end
  -- Ours must run after the runtime's ftplugin and indent scripts
  vim.cmd("filetype plugin indent on")
  api.nvim_create_autocmd("FileType", {
    group = api.nvim_create_augroup("weld_treesitter", { clear = true }),
    callback = function(ev)
      attach(ev.buf)
    end,
  })

  local install = vim.schedule_wrap(function()
    if vim.env.WELD_NO_PARSER_INSTALL then -- the tests stay offline
      return
    end
    local parsers = require("weld.treesitter.install")
    local outdated = parsers.outdated(vim.list.unique(vim.list_extend(ensure, vim.tbl_keys(parsers.installed()))))
    if #outdated > 0 then
      parsers.install(outdated)
    end
  end)
  if vim.v.vim_did_enter == 1 then
    install()
  else
    api.nvim_create_autocmd("UIEnter", { group = "weld_treesitter", once = true, callback = install })
  end
end

return M
