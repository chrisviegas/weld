-- Derived from neogit (MIT, NeogitOrg)
-- The "Git Console": the output of a command that takes long, or whose hook failed.
local M = {}
M.__index = M

local api = vim.api
local paused = 0 -- while an editor or prompt is open, no console pops up
local live = setmetatable({}, { __mode = "k" })

function M.new(cmd)
  return setmetatable({ text = { "> " .. cmd .. "\r\n\r\n" } }, M)
end

function M:write(data)
  table.insert(self.text, data)
  if self.chan and api.nvim_buf_is_valid(self.buf) then
    api.nvim_chan_send(self.chan, data)
  end
end

function M:show()
  if self.buf or self.finished and not self.failed then
    return
  end
  self.buf = api.nvim_create_buf(false, true)
  vim.bo[self.buf].bufhidden = "wipe"
  pcall(api.nvim_buf_set_name, self.buf, "NeogitConsole") -- taken when two commands show theirs
  vim.bo[self.buf].filetype = "NeogitConsole"
  vim.bo[self.buf].readonly = true
  self.win = require("weld.neogit.ui").window(self.buf, "floating_console", {
    title = "Git console", hints = { { "^c", "stop" }, { "esc", "close" } },
  })
  self.chan = api.nvim_open_term(self.buf, {})
  api.nvim_chan_send(self.chan, table.concat(self.text))
  vim.schedule(function()
    if self.win and api.nvim_win_is_valid(self.win) then
      -- On the last line the window follows the output.
      api.nvim_win_set_cursor(self.win, { api.nvim_buf_line_count(self.buf), 0 })
    end
  end)
  local function close()
    if not self.finished then
      self:stop()
    end
    self:close()
  end
  vim.keymap.set("n", "q", close, { buffer = self.buf, nowait = true })
  vim.keymap.set("n", "<esc>", close, { buffer = self.buf, nowait = true })
  vim.keymap.set("n", "<c-c>", function()
    self:stop()
  end, { buffer = self.buf, nowait = true })
end

function M:stop()
  self.stopped = true
  pcall(vim.fn.jobstop, self.job)
end

function M:close()
  if self.win and api.nvim_win_is_valid(self.win) then
    api.nvim_win_close(self.win, true)
  end
  self.win = nil
end

--- Show the console when the command still runs after `ms`.
function M:start(ms)
  self.ms = ms
  live[self] = true
  self:arm()
end

function M:arm()
  self.generation = (self.generation or 0) + 1
  local generation = self.generation
  vim.defer_fn(function()
    if live[self] and paused == 0 and self.generation == generation then
      self:show()
    end
  end, self.ms)
end

function M:pause()
  M.hold()
end

function M:resume()
  M.release()
end

function M.hold()
  paused = paused + 1
end

function M.release()
  paused = math.max(0, paused - 1)
  if paused == 0 then
    for console in pairs(live) do
      console:arm()
    end
  end
end

function M:done(code, failed_hook)
  live[self] = nil
  self.finished, self.failed = true, failed_hook
  self:write(("\r\n\r\nProcess exited with code: %d\r\n"):format(code))
  if code == 0 and not self.keep then
    self:close()
  elseif failed_hook then
    self:show()
  end
end

return M
