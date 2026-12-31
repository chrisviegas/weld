-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")
local settings = require("weld.neogit.settings")

--- Show a log in the page. flags: more git log arguments.
local function log(p, flags, title)
  local args, internal, files = git.merge(p:arguments(), flags), p:internal(), p.env.files
  local limit
  for _, a in ipairs(args) do
    limit = limit or tonumber(a:match("^%-%-max%-count=(%d+)$"))
  end
  require("weld.git.home").show_log(title, function(count)
    local list = vim.tbl_filter(function(a)
      return not a:match("^%-%-max%-count=")
    end, args)
    table.insert(list, 1, "--max-count=" .. (limit and limit ~= 256 and limit or count))
    local commits = git.log(list, internal.graph, files, true)
    if not internal.decorate then
      for _, c in ipairs(commits) do
        c.refs = ""
      end
    end
    return commits
  end)
end

--- What current builds on: its push remote, its upstream, and the upstream of that when it is local.
local function related()
  local s = git.state
  if s.branch then
    local up = git.upstream_of(s.branch)
    return git.unique({ s.branch, git.push_remote(), up, up and git.branch_exists(up) and git.upstream_of(up) }, 4)
  end
  return git.unique({ "HEAD", s.rebase and s.rebase.head_oid or git.recent_branches()[1] }, 2)
end

local function several(flags, name)
  return function(p)
    log(p, git.merge(git.state.branch and { "HEAD" }, flags), "Commits in " .. (name or table.concat(flags, " ")))
  end
end

local function reflog(ref)
  return function(p)
    local name = ref(p)
    if name then
      local args = vim.tbl_filter(function(a)
        return not a:match("^%-%-max%-count=")
      end, p:arguments())
      require("weld.git.home").show_log("Reflog of " .. name, function(count)
        return vim.tbl_map(function(e)
          return vim.tbl_extend("force", e, { abbrev = e.oid:sub(1, 7), rel = e.rel_date:gsub(" ago$", "") })
        end, git.reflog(name, git.merge({ "--max-count=" .. count }, args)))
      end)
    end
  end
end

local function limit_to_files(p, option)
  p.env.files = nil
  if (option.value or "") ~= "" then
    return ""
  end
  local files = git.query({ "ls-tree", "--full-tree", "--name-only", "-r", "HEAD" })
  local dirs = vim.tbl_map(function(f)
    return vim.fs.dirname(f) .. "/"
  end, files)
  files = git.unique(git.merge(files, dirs))
  table.sort(files)
  local picked = ask.pick(files, { multi = true, refocus = false })
  if not picked or #picked == 0 then
    return ""
  end
  p.env.files = picked
  return table.concat(vim.tbl_map(function(f)
    return (' "%s"'):format(f)
  end, picked))
end

return function()
  local dash, equal = { key_prefix = "-" }, { key_prefix = "=" }
  local pickaxe = { prefix = "-", ask = true }
  local files = {}
  for f in settings.get("NeogitLogPopup--", ""):gmatch('"(.-)"') do
    files[#files + 1] = f
  end
  popup.open({
    name = "NeogitLogPopup",
    args = {
      "Commit Limiting",
      popup.option("n", "max-count", "256", "Limit number of commits", dash),
      popup.option("A", "author", "", "Limit to author", dash),
      popup.option("F", "grep", "", "Search messages", dash),
      popup.switch("G", "G", "Search changes", pickaxe),
      popup.switch("S", "S", "Search occurrences", pickaxe),
      popup.switch("L", "L", "Trace line evolution", pickaxe),
      popup.option("s", "since", "", "Limit to commits since", dash),
      popup.option("u", "until", "", "Limit to commits until", dash),
      popup.switch("m", "no-merges", "Omit merges", equal),
      popup.switch("p", "first-parent", "First parent", equal),
      popup.switch("i", "invert-grep", "Invert search messages"),
      "History Simplification",
      popup.switch("D", "simplify-by-decoration", "Simplify by decoration"),
      popup.option("-", "", "", "Limit to files", { key_prefix = "-", separator = "", fn = limit_to_files }),
      popup.switch("f", "follow", "Follow renames when showing single-file log"),
      "Commit Ordering",
      popup.switch("r", "reverse", "Reverse order", { incompatible = { "graph", "color" } }),
      popup.switch("o", "topo", "Order commits by", { suffix = "-order", options = {
        { display = "", value = "" },
        { display = "topo", value = "topo" },
        { display = "author-date", value = "author-date" },
        { display = "date", value = "date" },
      } }),
      popup.switch("R", "reflog", "List reflog", equal),
      "Formatting",
      popup.switch("g", "graph", "Show graph", {
        on = true, internal = true, incompatible = { "reverse" }, dependent = { "color" },
      }),
      popup.switch("d", "decorate", "Show refnames", { on = true, internal = true }),
      popup.switch("S", "show-signature", "Show signatures", equal),
    },
    actions = {
      {
        "Log",
        { "l", "current", function(p)
          log(p, {}, "Commits in " .. (git.state.branch or "(detached) " .. (git.state.message or "")))
        end },
        { "h", "HEAD", function(p)
          log(p, { "HEAD" }, "Commits in HEAD")
        end },
        { "u", "related", function(p)
          local refs = related()
          log(p, refs, "Commits in " .. table.concat(refs, ", "))
        end },
        { "o", "other", function(p)
          local ref = ask.pick(git.merge(git.branches(), git.heads(), git.tags()))
          if ref then
            log(p, { ref }, "Commits in " .. ref)
          end
        end },
      },
      {
        "",
        { "L", "local branches", several({ "--branches" }) },
        { "b", "all branches", several({ "--branches", "--remotes" }) },
        { "a", "all references", several({ "--all" }) },
        { "B", "matching branches" },
        { "T", "matching tags" },
        { "m", "merged" },
      },
      {
        "Reflog",
        { "r", "current", reflog(function()
          return git.state.branch or "HEAD"
        end) },
        { "H", "HEAD", reflog(function()
          return "HEAD"
        end) },
        { "O", "other", reflog(function()
          return ask.pick(git.locals())
        end) },
      },
      { "Other", { "s", "shortlog" } },
    },
    env = { files = #files > 0 and files or nil },
  })
end
