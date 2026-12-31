-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): gh/{api,item,actions,render/init}.lua and picker/source/gh.lua
-- GitHub issues and pull requests through the `gh` CLI.
local api = vim.api
local U = require("weld.picker.util")
local H = require("weld.picker.highlight")
local F = require("weld.picker.format")

local M = {}

local ns = api.nvim_create_namespace("weld.picker.preview")

-- stylua: ignore
local icons = {
  logo = " ",
  user = " ",
  checkmark = " ",
  crossmark = " ",
  block = "■",
  file = " ",
  issue = { open = " ", completed = " ", other = " " },
  pr = { open = " ", closed = " ", merged = " ", draft = " ", other = " " },
  checks = { pending = " ", success = " ", failure = "", skipped = " " },
  review = {
    approved = " ", changes_requested = " ", commented = " ",
    dismissed = " ", pending = " ",
  },
  merge_status = { clean = " ", dirty = " ", blocked = " ", unstable = " " },
  reactions = {
    thumbs_up = "👍", thumbs_down = "👎", eyes = "👀", confused = "😕", heart = "❤️", hooray = "🎉", laugh = "😄", rocket = "🚀",
  },
}

require("weld.hl").set("SnacksGh", {
  Green = { fg = "#28a745" },
  Purple = { fg = "#6f42c1" },
  Gray = { fg = "#6a737d" },
  Red = { fg = "#d73a49" },
  Branch = "@markup.link",
  IssueOpen = "SnacksGhGreen",
  IssueCompleted = "SnacksGhPurple",
  IssueOther = "SnacksGhGray",
  PrOpen = "SnacksGhGreen",
  PrClosed = "SnacksGhRed",
  PrMerged = "SnacksGhPurple",
  PrDraft = "SnacksGhGray",
  Label = "@property",
  Delim = "@punctuation.delimiter",
  UserBadge = "DiagnosticInfo",
  AuthorBadge = "DiagnosticWarn",
  ReactionBadge = "Special",
  StatBadge = "Special",
  Stat = function()
    return { fg = U.color("SignColumn") }
  end,
  PrClean = "DiagnosticInfo",
  PrUnstable = "DiagnosticWarn",
  PrDirty = "DiagnosticError",
  PrBlocked = "DiagnosticError",
  CheckPending = "DiagnosticWarn",
  CheckSuccess = "SnacksGhGreen",
  CheckFailure = "SnacksGhRed",
  CheckSkipped = "SnacksGhStat",
  ReviewApproved = "SnacksGhGreen",
  ReviewChangesRequested = "DiagnosticError",
  ReviewPending = "DiagnosticWarn",
  ReviewCommented = {},
})

local common = "author,body,closedAt,createdAt,labels,number,reactionGroups,state,title,updatedAt,url"
M.list_fields = {
  issue = common .. ",stateReason",
  pr = common .. ",mergedAt,isDraft,headRefName,reviewDecision",
}
local view_fields = {
  issue = common .. ",stateReason,assignees,milestone,comments",
  pr = M.list_fields.pr
    .. ",changedFiles,mergeable,mergeStateStatus,assignees,milestone,comments,additions,deletions,baseRefName"
    .. ",statusCheckRollup,reviews",
}

-- `gh` prints UTC dates.
local function timestamp(s)
  local year, month, day, hour, min, sec = (s or ""):match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not year then
    return
  end
  local t = os.time({ year = year, month = month, day = day, hour = hour, min = min, sec = sec, isdst = false })
  return t + os.difftime(os.time(), os.time(os.date("!*t")))
end

local function decode(json)
  return vim.json.decode(json, { luanil = { object = true, array = true } })
end

function M.fill(item, data)
  item.data = data
  item.number, item.url, item.title, item.msg = data.number, data.url, data.title, data.title
  item.repo = data.url:match("^https?://[^/]+/([^/]+/[^/]+)")
  item.hash = "#" .. data.number
  item.state = data.state:lower()
  item.status = data.isDraft and "draft" or item.state
  if item.type == "issue" and item.state == "closed" then
    item.status = (data.stateReason or ""):lower()
  end
  item.label = nil
  local labels = vim.tbl_map(function(label)
    return label.name
  end, data.labels)
  item.text = table.concat({ data.author.login, item.hash, table.concat(labels, ","), data.title }, " ")
  return item
end

local function list(type)
  return function(opts, ctx)
    local args = { type, "list", "--limit", "50", "--json", M.list_fields[type] }
    if opts.state then
      vim.list_extend(args, { "--state", opts.state })
    end
    if ctx.filter.search ~= "" then
      vim.list_extend(args, { "--search", ctx.filter.search })
    end
    return function(cb)
      local out = {}
      ctx:proc({ cmd = "gh", args = args, cwd = ctx:cwd() })(function(item)
        out[#out + 1] = item.text
      end)
      for _, data in ipairs(#out > 0 and decode(table.concat(out, "\n")) or {}) do
        cb(M.fill({ type = type }, data))
      end
    end
  end
end

M.issue = list("issue")
M.pr = list("pr")

function M.diff(opts, ctx)
  local cwd = ctx:git_root()
  return function(cb)
    local lines = {}
    ctx:proc({ cmd = "gh", args = { "pr", "diff", tostring(opts.pr), "--repo", opts.repo }, cwd = cwd })(function(item)
      lines[#lines + 1] = item.text
    end)
    require("weld.picker.diff").items(lines, { group = true, cwd = cwd }, cb)
  end
end

local function status_icon(item)
  local status = icons[item.type][item.status] and item.status or "other"
  return icons[item.type][status], "SnacksGh" .. U.title(item.type) .. U.title(status)
end

local function labels(item)
  local ret = {}
  for _, label in ipairs(item.data.labels) do
    ret[#ret + 1] = { " " }
    vim.list_extend(ret, H.badge(label.name, "#" .. (label.color or "888888")))
  end
  return ret
end

function M.format(item, picker)
  local icon, icon_hl = status_icon(item)
  local ret = { { U.align(icon, 2), icon_hl }, { " " }, { U.align(item.hash, 8), "SnacksPickerDimmed" } }
  H.extend(ret, F.commit_message(item, picker))
  if not item.data.author.is_bot then
    vim.list_extend(ret, { { " " }, { "@" .. item.data.author.login, "SnacksPickerGitAuthor" } })
  end
  return vim.list_extend(ret, labels(item))
end

local function checks(rollup)
  if #rollup == 0 then
    return { { " " } }
  end
  local names, stats = {}, {}
  for _, check in ipairs(rollup) do
    if check.__typename == "CheckRun" then
      names[(check.workflowName or "") .. ":" .. check.name] = check.status == "COMPLETED" and check.conclusion or "PENDING"
    elseif check.context then
      names[check.context] = check.state
    end
  end
  for _, status in pairs(names) do
    status = status:lower()
    status = icons.checks[status] and status or "pending"
    stats[status] = (stats[status] or 0) + 1
  end
  local ret, bar = {}, {}
  for _, status in ipairs({ "success", "failure", "pending", "skipped" }) do
    if stats[status] then
      local hl = "SnacksGhCheck" .. U.title(status)
      vim.list_extend(ret, H.badge(icons.checks[status] .. " " .. stats[status], hl))
      ret[#ret + 1] = { " " }
      bar[#bar + 1] = { icons.block:rep(stats[status]), hl }
    end
  end
  ret[#ret + 1] = { " " }
  return vim.list_extend(ret, bar)
end

local function changes(data)
  local added, removed = data.additions or 0, data.deletions or 0
  local ret = H.badge(icons.file .. data.changedFiles, "SnacksGhStatBadge")
  ret[#ret + 1] = { " " }
  for _, stat in ipairs({ { "+", added, "SnacksGhGreen" }, { "-", removed, "SnacksGhRed" } }) do
    if stat[2] > 0 then
      vim.list_extend(ret, { { stat[1] .. stat[2], stat[3] }, { " " } })
    end
  end
  if added + removed > 0 then
    local unit = math.ceil((added + removed) / 5)
    local a, d = math.floor((0.5 + added) / unit), math.floor((0.5 + removed) / unit)
    vim.list_extend(ret, {
      { icons.block:rep(a), "SnacksGhGreen" },
      { icons.block:rep(d), "SnacksGhRed" },
      { icons.block:rep(math.max(5 - a - d, 0)), "SnacksGhGray" },
    })
  end
  return ret
end

local function reactions(groups)
  local ret = {}
  for _, group in ipairs(groups or {}) do
    local count = group.users and group.users.totalCount or 0
    if count > 0 then
      local name = group.content:lower()
      vim.list_extend(ret, H.badge((icons.reactions[name] or name) .. " " .. count, "SnacksGhReactionBadge"))
    end
  end
  return ret
end

local function names(values, key, hl)
  local ret = {}
  for _, value in ipairs(values or {}) do
    vim.list_extend(ret, H.badge(value[key], hl))
  end
  return ret
end

-- Metadata of an item: { name, highlighted text } in display order.
local function properties(item)
  local data = item.data
  local icon, icon_hl = status_icon(item)
  local status = H.badge(icon .. U.title(item.status), { bg = U.color(icon_hl), fg = "#ffffff" })
  if data.baseRefName then
    vim.list_extend(status, {
      { " " },
      { data.baseRefName, "SnacksGhBranch" },
      { " ← ", "SnacksGhDelim" },
      { data.headRefName, "SnacksGhBranch" },
    })
  end
  local ret = {
    { "Status", status },
    { "Repo", { { icons.logo, "Special" }, { item.repo, "@markup.link" } } },
    { "Author", H.badge(icons.user .. " " .. data.author.login, "SnacksGhUserBadge") },
  }
  for _, name in ipairs({ "created", "updated", "closed", "merged" }) do
    local time = timestamp(data[name .. "At"])
    if time then
      ret[#ret + 1] = { U.title(name), { { U.reltime(time), "SnacksPickerGitDate" } } }
    end
  end
  vim.list_extend(ret, {
    { "Reactions", reactions(data.reactionGroups) },
    { "Labels", vim.list_slice(labels(item), 2) },
    { "Assignees", names(data.assignees, "login", "Identifier") },
    { "Milestone", names({ data.milestone }, "title", "Title") },
  })
  if item.type == "pr" and data.mergeable then -- a list does not ask for these: they are slow
    if item.state == "open" then
      local merge = (data.mergeStateStatus or ""):lower()
      merge = icons.merge_status[merge] and merge or "dirty"
      ret[#ret + 1] =
        { "Merge Status", { { icons.merge_status[merge] .. " " .. U.title(merge), "SnacksGhPr" .. U.title(merge) } } }
    end
    local ok = data.mergeable == "MERGEABLE"
    vim.list_extend(ret, {
      { "Checks", checks(data.statusCheckRollup or {}) },
      { "Mergeable", { { ok and icons.checkmark or icons.crossmark, ok and "SnacksGhPrClean" or "SnacksGhPrDirty" } } },
      { "Changes", changes(data) },
    })
  end
  return ret
end

local function body_lines(body)
  body = vim.trim((body or ""):gsub("\r\n", "\n"):gsub("<!%-%-.-%-%->%s*", ""))
  return body == "" and {} or vim.split(body, "\n", { plain = true })
end

-- Comments and reviews, oldest first. Review comments on a line of the diff are not shown.
local function threads(item)
  local all = vim.list_extend(vim.list_slice(item.data.comments or {}), item.data.reviews or {})
  local at = function(thread)
    return thread.createdAt or thread.submittedAt or ""
  end
  table.sort(all, function(a, b)
    return at(a) < at(b)
  end)
  local ret = {}
  for _, thread in ipairs(all) do
    local body = body_lines(thread.body)
    if #body > 0 or (thread.state and thread.state ~= "COMMENTED") then
      local header = { { " * " } }
      if thread.state then
        local state = thread.state:lower()
        H.extend(header, H.badge(icons.review[state] or icons.pr.open, "SnacksGhReview" .. U.title(state):gsub(" ", "")))
      end
      local login = thread.author and thread.author.login or "ghost"
      H.extend(header, H.badge(icons.user .. " " .. login, "SnacksGhUserBadge"))
      if thread.state then
        local text = ({ changes_requested = "requested changes", commented = "reviewed" })[thread.state:lower()]
        header[#header + 1] = { (text or thread.state:lower()) .. " ", "SnacksGhLabel" }
      end
      local time = timestamp(at(thread))
      if time then
        header[#header + 1] = { U.reltime(time) .. " ", "SnacksPickerGitDate" }
      end
      if login == item.data.author.login then
        H.extend(header, H.badge("Author", "SnacksGhAuthorBadge"))
      end
      H.extend(header, reactions(thread.reactionGroups))
      ret[#ret + 1] = header
      for _, line in ipairs(body) do
        ret[#ret + 1] = {
          { "   " },
          { col = 1, virt_text = { { "┃", "@punctuation.definition.blockquote.markdown" } }, virt_text_pos = "overlay" },
          { line },
        }
      end
      ret[#ret + 1] = {}
    end
  end
  return ret
end

--- What an item has to say, as highlighted lines.
function M.lines(item)
  local lines = { F.commit_message(item, {}), {} }
  vim.list_extend(lines[1], { { " " }, { item.hash, "SnacksPickerDimmed" } })
  for _, prop in ipairs(properties(item)) do
    if #prop[2] > 0 then
      local line = { { prop[1], "SnacksGhLabel" }, { ":", "SnacksGhDelim" }, { " " } }
      lines[#lines + 1] = H.extend(line, prop[2])
    end
  end
  vim.list_extend(lines, { {}, { { "---" } }, {} })
  for _, line in ipairs(body_lines(item.data.body)) do
    lines[#lines + 1] = { { line } }
  end
  local comments = threads(item)
  if #comments > 0 then
    vim.list_extend(lines, { {}, { { "---" } }, {} })
    vim.list_extend(lines, comments)
  end
  return lines
end

--- Load the comments and the rest of an item that came from a list, once.
function M.load(item, done)
  if item.viewed then
    return
  end
  local cmd = { "gh", item.type, "view", tostring(item.number), "--repo", item.repo, "--json", view_fields[item.type] }
  U.cmd(cmd, function(out)
    M.fill(item, decode(out))
    item.viewed = true
    done()
  end)
end

-- Render what the list already has, then the comments and the rest once they arrive.
local function show(buf, item, done)
  H.render(buf, ns, M.lines(item))
  done()
  M.load(item, function()
    if api.nvim_buf_is_valid(buf) then
      H.render(buf, ns, M.lines(item))
      done()
    end
  end)
end

local wo = { breakindent = true, wrap = true, linebreak = true, showbreak = "", conceallevel = 2, concealcursor = "n", signcolumn = "yes:1", statuscolumn = "%s" }

function M.preview(ctx)
  local item = ctx.item
  local buf = ctx.preview:scratch()
  ctx.preview:set_title(("%s %s %s"):format(icons.logo, item.type == "issue" and "Issue" or "PR", item.hash))
  show(buf, item, function()
    if ctx.buf == buf then
      ctx.preview:wo(wo)
      ctx.preview:markdown()
    end
  end)
end

local function open_buffer(item, cmd)
  local buf = api.nvim_create_buf(true, true)
  pcall(api.nvim_buf_set_name, buf, ("gh://%s/%s/%d"):format(item.repo, item.type, item.number))
  local open_cmd = { split = "sbuffer", vsplit = "vert sbuffer", tab = "tab sbuffer" }
  vim.cmd(("%s %d"):format(open_cmd[cmd] or "buffer", buf))
  U.wo(0, wo)
  show(buf, item, function()
    pcall(vim.treesitter.start, buf, "markdown")
  end)
end

local function open(item)
  return item.state == "open"
end

-- Run `gh`, then load the item again.
local function gh(item, picker, args, opts)
  opts = opts or {}
  U.cmd(vim.list_extend({ "gh" }, args), function()
    U.info("Done: " .. (opts.done or table.concat(args, " ", 1, 2)))
    item.viewed = nil
    if not picker.closed then
      picker:refresh()
    end
  end, { cwd = picker:cwd(), input = opts.input })
end

-- A checkbox list: each selected entry `{ name, label, added }` flips when it is confirmed.
local function checkboxes(title, entries, on_confirm)
  require("weld.picker").select(entries, {
    format_item = function(entry)
      return entry.name
    end,
    picker = {
      title = title,
      layout = { layout = { max_width = 50 } },
      format = function(it, picker)
        local added = it.item.added ~= picker.list:is_selected(it) -- what the confirm will do
        return H.extend({ { added and "󰱒 " or "󰄱 ", "SnacksPickerDelim" }, { " " } }, it.item.label)
      end,
      confirm = function(picker)
        local selected = picker:selected({ fallback = true })
        picker:close()
        on_confirm(vim.tbl_map(function(it)
          return it.item
        end, selected))
      end,
    },
  }, function() end)
end

function M.react(item, picker)
  local endpoint = ("/repos/%s/issues/%d/reactions"):format(item.repo, item.number)
  local names = { "+1", "-1", "laugh", "hooray", "confused", "heart", "rocket", "eyes" }
  U.cmd({ "gh", "api", "user", "--jq", ".login" }, function(login)
    U.cmd({ "gh", "api", "--paginate", endpoint, "--jq", '.[] | "\\(.user.login) \\(.content) \\(.id)"' }, function(out)
      local mine = {}
      for user, content, id in out:gmatch("(%S+) (%S+) (%S+)") do
        if user == vim.trim(login) then
          mine[content] = id
        end
      end
      local entries = vim.tbl_map(function(name)
        local icon = icons.reactions[({ ["+1"] = "thumbs_up", ["-1"] = "thumbs_down" })[name] or name]
        return { name = name, label = { { icon } }, added = mine[name] ~= nil }
      end, names)
      checkboxes("  Reactions", entries, function(selected)
        for _, entry in ipairs(selected) do
          local args = { "api", endpoint, "-f", "content=" .. entry.name }
          if entry.added then
            args = { "api", "-X", "DELETE", endpoint .. "/" .. mine[entry.name] }
          end
          gh(item, picker, args, { done = (entry.added and "removed " or "added ") .. entry.name })
        end
      end)
    end)
  end)
end

function M.label(item, picker)
  local added = {}
  for _, label in ipairs(item.data.labels) do
    added[label.name] = true
  end
  U.cmd({ "gh", "label", "list", "--repo", item.repo, "--limit", "1000", "--json", "name,color" }, function(out)
    local entries = vim.tbl_map(function(label)
      return { name = label.name, label = H.badge(label.name, "#" .. label.color), added = added[label.name] == true }
    end, decode(out))
    table.sort(entries, function(a, b)
      if a.added ~= b.added then
        return a.added
      end
      return a.name:lower() < b.name:lower()
    end)
    checkboxes("  Labels", entries, function(selected)
      local args = { item.type, "edit", tostring(item.number), "--repo", item.repo }
      for _, entry in ipairs(selected) do
        vim.list_extend(args, { entry.added and "--remove-label" or "--add-label", entry.name })
      end
      gh(item, picker, args, { done = "labels of " .. item.hash })
    end)
  end)
end

-- What can be done with an item. `edit` asks for a text and passes it with that flag.
local menu = {
  {
    desc = "Open {type} #{number} in buffer",
    icon = " ",
    run = function(item, picker)
      picker:close()
      open_buffer(item)
    end,
  },
  {
    desc = "View diff for PR #{number}",
    icon = " ",
    type = "pr",
    run = function(item)
      require("weld.picker").gh_diff({ repo = item.repo, pr = item.number })
    end,
  },
  {
    desc = "Add reaction",
    icon = " ",
    run = function(item, picker)
      M.react(item, picker)
    end,
  },
  {
    desc = "Add/Remove labels",
    icon = "󰌕 ",
    run = function(item, picker)
      M.label(item, picker)
    end,
  },
  { desc = "Checkout PR #{number}", icon = " ", type = "pr", args = { "checkout" }, confirm = true },
  { desc = "Close {type} #{number}", icon = " ", args = { "close" }, edit = "comment", enabled = open },
  {
    desc = "Close issue #{number} as not planned",
    icon = " ",
    type = "issue",
    args = { "close", "--reason", "not planned" },
    edit = "comment",
    enabled = open,
  },
  { desc = "Comment on {type} #{number}", icon = " ", args = { "comment" }, edit = "body-file" },
  { desc = "Edit {type} #{number}", icon = " ", args = { "edit" }, edit = "body-file", title = "title" },
  {
    desc = "Mark PR #{number} as draft",
    icon = " ",
    type = "pr",
    args = { "ready", "--undo" },
    enabled = function(item)
      return open(item) and not item.data.isDraft
    end,
  },
  {
    desc = "Mark PR #{number} as ready for review",
    icon = " ",
    type = "pr",
    args = { "ready" },
    enabled = function(item)
      return open(item) and item.data.isDraft
    end,
  },
  { desc = "Merge PR #{number}", icon = " ", type = "pr", args = { "merge", "--merge" }, confirm = true, enabled = open },
  {
    desc = "Open {type} #{number} in web browser",
    icon = " ",
    run = function(item, picker)
      M.actions.gh_browse.action(picker, item)
    end,
  },
  {
    desc = "Rebase and merge PR #{number}",
    icon = " ",
    type = "pr",
    args = { "merge", "--rebase" },
    confirm = true,
    enabled = open,
  },
  {
    desc = "Reopen {type} #{number}",
    icon = " ",
    args = { "reopen" },
    edit = "comment",
    enabled = function(item)
      return item.state == "closed"
    end,
  },
  { desc = "Review: approve PR #{number}", icon = " ", type = "pr", args = { "review", "--approve" }, edit = "body-file", enabled = open },
  { desc = "Review: comment on PR #{number}", icon = " ", type = "pr", args = { "review", "--comment" }, edit = "body-file", enabled = open },
  {
    desc = "Review: request changes on PR #{number}",
    icon = " ",
    type = "pr",
    args = { "review", "--request-changes" },
    edit = "body-file",
    enabled = open,
  },
  {
    desc = "Squash and merge PR #{number}",
    icon = " ",
    type = "pr",
    args = { "merge", "--squash" },
    edit = "body-file",
    title = "subject",
    confirm = true,
    enabled = open,
  },
  {
    desc = "Update branch of PR #{number}",
    icon = "󰚰 ",
    type = "pr",
    enabled = open,
    run = function(item, picker)
      local how = { "Yes using the rebase method", "Yes using the merge method", "Cancel" }
      require("weld.picker").select(how, { prompt = "Update the branch of PR " .. item.hash }, function(_, idx)
        if idx == 1 or idx == 2 then
          gh(item, picker, { "pr", "update-branch", tostring(item.number), "--repo", item.repo, idx == 1 and "--rebase" or nil })
        end
      end)
    end,
  },
  {
    desc = "Yank URL(s) to clipboard",
    icon = " ",
    run = function(item, picker)
      M.actions.gh_yank.action(picker, item)
    end,
  },
}

local function describe(action, item)
  return U.tpl(action.desc, { type = item.type == "pr" and "PR" or "issue", number = tostring(item.number) })
end

local function run(item, action, picker, args, input)
  local function go()
    local cmd = vim.list_extend({ item.type, action.args[1], tostring(item.number), "--repo", item.repo }, action.args, 2)
    gh(item, picker, vim.list_extend(cmd, args or {}), { done = describe(action, item), input = input })
  end
  if action.confirm then
    return U.confirm(describe(action, item) .. "?", go)
  end
  go()
end

-- A window to write the text of an action; `<C-s>` submits it.
local function edit(item, action, picker)
  local win
  local function submit()
    local text, args, input = win:text(), {}, nil
    if action.title then
      local title, rest = text:match("^%-%-%-\nTitle:%s*(.-)%s*\n%-%-%-\n%s*(.*)$")
      if not title or title == "" then
        return U.error("Missing required field `Title` in frontmatter")
      end
      vim.list_extend(args, { "--" .. action.title, title })
      text = rest
    end
    if text:find("%S") or action.title then
      if action.edit == "body-file" then
        input = text
        vim.list_extend(args, { "--body-file", "-" })
      else
        vim.list_extend(args, { "--" .. action.edit, text })
      end
    end
    vim.cmd.stopinsert()
    win:destroy()
    run(item, action, picker, args, input)
  end
  win = require("weld.picker.win").new({
    width = 0.6,
    height = 15,
    border = true,
    zindex = 70,
    title = " " .. describe(action, item) .. " (<C-s> to submit) ",
    bo = { filetype = "markdown" },
    wo = { wrap = true, linebreak = true },
    keys = {
      ["<c-s>"] = { "submit", mode = { "n", "i" } },
      ["q"] = "close",
    },
    actions = {
      submit = { action = submit },
      close = {
        action = function()
          win:destroy()
        end,
      },
    },
  })
  win:show()
  if action.title then
    local text = ("---\nTitle: %s\n---\n\n%s"):format(item.title, table.concat(body_lines(item.data.body), "\n"))
    api.nvim_buf_set_lines(win.buf, 0, -1, false, vim.split(text, "\n", { plain = true }))
  end
  win:focus()
  vim.schedule(vim.cmd.startinsert)
end

M.actions = {}

M.actions.gh_actions = {
  desc = "Show available actions",
  action = function(picker, item, action)
    if not item then
      return
    elseif action.cmd then
      picker:close()
      return open_buffer(item, action.cmd)
    end
    local items = vim.tbl_filter(function(a)
      return (not a.type or a.type == item.type) and (not a.enabled or a.enabled(item))
    end, menu)
    require("weld.picker").select(items, {
      format_item = function(a)
        return describe(a, item)
      end,
      picker = {
        title = "  Actions",
        layout = { layout = { max_width = 50 } },
        format = function(it, menu_picker)
          local ret = F.ui_select({
            format_item = function(a)
              return describe(a, item)
            end,
          })(it, menu_picker)
          table.insert(ret, 1, { it.item.icon .. " ", "Special" })
          H.highlight(ret, { ["#%d+"] = "Number" })
          return ret
        end,
      },
    }, function(a)
      if not a then
        return
      elseif a.run then
        a.run(item, picker)
      elseif a.edit then
        edit(item, a, picker)
      else
        run(item, a, picker)
      end
    end)
  end,
}

M.actions.gh_browse = {
  desc = "Open in web browser",
  action = function(picker)
    for _, item in ipairs(picker:selected({ fallback = true })) do
      vim.ui.open(item.url)
      U.info(("Opened %s in web browser"):format(item.hash))
    end
    picker.list:set_selected()
  end,
}

M.actions.gh_yank = {
  desc = "Yank URL(s) to clipboard",
  action = function(picker)
    if vim.fn.mode():find("^[vV]") then
      picker.list:select()
    end
    local urls = vim.tbl_map(function(item)
      return item.url
    end, picker:selected({ fallback = true }))
    picker.list:set_selected()
    vim.fn.setreg(vim.v.register, table.concat(urls, "\n"), "l")
    U.info("Yanked " .. #urls .. " URL(s)")
  end,
}

return M
