-- Derived from gitsigns.nvim (MIT, Lewis Russell)
-- Blame of the cursor line at its end, while `toggle_current_line_blame` is on.
local M = {}

local api = vim.api
local git = require("weld.git")
local Repo = require("weld.git.repo")

local DELAY = 1000
local ns = api.nvim_create_namespace("gitsigns_blame")
local timer

--- Buffers that are not attached: {repo = , read = fn(lnum)}, read in a task giving a blame entry.
M.sources = {}

local function source_of(buf)
  if M.sources[buf] then
    return M.sources[buf]
  end
  local s = git.attached(buf)
  if s and (s.oid or s.file_mode) and not s.filter then
    return {
      repo = s.repo,
      read = function(lnum)
        return require("weld.git.blame").info(s, lnum)
      end,
    }
  end
end

local function reset(buf)
  if api.nvim_buf_is_valid(buf) then
    api.nvim_buf_del_extmark(buf, ns, 1)
    vim.b[buf].gitsigns_blame_line_dict = nil
  end
end

local function relative_time(time)
  local elapsed = os.time() - time
  if elapsed == 0 then
    return "a while ago"
  end
  local size, word = 1, "second"
  for _, unit in ipairs({ { 60, "minute" }, { 3600, "hour" }, { 86400, "day" }, { 2592000, "month" }, { 31104000, "year" } }) do
    if elapsed >= unit[1] then
      size, word = unpack(unit)
    end
  end
  local n = math.floor(elapsed / size)
  return ("%d %s%s ago"):format(n, word, n > 1 and "s" or "")
end

local function update()
  local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
  local lnum = api.nvim_win_get_cursor(win)[1]
  local function hidden()
    return not git.config.current_line_blame or api.nvim_get_mode().mode == "i" or vim.fn.foldclosed(lnum) ~= -1
  end
  local source = source_of(buf)
  if not source or hidden() then
    return
  end
  source.repo.username = source.repo.username or vim.trim((source.repo:git({ "config", "user.name" })))
  local info = source.read(lnum)
  if api.nvim_get_current_win() ~= win or api.nvim_get_current_buf() ~= buf or hidden() then
    return
  elseif api.nvim_win_get_cursor(win)[1] ~= lnum then
    return update()
  elseif not info then
    return reset(buf)
  end
  local text = " " .. info.author
  if info.author ~= "Not Committed Yet" then
    local author = info.author == source.repo.username and "You" or info.author
    text = (" %s, %s - %s "):format(author, relative_time(info.author_time), info.summary)
  end
  vim.b[buf].gitsigns_blame_line_dict = info
  vim.b[buf].gitsigns_blame_line = text
  api.nvim_buf_set_extmark(buf, ns, lnum - 1, 0, {
    id = 1,
    virt_text = { { text, "GitSignsCurrentLineBlame" } },
    virt_text_pos = "eol",
    priority = 100,
    hl_mode = "combine",
  })
end

function M.schedule()
  timer = timer or assert(vim.uv.new_timer())
  timer:start(DELAY, 0, vim.schedule_wrap(function()
    Repo.async(update)
  end))
end

--- Apply the config: called when it changed.
function M.configure()
  vim.tbl_map(reset, api.nvim_list_bufs())
  local group = api.nvim_create_augroup("WeldGitLineBlame", {})
  if not git.config.current_line_blame then
    return
  end
  M.schedule()
  api.nvim_create_autocmd({ "BufEnter", "CursorMoved", "CursorMovedI", "WinResized", "FocusGained" }, {
    group = group,
    callback = function(ev)
      reset(ev.buf)
      M.schedule()
    end,
  })
  api.nvim_create_autocmd({ "InsertEnter", "BufLeave", "FocusLost" }, {
    group = group,
    callback = function(ev)
      reset(ev.buf)
    end,
  })
  api.nvim_create_autocmd("OptionSet", {
    group = group,
    pattern = { "fileformat", "bomb", "eol" },
    callback = function(ev)
      reset(ev.buf)
    end,
  })
end

return M
