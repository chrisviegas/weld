-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

local function tag(args, name, ref, success, fail)
  local ok = require("weld.neogit.editor").run(git.merge({ "tag" }, args), {
    event = "TagComplete",
    success = success,
    fail = fail,
  })
  if ok then
    git.event("TagCreate", { name = name, ref = ref })
  end
end

local function create(p)
  local name = ask.input("Create tag", { dashes = true })
  local ref = name and (p.env.commit or ask.pick(git.refs(), { prompt = "Create tag on" }))
  if ref then
    local where = name .. " on " .. ref
    tag(git.merge(p:arguments(), { name, ref }), name, ref, "Added tag " .. where, "Failed to add tag " .. where)
  end
end

local function version(name)
  return name:match("%d[%d%.]*")
end

local function release(p)
  local tags = git.query({ "tag", "--list", "--sort=version:refname" })
  local highest = tags[#tags]
  local name = ask.input("Create release tag", { default = highest, dashes = true })
  if not name then
    return
  end
  local args = p:arguments()
  if vim.tbl_contains(args, "--annotate") then
    local proposed
    if highest and version(highest) and version(name) then
      local old = table.concat(git.query({ "for-each-ref", "--format=%(contents)", "refs/tags/" .. highest }), "\n")
      old = old:gsub("%s+$", "")
      if old ~= "" then
        proposed = old:gsub(vim.pesc(version(highest)), version(name), 1)
      end
    end
    if not proposed then
      local words = {}
      for word in vim.fs.basename(git.state.root):gmatch("[^%-_]+") do
        words[#words + 1] = word:sub(1, 1):upper() .. word:sub(2)
      end
      proposed = table.concat(words, "-") .. " " .. (version(name) or name)
    end
    local message = ask.input("Tag message", { default = proposed })
    if not message then
      return
    end
    vim.list_extend(args, { "--message=" .. message })
  end
  table.insert(args, name)
  tag(args, name, "HEAD", "Created release tag " .. name, "Failed to create release tag " .. name)
end

local function delete()
  local tags = ask.pick(git.tags(), { multi = true })
  if tags and #tags > 0 and git.try(git.merge({ "tag", "--delete" }, tags)) then
    git.info("Deleted tags: " .. table.concat(tags, ","))
    for _, name in ipairs(tags) do
      git.event("TagDelete", { name = name })
    end
  end
end

local function minus(a, b)
  return vim.tbl_filter(function(v)
    return not vim.tbl_contains(b, v)
  end, a)
end

--- Which of the tags that only one side has go away.
local function review(tags, where, one)
  if #tags == 0 then
    return tags
  end
  local choice = ask.choice(
    ("%d tags can be removed %s"):format(#tags, where),
    { "&delete all", "&review each", "&abort" },
    3
  )
  if choice == "r" then
    return vim.tbl_filter(function(name)
      return ask.permit(one .. name)
    end, tags)
  end
  return choice == "d" and tags or {}
end

local function prune()
  local tags = git.tags()
  if #tags == 0 then
    git.info("No tags found")
    return
  end
  local remote = ask.pick(git.state.remotes, { prompt = "Prune tags using remote" })
  if not remote then
    return
  end
  git.info("Fetching remote tags...")
  local lines, r = git.query({ "ls-remote", "--tags", remote })
  if not r.ok then
    -- Without the remote's list every tag would look like one to remove.
    git.error(table.concat(r.stderr, "\n"))
    return
  end
  local there = {}
  for _, l in ipairs(lines) do
    local name = l:match("refs/tags/(.*)")
    if name and not name:match("%^{}$") then
      there[#there + 1] = name
    end
  end
  local mine, theirs = minus(tags, there), minus(there, tags)
  if #mine == 0 and #theirs == 0 then
    git.info("Tags are in sync - nothing to do.")
    return
  end
  mine = review(mine, "locally", "Delete local tag: ")
  theirs = review(theirs, "from remote", "Delete remote tag: ")
  if #mine > 0 and git.try(git.merge({ "tag", "--delete" }, mine)) then
    git.info("Pruned local tags:\n" .. table.concat(mine, "\n"))
  end
  if #theirs > 0 and git.try(git.merge({ "push", "--delete", remote }, vim.tbl_map(function(name)
    return "refs/tags/" .. name
  end, theirs)), { pty = true, silent = true }) then
    git.info("Pruned remote tags: \n" .. table.concat(theirs, "\n"))
  end
end

return function(env)
  popup.open({
    name = "NeogitTagPopup",
    args = {
      "Arguments",
      popup.switch("f", "force", "Force", { forget = true }),
      popup.switch("a", "annotate", "Annotate"),
      popup.switch("s", "sign", "Sign"),
      popup.option("u", "local-user", "", "Sign as", { key_prefix = "-" }),
    },
    actions = {
      { "Create", { "t", "tag", create }, { "r", "release", release } },
      { "Do", { "x", "delete", delete }, { "p", "prune", prune } },
    },
    env = env,
  })
end
