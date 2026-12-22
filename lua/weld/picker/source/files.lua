-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/source/{files,grep,buffers,recent}.lua
local api, fn, uv = vim.api, vim.fn, vim.uv
local U = require("weld.picker.util")
local native = require("weld.native").load()

local M = {}

local function normalize(path)
  return vim.fs.normalize(path, { expand_env = false })
end

-- Search flags that may follow `--` in the prompt, as in `todo -- -g *.lua -t rust -w`.
local flags = {}
for names, set in pairs({
  ["-g --glob --iglob"] = function(o, v) table.insert(o.globs, v) end,
  ["-E --exclude"] = function(o, v) table.insert(o.globs, "!" .. v) end,
  ["-e --extension"] = function(o, v) table.insert(o.globs, "*." .. v) end,
  ["-t --type"] = function(o, v) table.insert(o.types, v) end,
  ["-T --type-not"] = function(o, v) table.insert(o.types, "!" .. v) end,
}) do
  for name in names:gmatch("%S+") do
    flags[name] = { set, true }
  end
end
for names, set in pairs({
  ["-. -H --hidden"] = { "hidden", true },
  ["-u -I --no-ignore"] = { "ignored", true },
  ["-L --follow"] = { "follow", true },
  ["-F --fixed-strings"] = { "fixed", true },
  ["-w --word-regexp"] = { "word", true },
  ["-i --ignore-case"] = { "case_sensitive", false },
  ["-s --case-sensitive"] = { "case_sensitive", true },
}) do
  for name in names:gmatch("%S+") do
    flags[name] = { function(o) o[set[1]] = set[2] end }
  end
end

-- Walk options of the native jobs from picker options and the search prompt.
local function walk(opts, ctx, paths)
  local pattern, args = U.parse(ctx.filter.search)
  local ret = {
    cwd = ctx:cwd(),
    paths = vim.tbl_map(normalize, paths or {}),
    hidden = opts.hidden,
    ignored = opts.ignored,
    follow = opts.follow,
    fixed = opts.regex == false,
    word = opts.word,
    pattern = pattern,
    symlinks = true,
    globs = {},
    types = {},
  }
  local i = 1
  while i <= #args do
    local name, value = args[i]:match("^(%-%-[%w-]+)=(.*)$")
    if not name and not args[i]:find("^%-%-") and flags[args[i]:sub(1, 2)] and #args[i] > 2 then
      name, value = args[i]:sub(1, 2), args[i]:sub(3)
    end
    local flag = flags[name or args[i]]
    if flag and flag[2] and not value then
      i = i + 1
      value = args[i]
    end
    if flag and (value or not flag[2]) then
      flag[1](ret, value)
    end
    i = i + 1
  end
  return ret
end

function M.files(opts, ctx)
  local cwd = ctx:cwd()
  return {
    job = "submit_files",
    opts = walk(opts, ctx),
    make = function(text)
      return { text = text, file = text, cwd = cwd }
    end,
  }
end

function M.grep(opts, ctx)
  if ctx.filter.search == "" and not opts.buffers then
    return
  end
  if opts.regex == false and ctx.filter.search:find("\n") then
    return -- the search is by line: a multi-line selection never matches, as with rg
  end
  local paths, cwd = {}, ctx:cwd()
  if opts.buffers then
    for _, buf in ipairs(api.nvim_list_bufs()) do
      local name = api.nvim_buf_get_name(buf)
      if name ~= "" and vim.bo[buf].buflisted and uv.fs_stat(name) then
        paths[#paths + 1] = name
      end
    end
    if #paths == 0 then
      return
    end
  end
  local search = walk(opts, ctx, paths)
  search.limit = opts.live and opts.limit_live or nil
  return {
    job = "submit_grep",
    opts = search,
    make = function(text, len, line, col, end_col)
      local item = {
        text = text,
        file = text:sub(1, len),
        cwd = cwd,
        pos = { line, col - 1 },
        end_pos = { line, end_col - 1 },
        line = text:sub(len + #(":%d:%d:"):format(line, col) + 1),
      }
      item.resolve = function()
        local positions = native.picker_line_positions(search, item.line)
        item.positions = #positions > 0 and positions or nil
      end
      return item
    end,
  }
end

function M.buffers(opts, ctx)
  local items = {}
  local current = ctx.filter.current_buf
  local alternate = api.nvim_win_call(ctx.filter.current_win, function()
    return fn.bufnr("#")
  end)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if
      (opts.hidden or vim.bo[buf].buflisted)
      and (opts.nofile or vim.bo[buf].buftype ~= "nofile")
      and (not opts.modified or vim.bo[buf].modified)
    then
      local name = api.nvim_buf_get_name(buf)
      local info = fn.getbufinfo(buf)[1]
      local mark = api.nvim_buf_get_mark(buf, '"')
      local item = {
        flags = table.concat({
          buf == current and "%" or (buf == alternate and "#" or ""),
          info.hidden == 1 and "h" or (#(info.windows or {}) > 0) and "a" or "",
          vim.bo[buf].readonly and "=" or "",
          info.changed == 1 and "+" or "",
        }),
        buf = buf,
        name = name,
        buftype = vim.bo[buf].buftype,
        filetype = vim.bo[buf].filetype,
        file = name == "" and "[Scratch]" or name,
        info = info,
        pos = mark[1] ~= 0 and mark or { info.lnum, 0 },
      }
      item.text = U.text(item, { "buf", "name", "filetype", "buftype" })
      items[#items + 1] = item
    end
  end
  table.sort(items, function(a, b)
    return a.info.lastused > b.info.lastused
  end)
  return ctx.filter:filter(items)
end

-- Existing files, most recently used first.
local function oldfiles(filter, extra)
  local files, done, i = vim.list_extend(extra or {}, vim.v.oldfiles), {}, 0
  return function()
    while files[i + 1] do
      i = i + 1
      local file = normalize(fn.fnamemodify(files[i], ":p"))
      local want = not done[file] and filter:match({ file = file })
      done[file] = true
      if want and uv.fs_stat(file) then
        return file
      end
    end
  end
end

function M.recent(_, ctx)
  local current = normalize(api.nvim_buf_get_name(ctx.filter.current_buf))
  local bufs = vim.tbl_filter(function(b)
    return api.nvim_buf_get_name(b) ~= "" and vim.bo[b].buftype == ""
  end, api.nvim_list_bufs())
  table.sort(bufs, function(a, b)
    return fn.getbufinfo(a)[1].lastused > fn.getbufinfo(b)[1].lastused
  end)
  return function(cb)
    for file in oldfiles(ctx.filter, vim.tbl_map(api.nvim_buf_get_name, bufs)) do
      if file ~= current then
        cb({ file = file, text = file })
      end
    end
  end
end

-- Git roots of recent files, then projects found below the `dev` directories.
function M.projects(opts, ctx)
  local dirs, done = {}, {}
  local function add(dir)
    if dir and not done[dir] then
      done[dir] = true
      dirs[#dirs + 1] = dir
    end
  end
  return function(cb)
    for file in oldfiles(ctx.filter) do
      add(U.git_root(file))
    end
    local function scan(dir, depth)
      for name in vim.fs.dir(dir) do
        local path = dir .. "/" .. name
        if vim.tbl_contains(opts.patterns, name) then
          add(dir)
        elseif depth < 2 and U.path_type(path) == "directory" then
          scan(path, depth + 1)
        end
      end
    end
    for _, dev in ipairs(opts.dev) do
      local dir = normalize(fn.expand(dev))
      if uv.fs_stat(dir) then
        scan(dir, 1)
      end
    end
    local frecency = require("weld.picker.store").dir_frecency(dirs)
    for _, dir in ipairs(dirs) do
      cb({ file = dir, text = dir, dir = true, score_add = (1 - 1 / (1 + frecency[dir])) * 8 })
    end
  end
end

return M
