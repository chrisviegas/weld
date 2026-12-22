-- Diff views: changed files with their diffs, file history and conflicts.
local M = {}

local lazy = {
  git = function()
    return require("weld.diffview.git")
  end,
  view = function()
    return require("weld.diffview.view")
  end,
}

-- Arguments ----------------------------------------------------------------------------------

--- Split a command line into words; quotes and backslashes keep spaces.
local function split(line)
  local words, word, quote, i = {}, nil, nil, 1
  while i <= #line do
    local c = line:sub(i, i)
    if c == "\\" and quote ~= "'" and i < #line then
      i = i + 1
      word = (word or "") .. line:sub(i, i)
    elseif quote then
      if c == quote then
        quote = nil
      else
        word = word .. c
      end
    elseif c == '"' or c == "'" then
      quote, word = c, word or ""
    elseif c:match("%s") then
      words[#words + 1] = word
      word = nil
    else
      word = (word or "") .. c
    end
    i = i + 1
  end
  words[#words + 1] = word
  return words
end

--- Words into {[1..n] = arguments, flags = {name = {values}}, paths = what follows "--"}.
local function parse(words)
  local args = { flags = {}, paths = nil }
  for _, word in ipairs(words) do
    local name, value = word:match("^%-%-([^=]+)=?(.*)$")
    if args.paths then
      table.insert(args.paths, word)
    elseif word == "--" then
      args.paths = {}
    elseif name or word:match("^%-.") then
      if not name then
        name, value = word:sub(2, 2), word:sub(3):gsub("^=", "")
      end
      args.flags[name] = args.flags[name] or {}
      table.insert(args.flags[name], value)
    else
      args[#args + 1] = word
    end
  end
  args.paths = args.paths or {}
  return args
end

--- The value of the first flag that was given ("" without one).
local function flag(args, ...)
  for _, name in ipairs({ ... }) do
    if args.flags[name] then
      return args.flags[name][#args.flags[name]]
    end
  end
end

--- Where git runs: -C, the directory of the current file, or the working directory.
local function directory(args, cwd)
  local dir = flag(args, "C")
  if dir and dir ~= "" then
    return vim.fn.fnamemodify(vim.fn.expand(dir), ":p")
  elseif cwd then
    return cwd
  end
  local file = vim.bo.buftype == "" and vim.api.nvim_buf_get_name(0) or ""
  local parent = file ~= "" and vim.fs.dirname(file)
  return parent and vim.fn.isdirectory(parent) == 1 and parent or vim.uv.cwd()
end

local function expand(path)
  return path:match("^[%%#~]") and vim.fn.expand(path) or path
end

--- Paths relative to the root of the repository. Pathspec with magic stays as it is.
local function relative(repo, paths, base)
  return vim.tbl_map(function(path)
    if path:sub(1, 1) == ":" then
      return path
    end
    path = vim.fs.normalize(vim.fs.joinpath(path:sub(1, 1) == "/" and "" or base, path))
    return vim.fs.relpath(repo.toplevel, path) or vim.fs.relpath(repo.toplevel, vim.uv.fs_realpath(path) or path) or path
  end, paths)
end

--- Run fn(repo) in a task for the repository of a directory.
local function with_repo(dir, fn)
  local Repo = require("weld.git.repo")
  Repo.async(function()
    local repo = Repo.get(dir)
    if repo then
      fn(repo)
    else
      lazy.git().error("Not a repo (or any parent), or no supported VCS adapter!")
    end
  end)
end

-- Commands -----------------------------------------------------------------------------------

--- Compare revisions, the index and the working tree. words: as in :DiffviewOpen
--- opts.only: {"staged" or "unstaged"[, path]} shows those changes alone
function M.open(words, cwd, opts)
  local args = parse(words)
  local dir, base = directory(args, cwd), vim.uv.cwd()
  local current = vim.bo.buftype == "" and vim.api.nvim_buf_get_name(0) or nil
  local paths = vim.tbl_map(expand, args.paths)
  local selected = flag(args, "selected-file")
  if selected and selected ~= "" then
    selected = vim.fs.joinpath(selected:sub(1, 1) == "/" and "" or cwd or base, selected)
  end
  with_repo(dir, function(repo)
    local cached = flag(args, "cached", "staged") ~= nil
    local left, right = lazy.git().revisions(repo, args[1], { cached = cached, imply_local = flag(args, "imply-local") ~= nil })
    if not left then
      repo:unref()
      return
    end
    local untracked = flag(args, "untracked-files", "u")
    if untracked then
      untracked = untracked ~= "no" and untracked ~= "false"
    end
    require("weld.diffview.files").open({
      repo = repo, left = left, right = right, shown_rev = args[1],
      paths = relative(repo, paths, base), untracked = untracked, only = opts and opts.only,
      tracks_head = cached and not args[1] or args[1] == "HEAD",
      selected = (selected or current) and relative(repo, { selected or current }, base)[1],
    })
  end)
end

--- The history of paths, or of the lines in range {first, last} of the current file.
function M.file_history(words, range, cwd)
  local args = parse(words)
  local dir, base, file = directory(args, cwd), vim.uv.cwd(), vim.api.nvim_buf_get_name(0)
  local paths = vim.tbl_map(expand, vim.list_extend(vim.list_slice(args), args.paths))
  with_repo(dir, function(repo)
    local lines = args.flags.L or {}
    if range then
      paths = {}
      lines = { ("%d,%d:%s"):format(range[1], range[2], relative(repo, { file }, base)[1]) }
    end
    require("weld.diffview.history").open(repo, relative(repo, paths, base), lines, function(...)
      return flag(args, ...)
    end)
  end)
end

local open_flags = { "-u", "--untracked-files=", "--cached", "--staged", "--imply-local", "-C", "--selected-file=" }
local history_flags = {
  "--base=", "--range=", "-C", "--follow", "--first-parent", "--show-pulls", "--reflog", "--walk-reflogs", "-g", "--all",
  "--merges", "--no-merges", "--reverse", "--cherry-pick", "--left-only", "--right-only", "--max-count=", "-n", "-L",
  "--diff-merges=", "--author=", "--grep=", "-G", "-S", "--after=", "--since=", "--before=", "--until=",
}
local flag_values = {
  ["--untracked-files="] = { "true", "normal", "all", "false", "no" },
  ["--diff-merges="] = { "off", "on", "first-parent", "separate", "combined", "dense-combined", "remerge" },
}

local function complete(history)
  return function(lead, line)
    local before = split(line:sub(1, #line - #lead))
    local dir = directory({ flags = {} })
    local root = vim.fs.root(dir, ".git")
    local function revs(part)
      local gitdir = root and vim.fn.systemlist({ "git", "-C", root, "rev-parse", "--absolute-git-dir" })[1]
      return gitdir and lazy.git().complete_revs(root, gitdir, part) or {}
    end
    local name, value = lead:match("^(%-%-[^=]+=)(.*)$")
    if not name and lead:match("^%-C") then
      name, value = "-C", lead:sub(3)
    end
    local items
    if vim.tbl_contains(before, "--") then
      return vim.fn.getcompletion(lead, "file")
    elseif name then
      items = flag_values[name]
        or (name == "--base=" and vim.list_extend({ "LOCAL" }, revs(value)))
        or (name == "--range=" and revs(value))
        or (name == "-C" and vim.fn.getcompletion(value, "dir"))
        or (name == "--selected-file=" and vim.fn.getcompletion(value, "file"))
        or {}
      items = vim.tbl_map(function(item)
        return name .. item
      end, items)
    elseif history then
      items = vim.list_extend(vim.list_slice(history_flags), vim.fn.getcompletion(lead, "file"))
    else
      local has_rev = vim.iter(before):skip(1):any(function(word)
        return word:sub(1, 1) ~= "-"
      end)
      items = vim.list_extend(vim.list_slice(open_flags), not has_rev and lead:sub(1, 1) ~= "-" and revs(lead) or {})
    end
    return vim.tbl_filter(function(item)
      return vim.startswith(item, lead)
    end, items)
  end
end

function M.setup()
  local command = vim.api.nvim_create_user_command
  command("DiffviewOpen", function(ctx)
    M.open(split(ctx.args))
  end, { nargs = "*", complete = complete(false) })
  command("DiffviewFileHistory", function(ctx)
    M.file_history(split(ctx.args), ctx.range > 0 and { ctx.line1, ctx.line2 } or nil)
  end, { nargs = "*", range = true, complete = complete(true) })
  for name, action in pairs({ Close = "close", FocusFiles = "focus_panel", ToggleFiles = "toggle_panel", Refresh = "refresh" }) do
    command("Diffview" .. name, function()
      local ui = lazy.view()
      local view = ui.current()
      if not view then
        return
      elseif action == "refresh" then
        view:refresh()
      else
        ui[action](view)
      end
    end, { bang = true })
  end
end

return M
