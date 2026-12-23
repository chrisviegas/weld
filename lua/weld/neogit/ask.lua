-- Derived from neogit (MIT, NeogitOrg)
-- Questions to the user. input() and pick() run in a task.
local M = {}

local api = vim.api
local look = require("weld.git.look")
local await = require("weld.git.repo").await
local ns = api.nvim_create_namespace("weld_neogit_pick")

local function confirm(msg, choices, default)
  local choice = vim.fn.confirm(msg, choices, default)
  vim.cmd.redraw()
  return choice
end

--- Yes unless told otherwise.
function M.confirm(msg)
  return confirm(msg, "&Yes\n&No", 1) == 1
end

--- No unless told otherwise.
function M.permit(msg)
  return confirm(msg, "&Yes\n&No", 2) == 1
end

--- The letter after & of the choice taken.
function M.choice(msg, values, default)
  local choice = confirm(msg, table.concat(values, "\n"), default)
  return values[choice == 0 and default or choice]:match("&(.)")
end

--- A line of text, or nil. opts: default, separator, completion, dashes (spaces become "-").
function M.input(prompt, opts)
  opts = opts or {}
  local value = await(function(resume)
    vim.ui.input({
      prompt = prompt .. (opts.separator or ": "),
      default = opts.default,
      completion = opts.completion,
    }, resume)
  end)
  if value and opts.dashes then
    value = value:gsub("%s", "-")
  end
  return value ~= "" and value or nil
end

local function open_picker(entries, opts, done)
  local previous = api.nvim_get_current_win()
  local input, list = api.nvim_create_buf(false, true), api.nvim_create_buf(false, true)
  vim.bo[input].bufhidden, vim.bo[list].bufhidden = "wipe", "wipe"
  vim.bo[input].filetype = "NeogitPrompt"
  require("weld.hl").set("SnacksPicker", { Match = "Special" })
  local label, wanted = opts.prompt or "Select", 48
  for _, entry in ipairs(entries) do
    wanted = math.max(wanted, api.nvim_strwidth(entry))
  end
  -- The panel, and over it the line to type in and the list, whose pill stands one cell from the sides.
  local panel = api.nvim_create_buf(false, true)
  vim.bo[panel].bufhidden = "wipe"
  local height = math.max(1, math.min(#entries, math.floor(vim.o.lines * 0.4)))
  local panel_win = look.float(panel, false, {
    width = math.min(wanted, 100), height = height + 2, zindex = 60, title = label, hints = opts.multi and { { "tab", "mark" } },
  })
  local width = api.nvim_win_get_width(panel_win)
  local tone = vim.wo[panel_win].winhighlight
  local function inner(buf, enter, row, col, w, h)
    local win = api.nvim_open_win(buf, enter, {
      relative = "win", win = panel_win, row = row, col = col, width = w, height = h, style = "minimal", border = "none", zindex = 61,
    })
    vim.wo[win].winhighlight, vim.wo[win].wrap = tone, false
    return win
  end
  local list_win = inner(list, false, 3, 0, width, height)
  local input_win = inner(input, true, 1, 2, width - 4, 1)
  local prompt = "› "
  vim.bo[input].buftype = "prompt"
  vim.fn.prompt_setprompt(input, prompt)

  local shown, marked, finished = {}, {}, false
  local function query()
    return (api.nvim_buf_get_lines(input, 0, 1, false)[1] or ""):sub(#prompt + 1)
  end
  local function choose(row)
    api.nvim_win_set_cursor(list_win, { row, 0 })
    look.pill(list, #shown > 0 and row - 1 or 1, width)
  end
  local function draw(keep)
    local q, positions = vim.trim(query()), {}
    if q == "" then
      shown = entries
    else
      shown, positions = unpack(vim.fn.matchfuzzypos(entries, q))
    end
    local any = next(marked) ~= nil
    local lines = {}
    for i, e in ipairs(shown) do
      lines[i] = (any and (marked[e] and "  ● " or "  ○ ") or "  ") .. e
    end
    local cursor = keep and api.nvim_win_get_cursor(list_win)[1] or 1
    api.nvim_buf_set_lines(list, 0, -1, false, lines)
    api.nvim_buf_clear_namespace(list, ns, 0, -1)
    local indent = any and #"  ● " or 2
    for i, chars in ipairs(positions) do
      for _, c in ipairs(chars) do
        local from = indent + vim.str_byteindex(shown[i], "utf-32", c, false)
        api.nvim_buf_set_extmark(list, ns, i - 1, from, { end_col = from + 1, hl_group = "SnacksPickerMatch", strict = false })
      end
    end
    choose(math.min(cursor, math.max(1, #shown)))
    api.nvim_buf_clear_namespace(input, ns, 0, -1)
    api.nvim_buf_set_extmark(input, ns, 0, 0, { end_col = #prompt, hl_group = "WeldAccent", strict = false })
    api.nvim_buf_set_extmark(input, ns, 0, 0, {
      virt_text = { { ("%d/%d"):format(#shown, #entries), "WeldFaint" } },
      virt_text_pos = "right_align",
    })
  end
  local function finish(value)
    if finished then
      return
    end
    finished = true
    vim.cmd.stopinsert()
    for _, win in ipairs({ input_win, list_win, panel_win }) do
      if api.nvim_win_is_valid(win) then
        api.nvim_win_close(win, true)
      end
    end
    if api.nvim_win_is_valid(previous) then
      api.nvim_set_current_win(previous)
    end
    vim.schedule(function()
      done(value)
    end)
  end
  local function current()
    return shown[api.nvim_win_get_cursor(list_win)[1]]
  end
  local function move(step)
    return function()
      if #shown > 0 then
        local at = api.nvim_win_get_cursor(list_win)[1]
        choose((at - 1 + step) % #shown + 1)
      end
    end
  end
  local function mark(step)
    return function()
      local entry = current()
      if opts.multi and entry then
        marked[entry] = not marked[entry] or nil
        draw(true)
        move(step)()
      end
    end
  end
  local function map(keys, fn, mode)
    for _, key in ipairs(keys) do
      vim.keymap.set(mode or { "i", "n" }, key, fn, { buffer = input, nowait = true, silent = true })
    end
  end
  map({ "<cr>" }, function()
    local picked = vim.tbl_filter(function(e)
      return marked[e]
    end, entries)
    if #picked == 0 then
      local typed, entry = vim.trim(query()), current()
      -- "HEAD~3", "@{u}" or "main:file" mean themselves, not what they resemble.
      if not entry or typed:match("[%^~@:]") or (entry == ".." and typed ~= "") then
        entry = typed
      end
      if entry == "" then
        return
      end
      picked = { entry }
    end
    finish(opts.multi and picked or picked[1])
  end)
  map({ "<c-c>" }, function()
    finish(nil)
  end)
  map({ "<esc>", "q" }, function()
    finish(nil)
  end, "n")
  map({ "j" }, move(1), "n")
  map({ "k" }, move(-1), "n")
  map({ "<c-n>", "<c-j>", "<down>" }, move(1))
  map({ "<c-p>", "<c-k>", "<up>" }, move(-1))
  map({ "<tab>" }, mark(1))
  map({ "<s-tab>" }, mark(-1))
  map({ "<c-y>" }, function()
    vim.fn.setreg("+", current() or "")
  end)
  api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
    buffer = input,
    callback = function()
      draw()
    end,
  })
  api.nvim_create_autocmd("WinLeave", {
    buffer = input,
    callback = vim.schedule_wrap(function()
      finish(nil)
    end),
  })
  draw()
  vim.cmd("startinsert!")
end

--- Pick an entry, or any text typed that matches none. opts: prompt, multi (returns a list),
--- refocus (go back to the status buffer; default true).
function M.pick(entries, opts)
  opts = opts or {}
  local value = await(function(resume)
    open_picker(entries, opts, resume)
  end)
  if opts.refocus ~= false then
    local status = require("weld.neogit.status")
    status.focus()
    status.refresh()
  end
  return value
end

return M
