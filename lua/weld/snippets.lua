-- Snippet variables derived from blink.cmp (MIT, Liam Dyer); expansion from LazyVim (Apache-2.0, Folke Lemaitre)
local M = {}
local api, fn = vim.api, vim.fn
local dirs
local BUNDLED = fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h") .. "/vendor/friendly-snippets"

function M.get_dirs()
  local result = {}
  for _, dir in ipairs(dirs or {
    fn.stdpath("config") .. "/snippets",
    fn.expand("~/.config/nvim/snippets"),
    fn.stdpath("data") .. "/weld/snippets",
    BUNDLED,
  }) do
    if fn.isdirectory(dir) == 1 and not vim.list_contains(result, dir) then
      result[#result + 1] = dir
    end
  end
  return result
end

local declared

--- Files each filetype declares: { [filetype] = { [path] = true } }.
local function snippet_files()
  if declared then return declared end
  declared = {}
  local function add(language, path)
    declared[language] = declared[language] or {}
    declared[language][vim.fs.normalize(path)] = true
  end
  for _, dir in ipairs(M.get_dirs()) do
    local ok, package = pcall(function()
      return vim.json.decode(table.concat(fn.readfile(dir .. "/package.json"), "\n"))
    end)
    if ok then
      for _, item in ipairs(vim.tbl_get(package, "contributes", "snippets") or {}) do
        for _, language in ipairs(type(item.language) == "table" and item.language or { item.language }) do
          add(language, dir .. "/" .. item.path)
        end
      end
    else
      for name in vim.fs.dir(dir) do add(fn.fnamemodify(name, ":r"), dir .. "/" .. name) end
    end
  end
  return declared
end

local lists = {}

--- Snippets declared for the filetype and for all of them.
function M.list(ft)
  ft = ft or vim.bo.filetype
  if lists[ft] then return lists[ft] end
  local entries = require("weld.bridge").snippets_for_ft(M.get_dirs(), ft)
  local files = snippet_files()
  -- The catalog also returns related languages and built-ins, which only make sense without any collection.
  if next(files) then
    local own, all = files[ft] or {}, files.all or {}
    local shared, specific = {}, {}
    for _, entry in ipairs(entries) do
      local path = vim.fs.normalize(entry.source)
      if all[path] then shared[#shared + 1] = entry elseif own[path] then specific[#specific + 1] = entry end
    end
    entries = vim.list_extend(shared, specific)
  end
  lists[ft] = entries
  return entries
end

--- Without the bundled collection: in HTML and CSS it repeats what Emmet and the servers offer.
function M.own(ft)
  return vim.tbl_filter(function(entry)
    return not vim.startswith(vim.fs.normalize(entry.source), vim.fs.normalize(BUNDLED))
  end, M.list(ft))
end

local function workspace_file()
  local path = api.nvim_buf_get_name(0)
  for _, dir in ipairs(vim.lsp.buf.list_workspace_folders()) do
    if vim.startswith(path, dir) then return dir, path:sub(#dir + 2) end
  end
  return fn.expand("%:p:h"), fn.expand("%:p:t")
end

local function comment(part)
  local before, after = vim.bo.commentstring:match("^(.-)%%s(.*)$")
  before, after = vim.trim(before or ""), vim.trim(after or "")
  if part == 1 then return (before ~= "" and after == "") and before or "//" end
  if after == "" then return part == 2 and "/*" or "*/" end
  return part == 2 and before or after
end

local function random(format, limit)
  return format:format(math.random(limit))
end

-- vim.snippet resolves the remaining TM_* ones, which depend on the line, when it expands.
local VARIABLES = {
  CLIPBOARD = function() return fn.getreg(vim.v.register) end,
  RELATIVE_FILEPATH = function() return select(2, workspace_file()) end,
  WORKSPACE_FOLDER = function() return (workspace_file()) end,
  WORKSPACE_NAME = function() return (workspace_file()):match("[^/]*$") end,
  CURRENT_SECONDS_UNIX = function() return tostring(os.time()) end,
  CURRENT_TIMEZONE_OFFSET = function() return (os.date("%z"):gsub("(%d%d)$", ":%1")) end,
  RANDOM = function() return random("%06d", 999999) end,
  RANDOM_HEX = function() return random("%06x", 16777215) end,
  UUID = function()
    return (("xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"):gsub("[xy]", function(c)
      return ("%x"):format(c == "x" and math.random(0, 15) or math.random(8, 11))
    end))
  end,
  LINE_COMMENT = function() return comment(1) end,
  BLOCK_COMMENT_START = function() return comment(2) end,
  BLOCK_COMMENT_END = function() return comment(3) end,
}
for name, format in pairs({
  YEAR = "%Y", YEAR_SHORT = "%y", MONTH = "%m", MONTH_NAME = "%B", MONTH_NAME_SHORT = "%b", DATE = "%d",
  DAY_NAME = "%A", DAY_NAME_SHORT = "%a", HOUR = "%H", MINUTE = "%M", SECOND = "%S",
}) do
  VARIABLES["CURRENT_" .. name] = function() return os.date(format) end
end
for name, format in pairs({
  FILENAME = "%:t", FILENAME_BASE = "%:t:r", DIRECTORY = "%:p:h", FILEPATH = "%:p",
}) do
  VARIABLES["TM_" .. name] = function() return fn.expand(format) end
end
VARIABLES.TM_SELECTED_TEXT = function() return fn.trim(fn.getreg(vim.v.register), "\n", 2) end

--- Fill in the variables of a snippet body.
function M.variables(body)
  if not body:find("%$[{%u]") then return body end
  local function value(name)
    local get = VARIABLES[name]
    return get and (get():gsub("[\\$}]", "\\%0"))
  end
  return (body:gsub("%${([%u_]+)}", value):gsub("%$([%u_]+)", value))
end

--- Text of a snippet, also when placeholders nest in ways the native parser rejects.
local function placeholders(snippet, replace)
  return (snippet:gsub("%$%b{}", function(text)
    local index, default = text:match("^%${(%d+):(.+)}$")
    return index and replace(index, default) or text
  end))
end

local function preview(snippet)
  local ok, parsed = pcall(vim.lsp._snippet_grammar.parse, snippet)
  if ok then return tostring(parsed) end
  return (placeholders(snippet, function(_, default) return preview(default) end):gsub("%$0", ""))
end

local function flatten(snippet)
  local texts = {}
  return placeholders(snippet, function(index, default)
    texts[index] = texts[index] or preview(default)
    return ("${%s:%s}"):format(index, texts[index])
  end)
end

function M.expand(body)
  -- vim.snippet does not nest sessions: keep jumping through the outer one.
  local session = vim.snippet.active() and vim.snippet._session or nil
  local ok, err = pcall(vim.snippet.expand, body)
  if not ok then
    ok = pcall(vim.snippet.expand, flatten(body))
    local message = ok and "Failed to parse snippet,\nbut was able to fix it automatically." or "Failed to parse snippet.\n" .. tostring(err)
    vim.notify(message .. "\n" .. body, ok and vim.log.levels.WARN or vim.log.levels.ERROR, { title = "vim.snippet" })
  end
  if session then vim.snippet._session = session end
  return ok
end

function M.pick()
  local buf, ft = api.nvim_get_current_buf(), vim.bo.filetype
  local items = {}
  for _, entry in ipairs(M.list(ft)) do
    local text = entry.prefix .. "  " .. (entry.description or "")
    items[#items + 1] = {
      text = text, display = " " .. text, entry = entry,
      preview_lines = vim.split(entry.body, "\n", { plain = true }),
      preview_title = entry.prefix, preview_ft = ft,
    }
  end
  return require("weld.picker.ui").open({
    title = "Snippets",
    on_open = function(session) session:set_items(items) end,
    on_confirm = function(item)
      vim.schedule(function()
        if api.nvim_get_current_buf() == buf then M.expand(M.variables(item.entry.body)) end
      end)
    end,
  })
end

function M.setup(opts)
  dirs = opts and opts.dirs
  api.nvim_create_user_command("WeldSnippets", M.pick, {})
  vim.keymap.set("n", "<leader>sP", M.pick, { desc = "Snippets" })
end

return M
