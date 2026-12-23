-- Sampling profiler for Lua code running in Neovim, on LuaJIT's own profiler.
local M = {}
local api = vim.api

local INTERVAL_MS = 1
local ns = api.nvim_create_namespace("weld_profiler")
local running, highlights = false, false
local samples = { line = {}, func = {} } -- group -> "path:line" -> samples

function M.is_enabled()
  return running
end

function M.highlights_enabled()
  return highlights
end

local function results(opts)
  local ret, total = {}, 0
  for loc, count in pairs(samples[opts.group]) do
    total = total + count
    local path, line = loc:match("^(.*):(%d+)$")
    if path and count * INTERVAL_MS >= opts.min_time then
      ret[#ret + 1] = { path = path, line = tonumber(line), ms = count * INTERVAL_MS }
    end
  end
  table.sort(ret, function(a, b)
    return a.ms > b.ms
  end)
  return ret, math.max(total * INTERVAL_MS, 1)
end

-- opts: group = "line" | "func", min_time (ms)
function M.pick(opts)
  opts = vim.tbl_extend("force", { group = "line", min_time = 1 }, opts or {})
  local list, total = results(opts)
  if #list == 0 then
    return vim.notify("No profiler samples", vim.log.levels.WARN, { title = "Profiler" })
  end
  local items = vim.tbl_map(function(r)
    local time = ("%6d ms %5.1f%%  "):format(r.ms, r.ms * 100 / total)
    local mods = vim.fn.fnamemodify
    local name, place = ("%s:%d"):format(mods(r.path, ":t"), r.line), mods(r.path, ":~:.:h")
    return {
      text = name .. "  " .. place,
      display = time .. name,
      place = place,
      match_offset = #time,
      highlights = { { 0, #time, "Number" } },
      path = r.path,
      line = r.line,
    }
  end, list)
  require("weld.picker.ui").open({
    title = "Profiler",
    mode = "static",
    on_open = function(session)
      session:set_items(items)
    end,
  }, { name = "profiler" })
end

local function decorate(buf)
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  if not highlights then
    return
  end
  local name = api.nvim_buf_get_name(buf)
  local list, total = results({ group = "line", min_time = 0 })
  for _, r in ipairs(list) do
    if r.path == name and r.line <= api.nvim_buf_line_count(buf) then
      api.nvim_buf_set_extmark(buf, ns, r.line - 1, 0, {
        virt_text = { { (" %d ms %.1f%% "):format(r.ms, r.ms * 100 / total), "DiagnosticVirtualTextWarn" } },
        virt_text_win_col = 80,
      })
    end
  end
end

function M.set_highlights(state)
  highlights = state
  local group = api.nvim_create_augroup("weld_profiler", { clear = true })
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_is_loaded(buf) then
      decorate(buf)
    end
  end
  if state then
    api.nvim_create_autocmd("BufReadPost", {
      group = group,
      callback = function(ev)
        decorate(ev.buf)
      end,
    })
  end
end

function M.set_enabled(state)
  if state == running then
    return
  end
  running = state
  local profile = require("jit.profile")
  if not state then
    profile.stop()
    M.set_highlights(true)
    return M.pick()
  end
  samples = { line = {}, func = {} }
  profile.start("li" .. INTERVAL_MS, function(thread, count)
    -- Runs inside the VM hook: plain table work only, no Neovim API.
    for group, format in pairs({ line = "pl", func = "pF" }) do
      local loc = profile.dumpstack(thread, format, 1):gsub("^@", "")
      samples[group][loc] = (samples[group][loc] or 0) + count
    end
  end)
end

function M.scratch()
  require("weld.scratch").open({
    ft = "lua",
    name = "Profiler Picker Options",
    template = 'require("weld.profiler").pick({\n  group = "line", -- "line" | "func"\n  min_time = 1, -- ms\n})',
  })
end

return M
