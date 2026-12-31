-- Derived from neogit (MIT, NeogitOrg)
-- Ways into the git page (weld/git/home.lua). Its menus, its editor and the commands it runs live in weld/neogit/.
local M = {}

local api = vim.api

local ready = false

--- The work that can wait until git is first used.
local function prepare()
  if ready then
    return
  end
  ready = true
  local group = api.nvim_create_augroup("weld_neogit", { clear = true })
  require("weld.neogit.hl").setup()
  api.nvim_create_autocmd("ColorScheme", { group = group, callback = function()
    require("weld.neogit.hl").setup()
  end })
end

--- Point weld.neogit.git at the repository of a directory, offering to make one. Runs in a task.
local function enter(dir)
  local git = require("weld.neogit.git")
  if vim.fn.isdirectory(dir) == 1 and git.open(dir) then
    return true
  elseif vim.fn.isdirectory(dir) == 0 then
    git.error(dir .. " is not a folder")
  elseif require("weld.neogit.ask").permit(("%s is not a repository. Start one there?"):format(vim.fn.fnamemodify(dir, ":~"))) then
    local _, r = git.query({ "init", dir }, { cwd = dir })
    if r.ok then
      return git.open(dir)
    end
    git.error(table.concat(r.stderr, "\n"))
  end
  return false
end

--- The repository on the page, or else that of the current file.
local function here()
  return require("weld.git.home").shown() or require("weld.root").git()
end

--- Open the page. o: cwd (the repository of the current file by default), room, file (show only its commits),
--- all (pull requests that were closed too), alone (Neovim was started for this)
function M.open(o)
  o = o or {}
  prepare()
  local git = require("weld.neogit.git")
  local home = require("weld.git.home")
  local cwd = o.cwd and vim.fs.normalize(vim.fn.fnamemodify(vim.fn.expand(o.cwd), ":p")) or here()
  local file = o.file and vim.uv.fs_realpath(o.file)
  require("weld.git.repo").async(function()
    if not enter(cwd) then
      return
    end
    local name = file and vim.fs.relpath(vim.uv.fs_realpath(git.state.root), file)
    home.open({
      room = o.room,
      all = o.all,
      alone = o.alone,
      log = name and {
        title = "Commits of " .. vim.fs.basename(name),
        fetch = function(count)
          return (git.log({ "--follow", "--max-count=" .. count }, nil, { name }))
        end,
      },
    })
  end)
end

--- :Git status runs in a small console; :Git alone opens the page.
local function command(o)
  if o.args == "" then
    return M.open()
  end
  prepare()
  local root = here()
  require("weld.git.repo").async(function()
    local git = require("weld.neogit.git")
    if git.open(root) then
      -- Through a shell, for its quotes. A command that needs an editor finds this Neovim.
      local env = require("weld.neogit.editor").env()
      git.run({ "sh", "-c", "git --no-pager " .. vim.fn.expandcmd(o.args) }, { user = "git " .. o.args, pty = true, env = env })
      require("weld.git.home").refresh()
    else
      git.error("This is not a git repository")
    end
  end)
end

local function complete(lead, line)
  local function lines(...)
    return vim.split(vim.system({ "git", ... }, { text = true }):wait().stdout or "", "\n", { trimempty = true })
  end
  if line:match("^%S+%s+%S*$") then
    return vim.tbl_filter(function(name)
      return vim.startswith(name, lead)
    end, lines("--list-cmds=main,nohelpers,alias"))
  end
  local refs = vim.tbl_filter(function(name)
    return vim.startswith(name, lead)
  end, lines("for-each-ref", "--format=%(refname:short)"))
  return vim.list_extend(refs, vim.fn.getcompletion(lead, "file"))
end

local popups = {
  "bisect", "branch", "branch_config", "cherry_pick", "commit", "diff", "fetch", "ignore", "log", "merge", "pull", "push",
  "rebase", "remote", "remote_config", "reset", "revert", "stash", "tag", "worktree",
}

--- :Neogit [popup] [cwd=dir]: the page, or one of its menus.
local function neogit(args)
  local o, popup = {}, nil
  for _, arg in ipairs(args.fargs) do
    o.cwd = arg:match("^cwd=(.*)$") or o.cwd
    if vim.tbl_contains(popups, arg) then
      popup = arg
    elseif not vim.startswith(arg, "cwd=") then
      vim.notify(("Invalid popup %q"):format(arg), vim.log.levels.ERROR, { title = "Neogit" })
      return
    end
  end
  o.cwd = o.cwd or vim.uv.cwd()
  if not popup then
    return M.open(o)
  end
  prepare()
  require("weld.git.repo").async(function()
    if enter(vim.fs.normalize(vim.fn.fnamemodify(vim.fn.expand(o.cwd), ":p"))) then
      require("weld.neogit.git").refresh()
      require("weld.neogit.popups." .. popup)({})
    end
  end)
end

local function complete_neogit(lead)
  if vim.startswith(lead, "cwd=") then
    return vim.tbl_map(function(dir)
      return "cwd=" .. dir
    end, vim.fn.getcompletion(lead:sub(5), "dir"))
  end
  return vim.tbl_filter(function(value)
    return vim.startswith(value, lead)
  end, vim.list_extend({ "cwd=" }, popups))
end

function M.setup()
  api.nvim_create_user_command("Neogit", neogit, { nargs = "*", desc = "Open Neogit", complete = complete_neogit })
  vim.keymap.set("n", "<leader>gn", "<cmd>Neogit<cr>", { desc = "Neogit" })
  vim.keymap.set("n", "<leader>gN", "<cmd>Neogit cwd=%:p:h<cr>", { desc = "Neogit (file dir)" })
  api.nvim_create_user_command("Git", command, { nargs = "*", desc = "The git page, or a git command", complete = complete })
  local function map(lhs, desc, o)
    vim.keymap.set("n", "<leader>g" .. lhs, function()
      M.open(type(o) == "function" and o() or o)
    end, { desc = desc })
  end
  map("g", "Git")
  map("G", "Git (cwd)", function()
    return { cwd = vim.uv.cwd() }
  end)
  map("s", "Git Changes", { room = "Changes" })
  map("l", "Git Commits", { room = "Commits" })
  map("S", "Git Stash", { room = "Stash" })
  map("w", "Git Worktrees", { room = "Trees" })
  map("p", "Pull Requests (open)", { room = "PRs" })
  map("P", "Pull Requests (all)", { room = "PRs", all = true })
  map("f", "Git File History", function()
    return { file = api.nvim_buf_get_name(0) }
  end)
end

return M
