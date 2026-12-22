-- Derived from snacks.nvim (Apache-2.0, folke): gitbrowse
-- Open the commit under the cursor, or the current file and lines, on the remote's web site.
local M = {}

local REMOTE_PATTERNS = {
  { "^(https?://.*)%.git$", "%1" },
  { "^git@(.+):(.+)%.git$", "https://%1/%2" },
  { "^git@(.+):(.+)$", "https://%1/%2" },
  { "^git@(.+)/(.+)$", "https://%1/%2" },
  { "^org%-%d+@(.+):(.+)%.git$", "https://%1/%2" },
  { "^ssh://git@(.*)$", "https://%1" },
  { "^ssh://([^:/]+)(:%d+)/(.*)$", "https://%1/%3" },
  { "^ssh://([^/]+)/(.*)$", "https://%1/%2" },
  { "ssh%.dev%.azure%.com/v3/(.*)/(.*)$", "dev.azure.com/%1/_git/%2" },
  { "^https://%w*@(.*)", "https://%1" },
  { "^git@(.*)", "https://%1" },
  { ":%d+", "" },
  { "%.git$", "" },
}

local URL_PATTERNS = {
  ["github%.com"] = {
    branch = "/tree/{branch}",
    file = "/blob/{branch}/{file}#L{line_start}-L{line_end}",
    commit = "/commit/{commit}",
  },
  ["gitlab%.com"] = {
    branch = "/-/tree/{branch}",
    file = "/-/blob/{branch}/{file}#L{line_start}-{line_end}",
    commit = "/-/commit/{commit}",
  },
  ["bitbucket%.org"] = {
    branch = "/src/{branch}",
    file = "/src/{branch}/{file}#lines-{line_start}-L{line_end}",
    commit = "/commits/{commit}",
  },
  ["git%.sr%.ht"] = {
    branch = "/tree/{branch}",
    file = "/tree/{branch}/item/{file}",
    commit = "/commit/{commit}",
  },
}

--- URL of `what` ("branch"|"file"|"commit"|"repo") for a git remote.
local function url(remote, what, fields)
  local repo = remote
  for _, pattern in ipairs(REMOTE_PATTERNS) do
    repo = repo:gsub(pattern[1], pattern[2])
  end
  repo = vim.startswith(repo, "https://") and repo or "https://" .. repo
  for host, patterns in pairs(URL_PATTERNS) do
    if repo:find(host) and patterns[what] then
      return repo .. patterns[what]:gsub("{([%w_]+)}", function(key)
        return tostring(fields[key])
      end)
    end
  end
  return repo
end

function M.build_remote_url(remote, branch, file, line_start, line_end)
  return url(remote, "file", { branch = branch, file = file, line_start = line_start, line_end = line_end })
end

--- @param opts? {open?: fun(url: string), notify?: boolean}
function M.open(opts)
  opts = opts or {}
  local file = vim.api.nvim_buf_get_name(0)
  if (vim.uv.fs_stat(file) or {}).type ~= "file" then
    file = nil
  end
  local cwd = file and vim.fs.dirname(file) or vim.fn.getcwd()
  local function git(err, ...)
    local r = vim.system({ "git", "-C", cwd, ... }, { text = true }):wait()
    if r.code == 0 then
      return vim.trim(r.stdout)
    elseif err then
      vim.notify(err .. "\n" .. vim.trim(r.stderr), vim.log.levels.ERROR, { title = "Git Browse" })
    end
  end

  local fields = { branch = git("Failed to get current branch", "rev-parse", "--abbrev-ref", "HEAD") }
  if not fields.branch then
    return
  end
  if file then
    fields.file = git(nil, "ls-files", "--full-name", "--", file)
    fields.file = fields.file ~= "" and fields.file or nil
  end
  local word = vim.fn.expand("<cword>")
  if word:match("^%x+$") and #word >= 7 and git(nil, "rev-parse", "--verify", "--quiet", word .. "^{commit}") then
    fields.commit = word
  end
  fields.line_start, fields.line_end = vim.fn.line("."), vim.fn.line(".")
  if vim.fn.mode():find("[vV\22]") then
    fields.line_end = vim.fn.line("v")
    if fields.line_start > fields.line_end then
      fields.line_start, fields.line_end = fields.line_end, fields.line_start
    end
  end
  local what = fields.commit and "commit" or fields.file and "file" or "branch"

  local remotes = {}
  for _, line in ipairs(vim.split(git("Failed to get git remotes", "remote", "-v") or "", "\n")) do
    local name, remote = line:match("(%S+)%s+(%S+)%s+%(fetch%)")
    if name then
      remotes[#remotes + 1] = { name = name, url = url(remote, what, fields) }
    end
  end
  local function open(remote)
    if not remote then
      return
    end
    if opts.notify ~= false then
      vim.notify(("Opening [%s](%s)"):format(remote.name, remote.url), vim.log.levels.INFO, { title = "Git Browse" })
    end
    (opts.open or vim.ui.open)(remote.url)
  end
  if #remotes == 0 then
    vim.notify("No git remotes found", vim.log.levels.ERROR, { title = "Git Browse" })
  elseif #remotes == 1 then
    open(remotes[1])
  else
    vim.ui.select(remotes, {
      prompt = "Select remote to browse",
      format_item = function(item)
        return item.name .. (" "):rep(8 - #item.name) .. " 🔗 " .. item.url
      end,
    }, open)
  end
end

return M
