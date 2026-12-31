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
      if not ev.progress then
        callbacks[ev.id] = nil
      end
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
        vim.schedule(function()
          vim.notify("weld bridge poll error: " .. tostring(err), vim.log.levels.WARN, { title = "weld" })
          drain_batch()
        end)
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
      vim.schedule(function()
        vim.notify("weld bridge poll error: " .. tostring(err), vim.log.levels.WARN, { title = "weld" })
        drain_batch()
      end)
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

local function safe_submit(fn, cb, ...)
  local mod = M.start()
  local ok, id_or_err = pcall(fn, mod, ...)
  if not ok then
    if cb then
      vim.schedule(function()
        pcall(cb, { ok = false, error = tostring(id_or_err), kind = "error" })
      end)
    end
    return nil
  end
  callbacks[id_or_err] = cb
  return id_or_err
end

-- `method` is a job of the picker corpus: submit_files, submit_grep or submit_match.
-- `cb` runs on every progress event (`ev.progress`) and once more when the job ends.
function M.submit_picker(corpus, method, opts, cb)
  return safe_submit(function() return corpus[method](corpus, opts) end, cb)
end

function M.submit_grep(root, pattern, max_results, cb)
  return safe_submit(function(mod, r, p, m) return mod.submit_grep(r, p, m) end, cb, root, pattern, max_results)
end

function M.submit_replace_preview(opts, cb)
  return safe_submit(function(mod, o) return mod.submit_replace_preview(o) end, cb, opts)
end

function M.submit_replace_apply(opts, cb)
  return safe_submit(function(mod, o) return mod.submit_replace_apply(o) end, cb, opts)
end

function M.submit_replace_edits(root, files, cb)
  return safe_submit(function(mod, r, f) return mod.submit_replace_edits(r, f) end, cb, root, files)
end

function M.submit_git_status_tree(root, untracked_all, base, cb)
  return safe_submit(function(mod, r, all, ref) return mod.submit_git_status_tree(r, all, ref) end, cb, root, untracked_all, base)
end

function M.submit_scan_dirs(dirs, cb)
  return safe_submit(function(mod, d) return mod.submit_scan_dirs(d) end, cb, dirs)
end

function M.submit_tree_find(opts, cb)
  return safe_submit(function(mod, o) return mod.submit_tree_find(o) end, cb, opts)
end

function M.submit_copy_path(src, dst, cb)
  return safe_submit(function(mod, s, d) return mod.submit_copy_path(s, d) end, cb, src, dst)
end

function M.submit_remove_path(path, cb)
  return safe_submit(function(mod, p) return mod.submit_remove_path(p) end, cb, path)
end

function M.submit_lint(opts, cb)
  return safe_submit(function(mod, o) return mod.submit_lint(o) end, cb, opts)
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

function M.scan_colors(lines, tailwind)
  return native.load().scan_colors(lines, tailwind)
end

function M.render_markdown_html(markdown)
  return native.load().render_markdown_html(markdown)
end

function M.snippets_for_ft(search_dirs, filetype)
  return native.load().snippets_for_ft(search_dirs, filetype)
end

function M.query_snippets(search_dirs, filetype, prefix, limit)
  return native.load().query_snippets(search_dirs, filetype, prefix, limit)
end

function M.web_position(text, offset, lang)
  return native.load().web_position(text, offset, lang)
end

-- Completion engine: complete_{set,rank,offsets,keyword,edit_range,words,frecency,access}.
for _, name in ipairs({ "set", "rank", "offsets", "keyword", "edit_range", "words", "frecency", "access" }) do
  local export = "complete_" .. name
  M[export] = function(...)
    return native.load()[export](...)
  end
end

return M
