-- Derived from blink.cmp (MIT, Liam Dyer)
-- Completion while typing, as LazyVim configures blink.cmp: when to ask the sources, how the answers become one
-- ranked list, what accepting an item writes, and the keys. Drawing is in completion/menu.lua.
local M = {}
local api, fn, uv = vim.api, vim.fn, vim.uv
local menu = require("weld.completion.menu")
local sources = require("weld.completion.sources")
local web = require("weld.web")
local rust = require("weld.bridge")
local Kind = vim.lsp.protocol.CompletionItemKind
local Snippet = vim.lsp.protocol.InsertTextFormat.Snippet
local DESC = "Completion: "
local MAX_ITEMS, RESOLVE_MS, SOURCE_MS = 200, 100, 2000

local next_id = 0
local ctx ---@type table? what is being completed; nil when completion is idle
local request ---@type table? answers of the sources for one context id
local list = { items = {} } -- { ctx, items, index, explicit, undo }
local forced = false -- the menu was asked for with a key, so it opens where it does not on its own
local on_show ---@type function? runs once, when the list asked for with a key arrives
local docs_timer, prefetch_timer, loading_timer = assert(uv.new_timer()), assert(uv.new_timer()), assert(uv.new_timer())
local frecency = fn.stdpath("state") .. "/weld/completion-frecency.json"

-- Text -----------------------------------------------------------------------

local function mode()
  return api.nvim_get_mode().mode == "c" and "cmdline" or fn.win_gettype() == "command" and "cmdwin" or "default"
end

local function cursor()
  if mode() == "cmdline" then return 1, fn.getcmdpos() - 1 end
  return unpack(api.nvim_win_get_cursor(0))
end

local function line_at(row)
  return mode() == "cmdline" and fn.getcmdline() or api.nvim_buf_get_lines(0, row - 1, row, false)[1] or ""
end

local function set_cursor(row, col)
  if mode() == "cmdline" then fn.setcmdpos(col + 1) else api.nvim_win_set_cursor(0, { row, col }) end
end

local function is_keyword(char)
  if char == "-" then return true end
  local from, to = rust.complete_keyword(char, #char)
  return from ~= to
end

local function char_before_cursor()
  local row, col = cursor()
  local line = line_at(row)
  return col > 0 and line:sub(vim.str_utf_start(line, col) + col, col) or ""
end

local function enabled()
  if fn.reg_recording() ~= "" or fn.reg_executing() ~= "" then return false end
  if mode() ~= "default" then return true end
  if vim.b.completion ~= nil then return vim.b.completion end
  -- Prompts: the real ones, and the one-line scratch windows weld's picker and inputs are made of.
  local kind = vim.bo.buftype
  local rows = api.nvim_win_get_height(0) - (vim.wo.winbar ~= "" and 1 or 0)
  return kind ~= "prompt" and not (kind == "nofile" and rows <= 1)
end

-- Edits ----------------------------------------------------------------------
-- Every edit below is { range, newText } in byte columns.

local function encoding(item)
  local client = item.client_id and vim.lsp.get_client_by_id(item.client_id)
  return client and client.offset_encoding or "utf-8"
end

local function to_bytes(edit, enc)
  if enc == "utf-8" then return edit end
  local function convert(pos)
    return { line = pos.line, character = vim.str_byteindex(line_at(pos.line + 1), enc, pos.character, false) }
  end
  return { newText = edit.newText, range = { start = convert(edit.range.start), ["end"] = convert(edit.range["end"]) } }
end

--- What accepting `item` replaces, given that the cursor moved since the item was requested.
local function item_edit(item)
  local row, col = cursor()
  local line = line_at(row)
  if not item.textEdit then
    local from, to = rust.complete_edit_range(item, line, col)
    return { newText = item.insertText or item.label, range = {
      start = { line = row - 1, character = from }, ["end"] = { line = row - 1, character = to },
    } }
  end
  local enc = encoding(item)
  local edit = { newText = item.textEdit.newText, range = vim.deepcopy(item.textEdit.range or item.textEdit.insert) }
  local old = item.cursor_column
  edit.range["end"].character = edit.range["end"].character
    + (col > old and vim.str_utfindex(line, enc, col, false) - vim.str_utfindex(line, enc, old, false) or col - old)
  edit = to_bytes(edit, enc)
  local from, to = edit.range.start, edit.range["end"]
  if mode() ~= "cmdline" then
    local last = api.nvim_buf_line_count(0) - 1
    from.line, to.line = math.min(from.line, last), math.min(to.line, last)
  end
  from.character = math.min(from.character, #line_at(from.line + 1))
  to.character = math.min(math.max(to.character, from.line == to.line and from.character or 0), #line_at(to.line + 1))
  return edit
end

local DOT_REPEAT = "<Plug>(WeldCompletionRepeat)"
local repeat_buf

--- `.` replays typed text only. Completing the same text natively in a hidden window records it.
local function record_repeat(edit)
  local from, to = edit.range.start, edit.range["end"]
  local removed = #table.concat(api.nvim_buf_get_text(0, from.line, from.character, to.line, to.character, {}), "\n")
  if not repeat_buf or not api.nvim_buf_is_valid(repeat_buf) then repeat_buf = api.nvim_create_buf(false, true) end
  local origin = api.nvim_get_current_win()
  local saved = { eventignore = vim.o.eventignore, completeopt = vim.o.completeopt, shortmess = vim.o.shortmess }
  vim.o.eventignore = "all"
  local ok, err = pcall(function()
    local win = api.nvim_open_win(repeat_buf, true, {
      relative = "win", win = origin, width = 1, height = 1, row = 0, col = 0, noautocmd = true, style = "minimal", border = "none",
    })
    api.nvim_buf_set_lines(repeat_buf, 0, -1, false, { "_" .. ("a"):rep(removed) })
    api.nvim_win_set_cursor(win, { 1, removed + 1 })
    vim.o.completeopt = ""
    if not saved.shortmess:find("c", 1, true) then vim.o.shortmess = saved.shortmess .. "c" end
    fn.complete(1, { "_" .. edit.newText })
    api.nvim_win_close(win, true)
    api.nvim_set_current_win(origin)
    api.nvim_feedkeys(vim.keycode(DOT_REPEAT), "in", false)
  end)
  for name, value in pairs(saved) do vim.o[name] = value end
  if not ok then error(err) end
end

local function apply(edit, extra)
  local current = mode()
  if current == "cmdline" then
    local line, from = fn.getcmdline(), edit.range.start.character
    fn.setcmdline(line:sub(1, from) .. edit.newText .. line:sub(edit.range["end"].character + 1), from + #edit.newText + 1)
    return
  end
  if current == "default" then record_repeat(edit) end
  local listed = vim.bo.buflisted
  vim.lsp.util.apply_text_edits(vim.list_extend({ edit }, extra or {}), api.nvim_get_current_buf(), "utf-8")
  if not listed and vim.bo.filetype ~= "gitcommit" then vim.bo.buflisted = false end -- applying edits lists the buffer
end

--- Cursor after `edit` once the edits in front of it are applied too.
local function end_of(edit, extra)
  local from = edit.range.start
  local lines = vim.split(edit.newText, "\n", { plain = true })
  local row = from.line + #lines
  local col = #lines[#lines] + (#lines == 1 and from.character or 0)
  for _, other in ipairs(extra) do
    local a, b = other.range.start, other.range["end"]
    if a.line < from.line or (a.line == from.line and a.character <= from.character) then
      local added = vim.split(other.newText, "\n", { plain = true })
      row = row + #added - 1 - (b.line - a.line)
      if b.line == from.line and #lines == 1 then
        col = col - b.character + #added[#added] + (#added == 1 and a.character or 0)
      end
    end
  end
  return row, col
end

-- Sources --------------------------------------------------------------------

local function source_ids()
  if mode() ~= "default" then return { "buffer", "cmdline" } end
  local ids = { "lsp", "path", "snippets", "buffer" }
  if vim.list_contains(vim.split(vim.bo.filetype, ".", { plain = true }), "lua") then table.insert(ids, 1, "lazydev") end
  return ids
end

local function source_enabled(id)
  return not sources[id].enabled or sources[id].enabled()
end

local function has_trigger(id, char)
  return sources[id].triggers ~= nil and vim.list_contains(sources[id].triggers(), char)
end

--- `silent` also refuses quotes and brackets: right after accepting or entering insert mode they only get in the way.
local function is_trigger(char, silent)
  if char == "" or char:match("%a") then return false end
  if silent and mode() == "default" and web.lang() then return false end
  if mode() == "default" and (char:match("%s") or (silent and char:match("['\"({%[]"))) then return false end
  for _, id in ipairs(source_ids()) do
    if source_enabled(id) and has_trigger(id, char) then return true end
  end
  return false
end

--- Whether an earlier answer still holds for what is typed now.
local function still_valid(answer, now)
  if not answer.done then return false end
  local old = answer.ctx.line:sub(answer.ctx.start + 1, answer.ctx.col)
  local new = now.line:sub(now.start + 1, now.col)
  local shrunk, grown = vim.startswith(old, new), vim.startswith(new, old)
  return (shrunk and not answer.backward) or (grown and not answer.forward)
end

local function ask(req, id, now, reply)
  local answer = req.answers[id]
  if answer and still_valid(answer, now) then
    answer.reply = reply
    return reply(answer.items, true)
  end
  if answer then
    answer.reply = nil
    if answer.cancel then answer.cancel() end
  end
  answer = { ctx = now, items = {}, forward = true, backward = true, reply = reply }
  req.answers[id] = answer
  local function receive(response)
    if req.cancelled or (answer.done and #response.items == 0) then return end
    if not answer.done then
      answer.done, answer.forward, answer.backward = true, response.forward or false, response.backward or false
    end
    for _, item in ipairs(response.items) do
      item.source = id
      item.score_offset = (item.score_offset or 0) + (sources[id].offset or 0)
      item.cursor_column = item.cursor_column or now.col
      item.kind = item.kind or Kind.Property
    end
    -- A late answer adds to what is there; a new table tells the matcher the list changed.
    answer.items = #answer.items == 0 and response.items or vim.list_extend(vim.list_slice(answer.items), response.items)
    if answer.reply then answer.reply(answer.items, false) end
  end
  answer.cancel = sources[id].get(now, receive)
  if not answer.done then
    vim.defer_fn(function() receive({ items = {}, forward = true, backward = true }) end, SOURCE_MS)
  end
end

--- Buffer words show only while the language server and the paths have nothing to offer.
local function without_fallback(found)
  local result = {}
  for id, items in pairs(found) do
    if #items > 0 then result[id] = items end
  end
  if result.lsp or result.path then result.buffer = nil end
  return result
end

local show_list, hide_list

local function emit(req, now, found)
  vim.schedule(function()
    if req.cancelled or not ctx or ctx.id ~= now.id then return end
    -- Typing `.` after a number asks everyone, but only the source that wanted the character may open the menu.
    local char = now.trigger.char
    if char and not vim.iter(pairs(found)):any(function(id) return has_trigger(id, char) end) then
      return hide_list()
    end
    show_list(ctx, found)
  end)
end

local function fetch(req, now)
  req.running = true
  local found, pending, cached, complete = {}, 1, true, false
  local ids = vim.tbl_filter(source_enabled, now.sources)
  local waiting = vim.list_contains(ids, "buffer")
      and #vim.tbl_filter(function(id) return id == "lsp" or id == "path" end, ids) or nil

  local settle
  local function get(id)
    pending = pending + 1
    local answered = false
    ask(req, id, now, function(items, is_cached)
      found[id], cached = items, cached and is_cached
      if answered then
        if complete then
          req.found = without_fallback(found)
          emit(req, now, req.found)
        end
        return
      end
      answered = true
      if waiting and #items == 0 and (id == "lsp" or id == "path") then
        waiting = waiting - 1
        if waiting == 0 then get("buffer") end
      end
      settle()
    end)
  end
  settle = function()
    pending = pending - 1
    if pending > 0 then return end
    complete, req.running = true, false
    if not cached then
      req.found = without_fallback(found)
      emit(req, now, req.found)
    end
    local queued = req.queued
    req.queued = nil
    if queued and not req.cancelled then fetch(req, queued) end
  end

  for _, id in ipairs(ids) do
    if id ~= "buffer" or waiting == 0 then get(id) end
  end
  settle()
end

local function cancel_request()
  if not request then return end
  request.cancelled = true
  for _, answer in pairs(request.answers) do
    if not answer.done and answer.cancel then answer.cancel() end
  end
  request = nil
end

local function complete(now)
  if not request or request.id ~= now.id then
    cancel_request()
    request = { id = now.id, answers = {} }
  elseif request.found then
    emit(request, now, request.found)
  end
  if request.running then request.queued = now else fetch(request, now) end
end

-- Resolve --------------------------------------------------------------------

local resolved = {}

--- Calls back with the item completed by its source: documentation, extra edits, command.
local function resolve(item, reply)
  local entry = resolved[item]
  if not entry then
    entry = { waiting = {} }
    resolved[item] = entry
    local get = sources[item.source] and sources[item.source].resolve
    local function done(result)
      entry.item = result == item and item or vim.tbl_deep_extend("force", item, result)
      for _, waiter in ipairs(entry.waiting) do waiter(entry.item) end
      entry.waiting = nil
    end
    if get then get(item, vim.schedule_wrap(done)) else done(item) end
  end
  if entry.item then reply(entry.item) else table.insert(entry.waiting, reply) end
end

-- List -----------------------------------------------------------------------

local own ---@type string? what our last preview left behind

local function snapshot()
  local row, col = cursor()
  return table.concat({ mode() == "cmdline" and fn.getcmdline() or vim.b.changedtick, row, col }, "\0")
end

--- Edits made while previewing are not typing: the cursor event they cause must not ask for anything.
local function quietly(edit)
  local before = snapshot()
  edit()
  local after = snapshot()
  if after ~= before then own = after end
end

local function undo_preview()
  local undo = list.undo
  if not undo then return end
  list.undo = nil
  local _, col = cursor()
  undo.edit.range["end"].character = undo.edit.range["end"].character + col - undo.col
  apply(undo.edit)
  if undo.cursor then set_cursor(unpack(undo.cursor)) end
end

local OPEN = { ["<"] = ">", ["["] = "]", ["("] = ")", ["{"] = "}", ['"'] = '"', ["'"] = "'" }

--- The part of a snippet worth previewing: up to the first bracket or quote after a word.
local function snippet_prefix(text)
  local stack, word, named = {}, "", false
  for char in text:gmatch(".") do
    local stops = char:match("['\"=$()%[%]<>{}%s]") ~= nil
    if stops and named and #stack == 0 then break end
    word = word .. char
    if stack[#stack] == char then
      table.remove(stack)
    elseif OPEN[char] then
      stack[#stack + 1] = OPEN[char]
    end
    if stops and named and #stack == 0 then break end
    named = named or (not stops and char:match("%w") ~= nil)
  end
  return word
end

local function preview(item)
  local edit = item_edit(item)
  if item.insertTextFormat == Snippet then
    edit.newText = snippet_prefix(tostring(sources.parse_snippet(edit.newText) or edit.newText))
  end
  edit.newText = vim.split(edit.newText, "\n", { plain = true, trimempty = true })[1] or ""
  local from, to = edit.range.start, edit.range["end"]
  -- shortcut: an edit that spans lines is previewed on the cursor line only, blink.cmp garbles those too.
  if from.line ~= to.line then return end
  local row, col = cursor()
  local back = {
    newText = line_at(row):sub(from.character + 1, to.character),
    range = { start = from, ["end"] = { line = from.line, character = from.character + #edit.newText } },
  }
  apply(edit)
  if mode() ~= "cmdline" then set_cursor(from.line + 1, from.character + #edit.newText) end
  local _, after = cursor()
  list.undo = { edit = back, cursor = mode() ~= "cmdline" and { row, col } or nil, col = after }
end

local prefetched

local function show_docs(item)
  resolve(item, function(full)
    if list.items[list.index] == item then menu.show_docs(full) end
  end)
end

local function select(index, opts)
  if index and index < 0 then index = math.max(#list.items + index + 1, 1) end
  opts = opts or {}
  local item = list.items[index]
  quietly(function()
    undo_preview()
    if item and opts.insert ~= false then preview(item) end
  end)
  if item and opts.insert ~= false then require("weld.copilot").dismiss() end
  list.explicit = opts.explicit ~= false
  list.index = item and index or nil
  menu.select(list.index)

  docs_timer:stop()
  docs_timer:start(menu.docs_open() and 50 or 200, 0, vim.schedule_wrap(function()
    if item then show_docs(item) else menu.close_docs() end
  end))
  if item then
    local id = list.ctx.id
    if prefetched ~= id then
      prefetched = id
      resolve(item, function() end)
    end
    prefetch_timer:stop()
    prefetch_timer:start(50, 0, vim.schedule_wrap(function()
      if list.items[list.index] == item then resolve(item, function() end) end
    end))
  end
  return true
end

local uploaded = {}
local function rank(now, found)
  local ids = vim.tbl_filter(function(id) return found[id] ~= nil end, now.sources)
  for _, id in ipairs(ids) do
    if uploaded[id] ~= found[id] then
      uploaded[id] = found[id]
      rust.complete_set(id, found[id])
    end
  end
  local row, col = cursor()
  local around = api.nvim_win_get_cursor(0)[1]
  local near = table.concat(api.nvim_buf_get_lines(0, math.max(0, around - 30), around + 30, false), "\n")
  if #near >= 10000 then near = "" end
  local items = vim.tbl_map(function(match)
    return found[ids[match[1]]][match[2]]
  end, rust.complete_rank(line_at(row), col, ids, near, MAX_ITEMS))
  if not now.web then return items end
  return vim.tbl_filter(function(item) return web.matches(item, now.line, now.start, now.col) end, items)
end

show_list = function(now, found)
  local old = list.ctx
  if not old or old.id ~= now.id then
    list.undo, list.explicit, resolved = nil, false, {}
  end
  if not old or old.start ~= now.start or old.col ~= now.col then list.explicit = false end
  local previous = list.items[list.index]
  quietly(undo_preview)
  list.ctx, list.items = now, rank(now, found)
  loading_timer:stop()
  if #list.items == 0 then
    list.index, forced = nil, false
    menu.close()
    return
  end
  list.index = nil
  menu.draw(now, list.items, forced or now.mode == "default" or fn.getcmdtype() == ":")

  local ready = on_show
  on_show = nil
  if ready then ready() end
  if list.ctx ~= now then return end

  local kept
  if list.explicit and previous then
    for i = 1, math.min(10, #list.items) do
      if list.items[i].label == previous.label and list.items[i].source == previous.source then kept = i break end
    end
  end
  if kept then
    select(kept)
  elseif now.select then
    select(now.select)
  else
    select(now.mode == "default" and 1 or nil, { insert = false, explicit = false })
  end
end

hide_list = function()
  loading_timer:stop()
  docs_timer:stop()
  prefetch_timer:stop()
  list.ctx, list.items, list.index = nil, {}, nil
  forced = false
  menu.close()
end

local function hide()
  on_show = nil
  if not ctx then return end
  ctx = nil
  cancel_request()
  hide_list()
end

-- Triggers -------------------------------------------------------------------

--- opts: kind = "keyword" | "character" | "manual", char, select, force, quiet
local function show(opts)
  if fn.pumvisible() == 1 or not enabled() then return hide() end
  local row, col = cursor()
  local current = mode()
  if not opts.force and ctx and ctx.mode == current and ctx.row == row and ctx.col == col then return end
  if not ctx then next_id = next_id + 1 end
  local line = line_at(row)
  local from = rust.complete_keyword(line, col)
  local in_web = current == "default" and web.lang() ~= nil
  if in_web and opts.kind ~= "manual" and web.quiet(line:sub(from + 1, col)) then return hide() end
  ctx = {
    id = next_id, mode = current, buf = api.nvim_get_current_buf(), row = row, col = col, line = line, start = from,
    sources = ctx and ctx.sources or source_ids(), trigger = { kind = opts.kind, char = opts.char }, select = opts.select,
    web = in_web,
  }
  if opts.quiet then return end
  list.undo = nil
  complete(ctx)
  if opts.kind == "manual" then
    local now = ctx
    loading_timer:start(500, 0, vim.schedule_wrap(function()
      if ctx ~= now or #list.items > 0 then return end
      menu.select(nil)
      menu.draw(now, { { label = "Loading...", kind = Kind.Function, loading = true } }, true)
    end))
  end
end

local function char_added(char)
  if web.lang() then
    -- What was typed last may be a closing pair, after the cursor
    if web.typed(char) or char_before_cursor() ~= char then return hide() end
    if ctx and char:match("%d") then return show({ kind = "keyword" }) end
  end
  if is_trigger(char) then
    ctx = nil
    show({ kind = "character", char = char })
  elseif is_keyword(char) then
    if list.undo then ctx = nil end
    show({ kind = "keyword" })
  else
    hide()
  end
end

--- `last` is what happened just before the backspace: "enter" (insert mode) or "accept".
local function cursor_moved(entered, backspace, last)
  if not entered and own == snapshot() then
    if ctx then
      if list.undo then ctx = nil end
      show({ kind = "keyword", quiet = true })
    end
    return
  end
  local row, col = cursor()
  local char = char_before_cursor()
  local inside = ctx and row == ctx.row and col <= ctx.col
    and (col > ctx.start or (col == ctx.start and (is_trigger(char) or (ctx.web and col == ctx.col))))
  if inside then
    show({ kind = "keyword" })
  elseif entered and is_trigger(char, true) then
    ctx = nil
    show({ kind = "character", char = char })
  elseif is_keyword(char) and ctx and col == ctx.start - 1 then
    ctx = nil
    show({ kind = "keyword" })
  elseif backspace and last and is_keyword(char) then
    show({ kind = "keyword" })
  else
    hide()
  end
end

local accepted = false

local function insert_events(group)
  local typed, erased, last = "", false, nil
  local erase = { [vim.keycode("<BS>")] = true, [vim.keycode("<C-h>")] = true }
  local interrupt = vim.keycode("<C-c>")
  local function on(events, callback)
    api.nvim_create_autocmd(events, { group = group, callback = callback })
  end
  local function leave()
    vim.schedule(function()
      if api.nvim_get_mode().mode:match("[is]") then return end
      typed = ""
      hide()
    end)
  end

  vim.on_key(function(key)
    erased = erase[key] or false
    if key == interrupt then leave() end
  end, api.nvim_create_namespace("weld_completion_keys"))
  on("InsertCharPre", function() typed = vim.v.char end)
  on("TextChangedI", function()
    if not enabled() then return end
    local char = typed
    typed = ""
    if char ~= "" then char_added(char) end
  end)
  on({ "CursorMoved", "CursorMovedI", "InsertEnter" }, function(event)
    if event.event == "CursorMoved" and not (ctx and api.nvim_get_mode().mode == "v" and vim.snippet.active()) then return end
    local entered = event.event == "InsertEnter"
    local backspace, before = not entered and erased, last
    erased = false
    last = accepted and "accept" or entered and "enter" or nil
    accepted = false
    -- The keyword typed is handled by TextChangedI, which comes next.
    if typed == "" and enabled() then cursor_moved(entered, backspace, before) end
  end)
  on("InsertLeave", function() erased, accepted, last = false, false, nil end)
  on({ "ModeChanged", "BufLeave" }, leave)
  on("CompleteChanged", vim.schedule_wrap(function()
    if fn.pumvisible() == 1 then hide() end
  end))
  on({ "CursorMovedI", "WinScrolled", "WinResized" }, menu.position)
end

local function cmdline_events(group)
  local moved_at, pending = 0, nil
  vim.on_key(function(raw, typed)
    if api.nvim_get_mode().mode ~= "c" or typed == "" then return end
    local key = fn.keytrans(typed)
    if key:match("^<.*>$") and raw ~= " " then return end
    moved_at = uv.hrtime()
    local queued = pending ~= nil
    pending = raw
    if queued then return end
    vim.schedule(function()
      local char = pending
      pending = nil
      if api.nvim_get_mode().mode == "c" then char_added(char) end
    end)
  end, api.nvim_create_namespace("weld_completion_cmdline"))
  api.nvim_create_autocmd("CursorMovedC", { group = group, callback = function()
    if api.nvim_get_mode().mode ~= "c" then return end
    if pending then return end
    -- Mappings move the cursor several times in a row; only the last position matters.
    local now = uv.hrtime()
    local burst = now - moved_at < 2e6
    moved_at = now
    if not burst then cursor_moved(false, false) end
  end })
  api.nvim_create_autocmd("CmdlineLeave", { group = group, callback = hide })
end

-- Accept ---------------------------------------------------------------------

local NO_BRACKETS = {}
for ft in ("sql ruby perl lisp scheme clojure prolog vb elixir smalltalk applescript elm rust nu cpp fennel janet ps1 racket objc objcpp"):gmatch("%S+") do
  NO_BRACKETS[ft] = true
end
local BRACKETS = {}
for ft in ("haskell fsharp ocaml erlang tcl nix helm lean shell sh bash fish zsh powershell make"):gmatch("%S+") do
  BRACKETS[ft] = { " ", "" }
end
for ft in ("wl wolfram mma mathematica context"):gmatch("%S+") do BRACKETS[ft] = { "[", "]" } end
for ft in ("tex plaintex"):gmatch("%S+") do BRACKETS[ft] = { "{", "}" } end
-- Lines where a function is named, not called.
local NOT_A_CALL = { python = { "^%s*import%s", "^%s*from%s", "^%s*except%s" } }
for ft in ("css scss less html"):gmatch("%S+") do NOT_A_CALL[ft] = { "[%w_-]*::?[%w-]*$" } end
for ft in ("javascript javascriptreact typescript typescriptreact svelte"):gmatch("%S+") do
  NOT_A_CALL[ft] = { "^%s*import%s" }
end

local function wants_brackets(now, ft)
  if NO_BRACKETS[ft] then return false end
  local before = now.line:sub(1, now.col)
  for _, pattern in ipairs(NOT_A_CALL[ft] or {}) do
    if before:find(pattern) then return false end
  end
  return true
end

--- Adds the call brackets to `edit`. Returns how far to move the cursor, and whether only the server's
--- semantic tokens can tell if this is a function.
local function add_brackets(now, item, edit)
  local ft = vim.bo.filetype
  local open, close = unpack(BRACKETS[ft] or { "(", ")" })
  if now.mode ~= "default" or now.web then return 0, false end
  local callable = item.kind == Kind.Function or item.kind == Kind.Method
  local after = edit.range["end"]
  if line_at(after.line + 1):sub(after.character + 1, after.character + 1) == open then return callable and 1 or 0, false end
  if open ~= " " and edit.newText:find(open, 1, true) then return 0, false end
  local by_tokens_only = ft == "typescriptreact" or ft == "javascriptreact" or ft == "vue"
  if not callable or by_tokens_only or not wants_brackets(now, ft) then return 0, true end
  if item.insertTextFormat == Snippet then
    local last = 0
    for index in edit.newText:gmatch("%${?(%d+)") do last = math.max(last, tonumber(index)) end
    edit.newText = ("%s%s$%d%s"):format(edit.newText, open, last + 1, close)
  else
    edit.newText = edit.newText .. open .. close
  end
  return -#close, false
end

local tokens -- { row, col, check, timer } while waiting for the tokens of an accepted item

local function brackets_by_tokens(now, item, edit, done)
  local ft = vim.bo.filetype
  local client = item.client_id and vim.lsp.get_client_by_id(item.client_id)
  if ft == "java" or not client or not client.server_capabilities.semanticTokensProvider or not wants_brackets(now, ft) then return end
  local ok, highlighter = pcall(function()
    return require("vim.lsp._capability").all.semantic_tokens.active[now.buf]
  end)
  if not ok or not highlighter then return end
  local open, close = unpack(BRACKETS[ft] or { "(", ")" })
  local row, col = cursor()
  local at = edit.range.start.character + #edit.newText
  local waiting = {}
  tokens = waiting
  function waiting.finish(added)
    if tokens == waiting then tokens = nil end
    if added then done() end
  end
  function waiting.check(token)
    local now_row, now_col = cursor()
    if now_row ~= row or now_col ~= col then return waiting.finish() end
    if (token.type ~= "function" and token.type ~= "method") or token.line ~= row - 1
      or col < token.start_col or col > token.end_col then
      return
    end
    api.nvim_buf_set_text(0, row - 1, at, row - 1, at, { open .. close })
    set_cursor(row, at + #open)
    waiting.finish(true)
  end
  highlighter:send_request()
  for _, token in ipairs(vim.lsp.semantic_tokens.get_at_pos(0, row - 1, col - 1) or {}) do
    if tokens ~= waiting then return end
    waiting.check(token)
  end
  vim.defer_fn(waiting.finish, 400)
end

local function show_on_trigger()
  local char = char_before_cursor()
  if is_trigger(char, true) then show({ kind = "character", char = char }) end
end

local function write(now, item)
  local edit = item_edit(item)
  local enc = encoding(item)
  local extra = vim.tbl_map(function(other) return to_bytes(other, enc) end, item.additionalTextEdits or {})
  local as_snippet = item.insertTextFormat == Snippet
  -- One undo step for the completion, apart from what was typed before it.
  if now.mode == "default" and not as_snippet then vim.o.undolevels = vim.o.undolevels end
  if as_snippet and item.kind ~= Kind.Snippet then
    local parsed = sources.parse_snippet(edit.newText)
    local nodes = parsed and parsed.data.children or {}
    if #nodes == 1 and nodes[1].type == vim.lsp._snippet_grammar.NodeType.Text and not tostring(parsed):find("\n") then
      as_snippet, item.insertTextFormat, edit.newText = false, nil, tostring(parsed)
    end
  end
  local offset, ask_tokens = add_brackets(now, item, edit)
  if as_snippet then
    apply({ range = edit.range, newText = "" }, extra)
    require("weld.snippets").expand(edit.newText)
  else
    local row, col = end_of(edit, extra)
    apply(edit, extra)
    if now.mode == "cmdline" then return end
    set_cursor(row, col)
    if offset ~= 0 then
      api.nvim_feedkeys(vim.keycode(("<C-g>U" .. (offset > 0 and "<Right>" or "<Left>")):rep(math.abs(offset))), "in", false)
    end
  end
  if ask_tokens then brackets_by_tokens(now, item, edit, show_on_trigger) end
end

local function accept(index, done)
  local item, now = list.items[index or list.index], list.ctx
  if not item or not now then return false end
  undo_preview()
  hide()
  local finished = false
  local function finish(full)
    if finished then return end
    finished = true
    if mode() ~= now.mode or api.nvim_get_current_buf() ~= now.buf or (now.mode == "default" and fn.mode() ~= "i") then return end
    full = vim.deepcopy(full)
    write(now, full)
    rust.complete_access(frecency, item)
    local client = full.command and full.client_id and vim.lsp.get_client_by_id(full.client_id)
    if client then client:exec_cmd(full.command, { bufnr = now.buf }) end
    show_on_trigger()
    accepted = true
    if done then done() end
  end
  resolve(item, finish)
  if not finished then vim.defer_fn(function() finish(item) end, RESOLVE_MS) end
  return true
end

-- Keys -----------------------------------------------------------------------
-- An action answers whether it applies; the work itself is scheduled, mappings here are <expr>.

local function when(check, run)
  return function()
    if not check() then return false end
    vim.schedule(run)
    return true
  end
end

local function step(count)
  return when(menu.is_open, function()
    if #list.items == 0 then return end
    local index = list.index
    if not index then
      index = count > 0 and 1 or #list.items
    else
      -- Past either end nothing is selected, so the typed text comes back before wrapping around.
      index = index + count
      if index < 1 or index > #list.items then index = nil end
    end
    select(index)
  end)
end

local function force_show(index, ready)
  forced = true
  show({ kind = "manual", force = true, select = index })
  if ctx then on_show = ready end
end

local function open_or_accept(index)
  return function()
    if #list.items == 1 then
      vim.schedule(function() accept(1) end)
      return true
    end
    return when(function() return not menu.is_open() end, function()
      force_show(index, function()
        if #list.items == 1 then accept(1) end
      end)
    end)()
  end
end

local function jump(direction)
  return when(function() return vim.snippet.active({ direction = direction }) end, function() vim.snippet.jump(direction) end)
end

local function scroll(count)
  return when(menu.docs_open, function() menu.scroll_docs(count) end)
end

local actions
actions = {
  accept = when(function() return menu.is_open() and list.index ~= nil end, function() accept() end),
  accept_first = when(menu.is_open, function() accept(list.index or 1) end),
  cancel = when(menu.is_open, function()
    quietly(undo_preview)
    hide()
  end),
  hide = when(menu.is_open, hide),
  show = when(function() return not menu.is_open() end, function() force_show() end),
  toggle_docs = when(function() return menu.docs_open() or list.items[list.index] ~= nil end, function()
    docs_timer:stop()
    if menu.docs_open() then menu.close_docs() else show_docs(list.items[list.index]) end
  end),
  next = step(1), prev = step(-1),
  docs_up = scroll(-4), docs_down = scroll(4),
  snippet_next = jump(1), snippet_prev = jump(-1),
  copilot = function()
    if not require("weld.copilot").accept() then return false end
    if menu.is_open() then vim.schedule(hide) end
    return true
  end,
  web_accept = function()
    if not web.lang() or not menu.is_open() then return false end
    return actions.copilot() or actions.accept()
  end,
  open_first = open_or_accept(1), open_last = open_or_accept(-1),
}

-- { key, actions, description, fallback }: "key" sends the key when nothing applied, "mapping" only runs another mapping.
local INSERT = {
  { "<C-Space>", { "show", "toggle_docs" }, "Show, toggle documentation" },
  { "<C-e>", { "cancel" }, "Cancel", "key" },
  { "<CR>", { "accept" }, "Accept", "key" },
  { "<C-y>", { "accept_first" }, "Select and accept" },
  { "<Tab>", { "web_accept", "snippet_next", "copilot" }, "Next snippet stop, accept Copilot", "key" },
  { "<S-Tab>", { "snippet_prev" }, "Previous snippet stop", "key" },
  { "<Up>", { "prev" }, "Previous item", "key" },
  { "<Down>", { "next" }, "Next item", "key" },
  { "<C-p>", { "prev" }, "Previous item", "mapping" },
  { "<C-n>", { "next" }, "Next item", "mapping" },
  { "<C-b>", { "docs_up" }, "Scroll documentation up", "key" },
  { "<C-f>", { "docs_down" }, "Scroll documentation down", "key" },
}
local CMDLINE = {
  { "<Tab>", { "open_first", "next" }, "Show and insert, next item" },
  { "<S-Tab>", { "open_last", "prev" }, "Show and insert last, previous item" },
  { "<C-Space>", { "show" }, "Show", "key" },
  { "<C-n>", { "next" }, "Next item", "key" },
  { "<C-p>", { "prev" }, "Previous item", "key" },
  { "<C-y>", { "accept_first" }, "Select and accept", "key" },
  { "<C-e>", { "cancel" }, "Cancel", "key" },
  { "<End>", { "hide" }, "Hide", "key" },
}

local function find_mapping(maps, raw)
  for _, map in ipairs(maps) do
    if vim.keycode(map.lhs) == raw and not vim.startswith(map.desc or "", DESC) then return map end
  end
end

--- Run what the key did before the completion took it.
local function fallback(map, raw, mapping_only)
  if not map then return mapping_only and "" or raw end
  if map.callback then
    if map.expr ~= 1 then
      vim.schedule(map.callback)
      return ""
    end
    local keys = map.callback() or ""
    return map.replace_keycodes == 1 and vim.keycode(keys) or keys
  end
  if map.expr == 1 then return vim.keycode(tostring(api.nvim_eval(vim.keycode(map.rhs)))) end
  return vim.keycode(map.rhs or "")
end

local function map_key(map_mode, spec, buf)
  local key, names, desc, rest = unpack(spec)
  local raw = vim.keycode(key)
  local shadowed = buf and find_mapping(api.nvim_buf_get_keymap(buf, map_mode), raw)
  vim.keymap.set(map_mode, key, function()
    if map_mode == "c" or enabled() then
      for _, name in ipairs(names) do
        if (map_mode ~= "s" or name:match("^snippet")) and actions[name]() then return "" end
      end
      if not rest then return "" end
    end
    return fallback(shadowed or find_mapping(api.nvim_get_keymap(map_mode), raw), raw, rest == "mapping")
  end, { expr = true, replace_keycodes = false, silent = map_mode ~= "c", buffer = buf, desc = DESC .. desc })
end

local function map_buffer(buf)
  for _, map in ipairs(api.nvim_buf_get_keymap(buf, "i")) do
    if vim.startswith(map.desc or "", DESC) then return end
  end
  for _, spec in ipairs(INSERT) do
    map_key("i", spec, buf)
    if vim.iter(spec[2]):any(function(name) return name:match("^snippet") end) then map_key("s", spec, buf) end
  end
end

-- Setup ----------------------------------------------------------------------

function M.is_open()
  return menu.is_open()
end

function M.setup()
  local group = api.nvim_create_augroup("WeldCompletion", { clear = true })
  menu.highlights()
  vim.keymap.set({ "i", "n", "x", "s", "c", "t" }, DOT_REPEAT, function()
    return api.nvim_get_mode().mode:match("i") and "<C-x><C-z>" or ""
  end, { expr = true, silent = true })
  for _, spec in ipairs(CMDLINE) do map_key("c", spec) end

  api.nvim_create_autocmd("InsertEnter", { group = group, callback = function(event)
    if enabled() then map_buffer(event.buf) end
  end })
  api.nvim_create_autocmd({ "InsertEnter", "CmdlineEnter" }, { group = group, once = true, callback = function()
    rust.complete_frecency(frecency)
    require("weld.native").load().snippets_preload(require("weld.snippets").get_dirs())
  end })
  api.nvim_create_autocmd("LspTokenUpdate", { group = group, callback = vim.schedule_wrap(function(event)
    if tokens then tokens.check(event.data.token) end
  end) })
  insert_events(group)
  cmdline_events(group)

  vim.lsp.commands["editor.action.triggerSuggest"] = function() show({ kind = "manual" }) end
  -- The signature float follows the cursor by itself.
  vim.lsp.commands["editor.action.triggerParameterHints"] = function() end
  vim.lsp.config("*", { capabilities = { textDocument = { completion = {
    completionItem = {
      snippetSupport = true, commitCharactersSupport = false, documentationFormat = { "markdown", "plaintext" },
      deprecatedSupport = true, preselectSupport = false, tagSupport = { valueSet = { 1 } }, insertReplaceSupport = true,
      resolveSupport = { properties = { "documentation", "detail", "additionalTextEdits", "command", "data" } },
      insertTextModeSupport = { valueSet = { 1 } }, labelDetailsSupport = true,
    },
    completionList = { itemDefaults = { "commitCharacters", "editRange", "insertTextFormat", "insertTextMode", "data" } },
    contextSupport = true, insertTextMode = 1,
  } } } })
end

return M
