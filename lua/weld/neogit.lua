-- Derived from neogit (MIT, NeogitOrg)
-- :Neogit, a git client. Its parts live in weld/neogit/.
local M = {}

local api = vim.api

local popups = {
  "bisect", "branch", "branch_config", "cherry_pick", "commit", "diff", "fetch", "help", "ignore", "log", "merge", "pull",
  "push", "rebase", "remote", "remote_config", "reset", "revert", "stash", "tag", "worktree",
}
local kinds = {
  "replace", "tab", "split", "split_above", "split_above_all", "split_below", "split_below_all", "vsplit", "floating",
  "auto",
}

local ready = false

--- The work that can wait until neogit is first used.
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
  api.nvim_create_autocmd({ "BufWritePost", "ShellCmdPost", "VimResume" }, { group = group, callback = function(ev)
    if not vim.startswith(vim.bo[ev.buf].filetype, "Neogit") then
      require("weld.neogit.status").refresh()
    end
  end })
  -- A session can't restore the contents of these buffers.
  api.nvim_create_autocmd("SessionLoadPost", { group = group, callback = function()
    for _, buf in ipairs(api.nvim_list_bufs()) do
      if vim.fs.basename(api.nvim_buf_get_name(buf)):match("^Neogit") and not require("weld.neogit.ui").views[buf] then
        pcall(api.nvim_buf_delete, buf, { force = true })
      end
    end
  end })
end

--- o: [1] (a popup's name; without one the status buffer opens), cwd, kind
function M.open(o)
  o = o or {}
  prepare()
  local git = require("weld.neogit.git")
  local cwd = vim.fs.normalize(vim.fn.fnamemodify(o.cwd and vim.fn.expand(o.cwd) or vim.uv.cwd(), ":p"))
  require("weld.git.repo").async(function()
    if vim.fn.isdirectory(cwd) == 0 then
      git.error(("%s is not a directory"):format(cwd))
      return
    end
    if not git.open(cwd) then
      if not require("weld.neogit.ask").permit(("Initialize repository in %s?"):format(cwd)) then
        git.error("The current working directory is not a git repository")
        return
      end
      local _, r = git.query({ "init", cwd }, { cwd = cwd })
      if not r.ok or not git.open(cwd) then
        git.error(git.output(r))
        return
      end
    end
    if o[1] then
      git.refresh()
      require("weld.neogit.popups." .. o[1])({})
    else
      require("weld.neogit.status").open(o.kind, git.state.root)
    end
  end)
end

local function command(args)
  local o = {}
  for _, arg in ipairs(args.fargs) do
    local key, value = arg:match("^(%w+)=(.*)$")
    if key == "kind" and vim.tbl_contains(kinds, value) or key == "cwd" then
      o[key] = value
    elseif vim.tbl_contains(popups, arg) then
      o[1] = arg
    else
      vim.notify(("Invalid popup %q"):format(arg), vim.log.levels.ERROR, { title = "Neogit" })
      return
    end
  end
  M.open(o)
end

local function complete(lead)
  local values
  if vim.startswith(lead, "kind=") then
    values = vim.tbl_map(function(kind)
      return "kind=" .. kind
    end, kinds)
  elseif vim.startswith(lead, "cwd=") then
    values = vim.fn.getcompletion(lead:sub(5), "dir")
    return vim.tbl_map(function(dir)
      return "cwd=" .. dir
    end, #lead == 4 and { vim.uv.cwd() } or values)
  else
    values = vim.list_extend({ "kind=", "cwd=" }, popups)
  end
  return vim.tbl_filter(function(value)
    return vim.startswith(value, lead)
  end, values)
end

function M.setup()
  api.nvim_create_user_command("Neogit", command, { nargs = "*", desc = "Open Neogit", complete = complete })
  vim.keymap.set("n", "<leader>gn", "<cmd>Neogit<cr>", { desc = "Neogit" })
  vim.keymap.set("n", "<leader>gN", "<cmd>Neogit cwd=%:p:h<cr>", { desc = "Neogit (file dir)" })
end

return M
