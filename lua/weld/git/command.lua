-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- The arguments of :Gitsigns and their completion.
local M = {}

local git = require("weld.git")
local Repo = require("weld.git.repo")

--- Split `text` in positional and `name=value` / `--name[=value]` arguments; quotes group words.
local function parse(text)
  local positional, named = {}, {}
  local at = 1
  while true do
    at = text:find("%S", at)
    if not at then
      return positional, named
    end
    local dashes, name, eq = text:match("^(%-?%-?)([^=%s]*)(=?)", at)
    if dashes == "-" then
      dashes, name = "", "-" .. name
    end
    local start = at
    at = at + #dashes + #name + #eq
    if eq ~= "" then
      local quote, value = text:match("^(['\"])", at), nil
      if quote then
        local stop = at
        repeat
          stop = text:find(quote, stop + 1, true)
          assert(stop, "malformed argument: " .. text:sub(start))
        until text:sub(stop - 1, stop - 1) ~= "\\"
        value, at = text:sub(at + 1, stop - 1):gsub("\\" .. quote, quote), stop + 1
      else
        value = text:match("^%S*", at)
        at = at + #value
      end
      named[name] = value
    elseif dashes == "--" then
      named[name] = true
    else
      positional[#positional + 1] = name
    end
  end
end

local function to_lua(value)
  if value == "true" or value == "false" then
    return value == "true"
  elseif value == "nil" then
    return nil
  end
  return tonumber(value) or value
end

-- Subcommands: fn(args, params), args holding positional and named arguments.
local actions = {}

for _, name in ipairs({ "numhl", "linehl", "word_diff", "current_line_blame", "deleted", "signs" }) do
  actions["toggle_" .. name] = function(args)
    git["toggle_" .. name](args[1])
  end
end
for _, name in ipairs({
  "clear_debug", "debug_messages", "detach_all", "dump_cache", "get_actions", "preview_hunk",
  "preview_hunk_inline", "reset_buffer", "reset_buffer_index", "select_hunk", "stage_buffer",
  "undo_stage_hunk",
}) do
  actions[name] = function()
    git[name]()
  end
end
for _, name in ipairs({ "stage_hunk", "reset_hunk" }) do
  actions[name] = function(_, params)
    git[name](params.range > 0 and { params.line1, params.line2 } or nil)
  end
end
function actions.attach(args)
  git.attach(args[1] or args.bufnr, args.force)
end
function actions.detach(args)
  git.detach(args[1])
end
function actions.refresh()
  git.refresh()
end
function actions.get_hunks(args)
  git.get_hunks(args[1])
end
function actions.nav_hunk(args)
  git.nav_hunk(args[1] or args.direction, args)
end
function actions.next_hunk(args)
  git.nav_hunk("next", args)
end
function actions.prev_hunk(args)
  git.nav_hunk("prev", args)
end
function actions.blame_line(args)
  git.blame_line(args)
end
function actions.blame(args)
  git.blame(args)
end
function actions.change_base(args)
  git.change_base(args[1], args[2] or args.global)
end
function actions.reset_base(args)
  git.reset_base(args[1] or args.global)
end
function actions.setqflist(args)
  git.setqflist(args[1], args)
end
function actions.setloclist(args)
  git.setloclist(args[1], args[2])
end
function actions.diffthis(args, params)
  local smods = params.smods
  git.diffthis(args[1], {
    vertical = args.vertical,
    split = args.split or (smods.split ~= "" and smods.split or nil),
    unified = args.unified,
  })
end

--- Take the flags of `diff` out of its words, up to "--".
local function diff_options(words)
  local opts, i = {}, 1
  while words[i] and words[i] ~= "--" do
    local mode = words[i] == "--unified" and "unified" or words[i]:match("^%-%-diff=(.*)$")
    local flag = words[i]:match("^%-%-(commit)$") or words[i]:match("^%-%-(patch)$")
    if flag or mode then
      opts[flag or "diff"] = mode or true
      table.remove(words, i)
    else
      i = i + 1
    end
  end
  return opts
end

-- Subcommands whose words are kept as they are, because they can be paths.
local raw = {}

function raw.diff(words)
  local opts = diff_options(words)
  local revision = table.remove(words, 1)
  if revision == "--" then
    revision = nil
  elseif words[1] == "--" then
    table.remove(words, 1)
  end
  git.diff(revision, words, opts)
end

function raw.show(words)
  local opts = {}
  for i = #words, 1, -1 do
    local open = words[i]:match("^%-%-open=(.*)$")
    if open then
      opts.open = open
      table.remove(words, i)
    end
  end
  git.show(words[1], opts)
end

function M.run(params)
  local name = params.fargs[1]
  if not name then
    local names = vim.tbl_keys(vim.tbl_extend("error", actions, raw))
    table.sort(names)
    vim.ui.select(names, {}, function(choice)
      if choice then
        vim.cmd("Gitsigns " .. choice)
      end
    end)
  elseif raw[name] then
    raw[name](vim.list_slice(params.fargs, 2))
  elseif actions[name] then
    local positional, named = parse(params.args)
    local args = vim.tbl_map(to_lua, named)
    for i = 2, #positional do
      args[i - 1] = to_lua(positional[i])
    end
    actions[name](args, params)
  else
    git.notify_error(("%s is not a valid function or action"):format(name))
  end
end

-- Completion ---------------------------------------------------------------------------------

local BOOLEAN = { values = { "true", "false", "nil" } }
local NAV = {
  count = true, foldopen = false, greedy = false, navigation_message = false, preview = false,
  target = { "unstaged", "staged", "all" }, wrap = false,
}
-- Positional arguments in order, and flags: false is a switch, true takes any value.
local SPEC = {
  attach = { flags = { bufnr = true, force = false, trigger = true } },
  blame = { flags = { ignore_whitespace = false } },
  blame_line = { flags = { full = false, ignore_whitespace = false } },
  change_base = {
    { revision = true, values = { "FILE", "nil" } }, { values = { "true", "false" } },
    flags = { global = false },
  },
  diffthis = {
    { revision = true, values = { "FILE" } },
    flags = { split = { "aboveleft", "belowright", "topleft", "botright" }, unified = false, vertical = false },
  },
  nav_hunk = { { values = { "first", "last", "next", "prev" } }, flags = NAV },
  next_hunk = { flags = NAV },
  prev_hunk = { flags = NAV },
  reset_base = { { values = { "true", "false" } }, flags = { global = false } },
  setloclist = { { values = { "0", "nil" } }, { values = { "attached", "all" } } },
  setqflist = {
    { values = { "0", "attached", "all" } },
    flags = { nr = true, open = false, use_location_list = false },
  },
  show = { { revision = true, values = {} }, flags = { open = { "edit", "split", "vsplit", "tabnew" } } },
  toggle_current_line_blame = { BOOLEAN },
  toggle_deleted = { BOOLEAN },
  toggle_linehl = { BOOLEAN },
  toggle_numhl = { BOOLEAN },
  toggle_signs = { BOOLEAN },
  toggle_word_diff = { BOOLEAN },
}

local function starting(lead, values)
  return vim.tbl_filter(function(v)
    return vim.startswith(v, lead)
  end, values)
end

local function revisions()
  return Repo.lines(Repo.system({ "git", "rev-parse", "--symbolic", "--branches", "--tags", "--remotes" }).stdout)
end

local function complete_flags(lead, flags)
  local names, ret = vim.tbl_keys(flags), {}
  table.sort(names)
  local typed = lead:match("^%-%-([^=]*)=")
  for _, name in ipairs(names) do
    local spec = flags[name]
    if not typed then
      ret[#ret + 1] = "--" .. name .. (spec and "=" or "")
    elseif typed == name then
      for _, value in ipairs(spec == false and { "true", "false" } or spec == true and {} or spec) do
        ret[#ret + 1] = "--" .. name .. "=" .. value
      end
    end
  end
  return starting(lead, ret)
end

local function complete_diff(lead, words)
  local opts = diff_options(words)
  local options = {}
  local has_dashes = vim.tbl_contains(words, "--")
  if #words == 0 then
    options = starting(lead, revisions())
  else
    for _, path in ipairs(vim.fn.getcompletion(lead, "file")) do
      options[#options + 1] = vim.fn.escape(path, " \t\\")
    end
  end
  if (#words == 0 or (#words == 1 and not has_dashes)) and vim.startswith("--", lead) then
    options[#options + 1] = "--"
  end
  if has_dashes then
    return options
  end
  local flags = opts.commit and {} or { "--commit" }
  if not opts.diff and lead:find("=", 1, true) then
    vim.list_extend(flags, opts.patch and {} or { "--diff=none" })
    vim.list_extend(flags, { "--diff=split", "--diff=unified" })
  elseif not opts.diff then
    flags[#flags + 1] = "--diff="
  end
  if not opts.patch and opts.diff ~= "none" then
    flags[#flags + 1] = "--patch"
  end
  if not opts.diff then
    flags[#flags + 1] = "--unified"
  end
  return vim.list_extend(options, starting(lead, flags))
end

function M.complete(lead, line)
  local ok, cmd = pcall(vim.api.nvim_parse_cmd, line, {})
  local words = ok and cmd.args or vim.split(vim.trim(line), "%s+")
  if not ok then
    table.remove(words, 1)
  end
  if not line:find("%s$") then
    table.remove(words) -- the one being typed
  end
  local name = table.remove(words, 1)
  if not name then
    local names = vim.tbl_keys(vim.tbl_extend("error", actions, raw))
    table.sort(names)
    return starting(lead, names)
  elseif name == "diff" then
    return complete_diff(lead, words)
  end
  local spec = SPEC[name]
  if not spec then
    return {}
  elseif vim.startswith(lead, "--") then
    return complete_flags(lead, spec.flags or {})
  end
  local position = 1
  for _, word in ipairs(words) do
    position = position + ((word:find("=", 1, true) or vim.startswith(word, "--")) and 0 or 1)
  end
  local values = spec[position]
  local ret = values and starting(lead, vim.list_extend(values.revision and revisions() or {}, values.values)) or {}
  return lead == "" and vim.list_extend(ret, complete_flags(lead, spec.flags or {})) or ret
end

return M
