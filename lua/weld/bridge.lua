local native = require("weld.native")

local M = {}

local poll_handle = nil
local started = false
local callbacks = {}
local DRAIN_BUDGET_NS = 4 * 1000 * 1000 -- 4ms max per main-loop tick

local function drain_batch()
  if not started then
    return
  end

  local mod = native.load()
  -- Clear eventfd BEFORE draining so any concurrent publish leaves fd readable on rearm.
  mod.clear_event_fd()

  local start_ns = vim.uv.hrtime()
  local remaining = false

  repeat
    local events, more = mod.drain(16)
    remaining = more
    for _, ev in ipairs(events) do
      local cb = callbacks[ev.id]
      callbacks[ev.id] = nil
      if cb then
        local ok, err = pcall(cb, ev)
        if not ok then
          vim.notify("weld callback error: " .. tostring(err), vim.log.levels.ERROR)
        end
      end
    end
  until (not remaining) or ((vim.uv.hrtime() - start_ns) >= DRAIN_BUDGET_NS)

  if remaining then
    vim.schedule(drain_batch)
  elseif poll_handle and not poll_handle:is_closing() then
    poll_handle:start("r", function(err)
      if err then
        return
      end
      if poll_handle and not poll_handle:is_closing() then
        poll_handle:stop()
      end
      vim.schedule(drain_batch)
    end)
  end
end

function M.start()
  if started then
    return native.load()
  end

  local mod = native.load()
  local fd = mod.event_fd()
  poll_handle = assert(vim.uv.new_poll(fd), "weld: failed to create uv poll handle")
  started = true

  poll_handle:start("r", function(err)
    if err then
      return
    end
    if poll_handle and not poll_handle:is_closing() then
      poll_handle:stop()
    end
    vim.schedule(drain_batch)
  end)

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = vim.api.nvim_create_augroup("weld_shutdown", { clear = true }),
    callback = function()
      M.shutdown()
    end,
  })

  return mod
end

function M.submit_files(root, max_results, cb)
  local mod = M.start()
  local id = mod.submit_files(root, max_results)
  callbacks[id] = cb
  return id
end

function M.submit_grep(root, pattern, max_results, cb)
  local mod = M.start()
  local id = mod.submit_grep(root, pattern, max_results)
  callbacks[id] = cb
  return id
end

function M.submit_replace_preview(opts, cb)
  local mod = M.start()
  local id = mod.submit_replace_preview(opts)
  callbacks[id] = cb
  return id
end

function M.submit_replace_apply(opts, cb)
  local mod = M.start()
  local id = mod.submit_replace_apply(opts)
  callbacks[id] = cb
  return id
end

function M.submit_git_status_tree(root, cb)
  local mod = M.start()
  local id = mod.submit_git_status_tree(root)
  callbacks[id] = cb
  return id
end

function M.submit_lint(opts, cb)
  local mod = M.start()
  local id = mod.submit_lint(opts)
  callbacks[id] = cb
  return id
end

function M.cancel(job_id)
  callbacks[job_id] = nil
  if started then
    return native.load().cancel(job_id)
  end
  return false
end

function M.fuzzy_rank(query, items, limit)
  return native.load().fuzzy_rank(query, items, limit)
end

function M.load_theme(path)
  return native.load().load_theme(path)
end

function M.list_dir(dir, show_hidden)
  return native.load().list_dir(dir, show_hidden)
end

function M.git_branch(path)
  return native.load().git_branch(path)
end

function M.scan_todos(text)
  return native.load().scan_todos(text)
end

function M.store_read(path)
  return native.load().store_read(path)
end

function M.store_write(path, content)
  return native.load().store_write(path, content)
end

function M.shutdown()
  if not started then
    return
  end
  started = false
  callbacks = {}
  if poll_handle then
    if not poll_handle:is_closing() then
      poll_handle:stop()
      poll_handle:close()
    end
    poll_handle = nil
  end
  pcall(function()
    native.load().shutdown()
  end)
end

return M
