-- Parsers that do not match weld's queries: which one is loaded, the plain colors when none fits, and the update.
-- Every child has its own data folder and a fake curl and tree-sitter: the real parsers and the network stay out of it.
-- Run: nvim --headless -u NONE -l tests/treesitter.lua
local root = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h"))
local dir = vim.fn.tempname()
local shared, own = dir .. "/data/nvim/site", dir .. "/data/nvim/weld/treesitter"
local revisions = dofile(root .. "/lua/weld/treesitter/parsers.lua")
vim.env.WELD_NO_PARSER_INSTALL = nil

local bundled = {}
for _, file in ipairs(vim.api.nvim_get_runtime_file("parser/*.so", true)) do
  bundled[vim.fn.fnamemodify(file, ":t:r")] = file
end
assert(bundled.vim and bundled.lua and bundled.query, "this Neovim ships no parsers")

local function write(path, text, mode)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  vim.fn.writefile(vim.split(text, "\n"), path, "b")
  if mode then
    vim.fn.setfperm(path, mode)
  end
end
local function read(path)
  local file = io.open(path, "rb")
  return file and file:read("*a"), file and file:close()
end
local function eq(want, got, what)
  assert(vim.deep_equal(want, got), ("%s: expected %s, got %s"):format(what, vim.inspect(want), vim.inspect(got)))
end

local function install(at, lang, file, revision)
  vim.fn.mkdir(at .. "/parser", "p")
  assert(vim.uv.fs_copyfile(file, ("%s/parser/%s.so"):format(at, lang)))
  write(("%s/parser-info/%s.revision"):format(at, lang), revision)
end

-- A parser for `lang` that knows none of its nodes: it is the one of another language
local function wrong(lang)
  local other = lang == "query" and "lua" or "query"
  local out = ("%s/wrong/%s.so"):format(dir, lang)
  local source = ("const void *tree_sitter_%s(void);\nconst void *tree_sitter_%s(void) { return tree_sitter_%s(); }\n"):format(other, lang, other)
  write(out:gsub("so$", "c"), source)
  local r = vim.system({ vim.env.CC or "cc", "-shared", "-fPIC", "-o", out, (out:gsub("so$", "c")), bundled[other] }):wait()
  assert(r.code == 0, r.stderr)
  return out
end

-- Runs `code` in weld and returns what it returns. `alone`: without the parsers Neovim ships.
local function weld(alone, code, ...)
  local script, out = dir .. "/child.lua", dir .. "/out.json"
  vim.fn.delete(out)
  write(script, ([[
    if %s then vim.opt.rtp:remove(%q) end
    vim.v.errmsg = ""
    local function state()
      local buf = vim.api.nvim_get_current_buf()
      local active = vim.treesitter.highlighter.active[buf] ~= nil
      if active then vim.treesitter.get_parser(buf):parse(true) end
      vim.cmd.redraw()
      return { colors = active and "treesitter" or vim.bo.syntax, error = vim.v.errmsg }
    end
    local ok, ret = xpcall(function(...) %s end, debug.traceback, unpack(vim.json.decode(%q)))
    vim.fn.writefile({ vim.json.encode({ ok = ok, ret = ret }) }, %q)
  ]]):format(tostring(alone), vim.fn.fnamemodify(bundled.vim, ":h:h"), code, vim.json.encode({ ... }), out))
  local r = vim.system({
    vim.v.progpath, "--headless", "-n", "-i", "NONE", "-u", root .. "/nvim-config/init.lua", "+luafile " .. script, "+qa!",
  }, {
    cwd = dir,
    timeout = 30000,
    env = {
      XDG_DATA_HOME = dir .. "/data", XDG_CACHE_HOME = dir .. "/cache", XDG_CONFIG_HOME = dir .. "/config",
      XDG_STATE_HOME = dir .. "/state", PATH = dir .. "/bin:" .. vim.env.PATH,
    },
  }):wait()
  local result = vim.json.decode(read(out) or error("the child died: " .. r.stderr))
  assert(result.ok, result.ret)
  return result.ret
end

local function open(alone, file)
  return weld(alone, "vim.cmd.edit((...)) return state()", dir .. "/" .. file)
end

local tests = {}

function tests.own_parser_of_neovim()
  install(shared, "vim", wrong("vim"), "older")
  eq({ colors = "treesitter", error = "" }, open(false, "a.vim"), "the parser Neovim ships takes over")
end

function tests.plain_colors()
  install(shared, "vim", wrong("vim"), "older")
  eq({ colors = "vim", error = "" }, open(true, "a.vim"), "no parser fits")
  -- the revision says it fits, but it does not
  install(shared, "vim", wrong("vim"), revisions.vim.revision)
  eq({ colors = "vim", error = "" }, open(true, "a.vim"), "the queries fail")
  -- the ftplugin of Neovim starts the highlighting of these by itself
  install(shared, "lua", wrong("lua"), "older")
  eq({ colors = "lua", error = "" }, open(true, "a.lua"), "a language Neovim ships")
end

function tests.injected()
  install(shared, "vim", wrong("vim"), "older")
  install(shared, "lua", bundled.lua, "older")
  eq({ colors = "treesitter", error = "" }, open(true, "a.lua"), "Vim inside Lua")
end

function tests.update()
  for lang, info in pairs(revisions) do
    if info.url then
      install(shared, lang, bundled[lang] or bundled.c, info.revision)
    end
  end
  install(shared, "vim", wrong("vim"), "older")
  local before = read(shared .. "/parser/vim.so")
  write(dir .. "/bin/curl", ([[
#!/bin/sh
for arg; do case $arg in http*) url=$arg ;; esac; out=$arg; done
echo "$url" >>'%s/downloads'
rev=${url##*/}; name=tree-sitter-vim-${rev%%.tar.gz}
mkdir -p "%s/tar/$name" && tar -czf "$out" -C '%s/tar' "$name"]]):format(dir, dir, dir), "rwxr-xr-x")
  write(dir .. "/bin/tree-sitter", "#!/bin/sh\ncp '" .. bundled.vim .. "' \"$3\"", "rwxr-xr-x")

  local start = [[
    local file, timeout, done = ...
    vim.cmd.edit(file)
    local before = state()
    vim.api.nvim_exec_autocmds("UIEnter", { group = "weld_treesitter" })
    vim.wait(timeout, function() return vim.uv.fs_stat(done) ~= nil end, 20)
    vim.wait(50) -- the last step runs after the file is there
    vim.cmd.edit()
    return { before, state() }
  ]]
  local revision = own .. "/parser-info/vim.revision"
  local want = { colors = "treesitter", error = "" }
  eq({ { colors = "vim", error = "" }, want }, weld(true, start, dir .. "/a.vim", 10000, revision), "updated without a restart")
  local url = revisions.vim.url .. "/archive/" .. revisions.vim.revision .. ".tar.gz\n"
  eq(url, read(dir .. "/downloads"), "only the outdated parser is downloaded")
  eq(revisions.vim.revision .. "\n", read(revision) .. "\n", "its revision is written down")
  assert(read(shared .. "/parser/vim.so") == before, "the shared parser is LazyVim's and stays")
  eq("older", read(shared .. "/parser-info/vim.revision"), "and so does its revision")

  -- LazyVim putting its own back changes nothing
  install(shared, "vim", wrong("vim"), "another")
  eq({ want, want }, weld(true, start, dir .. "/a.vim", 300, dir .. "/never"), "the next start")
  eq(url, read(dir .. "/downloads"), "nothing is downloaded again")
end

tests["another copy of the queries does not repeat those of a base language"] = function()
  for _, lang in ipairs({ "ecma", "typescript" }) do
    write(shared .. "/queries/" .. lang .. "/highlights.scm", (read(root .. "/queries/" .. lang .. "/highlights.scm")))
  end
  eq({ "ecma", "typescript" }, weld(false, [[
    return vim.tbl_map(function(file)
      return vim.fs.basename(vim.fs.dirname(file))
    end, vim.treesitter.query.get_files("typescript", "highlights"))
  ]]), "files")
end

local failed = 0
for name, fn in vim.spairs(tests) do
  vim.fn.delete(dir, "rf")
  write(dir .. "/a.vim", 'function! Foo() abort\n  throw "a"\nendfunction\n')
  write(dir .. "/a.lua", 'vim.cmd([[\n  let g:x = 1\n]])\n')
  local ok, err = xpcall(fn, debug.traceback)
  if not ok then
    failed = failed + 1
    io.stderr:write(("FAIL %s: %s\n"):format(name, err))
  end
end
vim.fn.delete(dir, "rf")
if failed > 0 then
  os.exit(1)
end
print("WELD_TREESITTER_PASSED")
