-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/source/git.lua
local api = vim.api
local U = require("weld.picker.util")

local M = {}

local commit_pat = ("[a-z0-9]"):rep(7)

local function git(...)
  return { "-c", "core.quotepath=false", "--no-pager", ... }
end

function M.files(opts, ctx)
  if not opts.cwd then
    ctx.picker:set_cwd(ctx:git_root())
  end
  local cwd = ctx.picker:cwd()
  return ctx:proc({
    cmd = "git",
    args = git("ls-files", "--exclude-standard", "--cached", "-z"),
    sep = "\0",
    cwd = cwd,
    transform = function(item)
      item.cwd = cwd
      item.file = item.text
    end,
  })
end

function M.log(opts, ctx)
  local args = git(
    "log",
    "--pretty=format:%h %s (%ch) <%an>",
    "--abbrev-commit",
    "--decorate",
    "--date=short",
    "--color=never",
    "--no-show-signature",
    "--no-patch"
  )

  local file
  if opts.current_line then
    local cursor = api.nvim_win_get_cursor(ctx.filter.current_win)
    file = api.nvim_buf_get_name(ctx.filter.current_buf)
    local line = cursor[1]
    args[#args + 1] = "-L"
    args[#args + 1] = line .. ",+1:" .. file
  elseif opts.current_file then
    file = api.nvim_buf_get_name(ctx.filter.current_buf)
    args[#args + 1] = opts.follow and "--follow" or nil
    vim.list_extend(args, { "--", file })
  end

  if ctx.filter.search ~= "" then
    vim.list_extend(args, { "-S", ctx.filter.search })
  end

  file = file and vim.fs.normalize(file) or nil

  local cwd = vim.fs.normalize(file and vim.fn.fnamemodify(file, ":h") or ctx:cwd())
  cwd = U.git_root(cwd) or cwd

  local renames = { file }
  return function(cb)
    if file then
      -- detect renames
      local is_rename = false
      ctx:proc({
        cmd = "git",
        cwd = cwd,
        args = git(
          "log",
          "-z",
          "--follow",
          "--name-status",
          "--pretty=format:''",
          "--diff-filter=R",
          "--",
          file
        ),
      })(function(item)
        for _, text in ipairs(vim.split(item.text, "\0")) do
          if text:find("^R%d%d%d$") then
            is_rename = true
          elseif is_rename then
            is_rename = false
            renames[#renames + 1] = text
          end
        end
      end)
    end

    ctx:proc({
      cwd = cwd,
      cmd = "git",
      args = args,
      transform = function(item)
        local commit, msg, date, author = item.text:match("^(%S+) (.*) %((.*)%) <(.*)>$")
        if not commit then
          return false -- `-L` prints the patches too
        end
        item.cwd = cwd
        item.commit = commit
        item.msg = msg
        item.date = date
        item.author = author
        item.file = file
        item.files = renames
      end,
    })(cb)
  end
end

function M.status(opts, ctx)
  local args = git("status", "-uall", "--porcelain=v1", "-z")

  local cwd = ctx:git_root()
  ctx.picker:set_cwd(cwd)

  local prev
  return ctx:proc({
    sep = "\0",
    cwd = cwd,
    cmd = "git",
    args = args,
    transform = function(item)
      local status, file = item.text:match("^(..) (.+)$")
      if status then
        item.cwd = cwd
        item.status = status
        item.file = file
        prev = item
      elseif prev and prev.status:find("R") then
        prev.rename = item.text
        return false
      else
        return false
      end
    end,
  })
end

function M.diff(opts, ctx)
  local args = git("diff", "--no-color", "--no-ext-diff", "--diff-filter=u")
  if opts.base then
    vim.list_extend(args, { "--merge-base", opts.base })
  end

  local cwd = ctx:git_root()
  ctx.picker:set_cwd(cwd)

  local Diff = require("weld.picker.diff")
  -- staged and unstaged changes are separate hunks
  local sources = { args }
  if not opts.base then
    sources[2] = vim.list_extend(vim.deepcopy(args), { "--cached" })
  end
  return function(cb)
    local items = {}
    for i, source in ipairs(sources) do
      local lines = {}
      ctx:proc({ cmd = "git", args = source, cwd = cwd })(function(item)
        lines[#lines + 1] = item.text
      end)
      Diff.items(lines, { group = opts.group, cwd = cwd }, function(item)
        if not opts.base then
          item.staged = i == 2
        end
        items[#items + 1] = item
      end)
    end
    table.sort(items, function(a, b)
      if a.file ~= b.file then
        return a.file < b.file
      end
      return a.pos[1] < b.pos[1]
    end)
    vim.tbl_map(cb, items)
  end
end

function M.stash(opts, ctx)
  local args = git("stash", "list")
  local cwd = ctx:git_root()

  return ctx:proc({
    cwd = cwd,
    cmd = "git",
    args = args,
    transform = function(item)
      if item.text:find("autostash", 1, true) then
        return false
      end
      local stash, branch, msg = item.text:gsub(": On (%S+):", ": WIP on %1:"):match("^(%S+): WIP on (%S+): (.*)$")
      if stash then
        local commit, m = msg:match("^(" .. commit_pat .. ") (.*)")
        item.cwd = cwd
        item.stash = stash
        item.branch = branch
        item.commit = commit
        item.msg = m or msg
        return
      end
      U.warn("failed to parse stash:\n```git\n" .. item.text .. "\n```")
      return false -- skip items we could not parse
    end,
  })
end

function M.git_status(xy)
  local ss = {
    A = "added",
    D = "deleted",
    M = "modified",
    R = "renamed",
    C = "copied",
    ["?"] = "untracked",
    ["!"] = "ignored",
  }
  local prios = "!?CRDAM"

  local function s(status, unmerged, staged)
    local prio = (prios:find(status, 1, true) or 0) + (unmerged and 20 or 0)
    if not staged and not status:find("[!]") then
      prio = prio + 10
    end
    return {
      xy = xy,
      status = ss[status],
      unmerged = unmerged,
      staged = staged,
      priority = prio,
    }
  end
  local function f(c)
    return xy:gsub("T", "M"):match(c)
  end

  if f("%?%?") then
    return s("?")
  elseif f("!!") then
    return s("!")
  elseif f("UU") then
    return s("M", true)
  elseif f("DD") then
    return s("D", true)
  elseif f("AA") then
    return s("A", true)
  elseif f("U") then
    return s(f("A") and "A" or "D", true)
  end

  local m = f("^([MADRC])")
  if m then
    return s(m, nil, true)
  end
  m = f("([MADRC])$")
  if m then
    return s(m)
  end
  error("unknown status: " .. xy)
end

return M
