-- Project-wide search and replace in an editable buffer, over the Rust engine.
-- Derived from grug-far.nvim (MIT, Stephan Badragan); the region highlighter there comes from
-- trouble.nvim (Apache-2.0, folke).
local bridge = require("weld.bridge")

local M = {}

local api = vim.api
local fn = vim.fn
local uv = vim.uv

local NS = api.nvim_create_namespace("weld_replace_inputs")
-- Result lines and file headers; the extmark id finds the location in `s.locs`.
local NS_LOC = api.nvim_create_namespace("weld_replace_locations")
local NS_RESULT = api.nvim_create_namespace("weld_replace_results")
local NS_MATCH = api.nvim_create_namespace("weld_replace_match")
local NS_RANGE = api.nvim_create_namespace("weld_replace_range")

local DEBOUNCE_MS = 500
local MIN_SEARCH_CHARS = 2
local MAX_MATCHES = 2000
local MAX_LINE = 1000
local MAX_HISTORY_LINES = 10000
local DIFF_SEPARATOR = " "
local LONG_LINE = " ... (very long line, trimmed to " .. MAX_LINE .. " chars)"

local INPUTS = {
  { name = "search", label = "Search", icon = " ", lang = "regex", hint = [[e.g. foo   foo([a-z0-9]*)   fun\(]] },
  { name = "replacement", label = "Replace", icon = " ", hint = "e.g. bar   ${1}_foo   $$MY_ENV_VAR " },
  {
    name = "filesFilter",
    label = "Files Filter",
    icon = " ",
    lang = "gitignore",
    trim = true,
    hint = "e.g. *.lua   *.{css,js}   **/docs/*.md   (specify one per line)",
  },
  {
    name = "flags",
    label = "Flags",
    icon = "󰮚 ",
    lang = "bash",
    trim = true,
    hint = "e.g. --help --ignore-case (-i) --replace= (empty replace) --multiline (-U)",
  },
  {
    name = "paths",
    label = "Paths",
    icon = " ",
    lang = "bash",
    trim = true,
    hint = [[e.g. /foo/bar   ../   ./hello\ world/   ./src/foo.lua   ~/.config]],
  },
}

local STATUS_ICONS = {
  error = " ",
  success = "󰗡 ",
  progress = "󱑋 ",
  ready = "󱩾 ",
}

local SIGNS = {
  changed = { sign_text = "┃", sign_hl_group = "GrugFarResultsChangeIndicator" },
  removed = { sign_text = "▒", sign_hl_group = "GrugFarResultsRemoveIndicator" },
  added = { sign_text = "▒", sign_hl_group = "GrugFarResultsAddIndicator" },
  separator = { sign_text = "┊", sign_hl_group = "GrugFarResultsDiffSeparatorIndicator" },
}

local HIGHLIGHTS = {
  GrugFarHelpHeader = "ModeMsg",
  GrugFarHelpHeaderKey = "Identifier",
  GrugFarHelpWinHeader = "Title",
  GrugFarHelpWinActionPrefix = "Title",
  GrugFarHelpWinActionText = "ModeMsg",
  GrugFarHelpWinActionKey = "Identifier",
  GrugFarHelpWinActionDescription = "NormalFloat",
  GrugFarInputLabel = "Title",
  GrugFarInputPlaceholder = "Comment",
  GrugFarResultsHeader = "Comment",
  GrugFarResultsStats = "Comment",
  GrugFarResultsActionMessage = "ModeMsg",
  GrugFarResultsMatch = "DiffText",
  GrugFarResultsMatchAdded = "DiffAdd",
  GrugFarResultsMatchRemoved = "DiffDelete",
  GrugFarResultsPath = "Underlined",
  GrugFarResultsLineNr = "LineNr",
  GrugFarResultsCursorLineNo = "CursorLineNr",
  GrugFarResultsDiffSeparatorIndicator = "Normal",
  GrugFarResultsCmdHeader = "Underlined",
  GrugFarResultsNumberLabel = "Identifier",
  GrugFarResultsLongLineStr = "Comment",
  GrugFarVisualBufrange = "Visual",
  GrugFarCurrentMatch = "DiffText",
}

-- Evaluate the replacement input for each match, instead of using it as text.
local INTERPRETERS = {
  lua = {
    lang = "lua",
    hint = 'e.g. if vim.startsWith(match, "use")   then return "employ" .. match   else return match end',
    compile = function(script)
      local chunk, err = loadstring("local match = ...; " .. script, "Replace")
      return chunk, err and "Replace [lua]\n" .. err
    end,
  },
  vimscript = {
    lang = "vim",
    hint = 'e.g. return "bob_" .. match',
    compile = function(script)
      local ok, err = pcall(
        api.nvim_exec2,
        "function! WeldReplaceEval(match)\nlet match = a:match | " .. script .. "\nendfunction",
        {}
      )
      return ok and fn.WeldReplaceEval or nil, not ok and "Replace [vimscript]:\n" .. err or nil
    end,
  },
}
local NEXT_INTERPRETER = { default = "lua", lua = "vimscript", vimscript = "default" }

local sessions = {}

local function notify(message, level)
  vim.notify("grug-far: " .. message, level or vim.log.levels.INFO)
end

local function win_of(s)
  return fn.bufwinid(s.buf)
end

local function absolute(s, filename)
  return vim.fs.normalize(vim.fs.joinpath(vim.startswith(filename, "/") and "" or s.cwd, filename))
end

local function loaded_buffer(path)
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if api.nvim_buf_get_name(buf) == path then
      return buf
    end
  end
end

---------------------------------------------------------------------------------------------------
-- Tree-sitter over parts of a buffer
---------------------------------------------------------------------------------------------------

local TSHighlighter = vim.treesitter.highlighter
-- buf -> key -> { highlighter, parser, enabled, fixed, regions }
local ts_cache = {}
local ts_ready = false

local function ts_setup()
  if ts_ready then
    return
  end
  ts_ready = true
  local function each(buf, callback)
    for _, entry in pairs(ts_cache[buf] or {}) do
      if entry.enabled then
        TSHighlighter.active[buf] = entry.highlighter
        pcall(callback, entry.highlighter)
      end
    end
    TSHighlighter.active[buf] = nil
  end
  api.nvim_set_decoration_provider(api.nvim_create_namespace("weld_replace_treesitter"), {
    on_win = function(_, win, buf, top, bottom)
      if not ts_cache[buf] then
        return false
      end
      each(buf, function(highlighter)
        if not highlighter.parsing then
          highlighter.parsing = nil
            == highlighter.tree:parse({ top, bottom + 1 }, function(_, trees)
              if trees and highlighter.parsing then
                highlighter.parsing = false
                api.nvim__redraw({ buf = buf, valid = false, flush = false })
              end
            end)
        end
        TSHighlighter._on_win("win", win, buf, top, bottom)
      end)
    end,
    on_range = function(_, win, buf, ...)
      local range = { ... }
      each(buf, function()
        TSHighlighter._on_range("range", win, buf, unpack(range))
      end)
    end,
  })
end

--- Drop the highlighting of the results, and of the inputs with `inputs_too`.
local function ts_clear(buf, inputs_too)
  for key, entry in pairs(ts_cache[buf] or {}) do
    if inputs_too or not entry.fixed then
      entry.highlighter:destroy()
      entry.parser:destroy()
      ts_cache[buf][key] = nil
    end
  end
  if inputs_too then
    ts_cache[buf] = nil
  end
end

--- `input` names the input the regions belong to; without it they are results.
local function ts_attach(buf, lang, regions, input)
  ts_setup()
  lang = lang == "markdown" and "markdown_inline" or lang
  ts_cache[buf] = ts_cache[buf] or {}
  local key = input and lang .. ":" .. input or lang
  local entry = ts_cache[buf][key]
  if input and entry and vim.deep_equal(entry.regions, regions) then
    return
  end
  if not entry then
    local ok, parser = pcall(vim.treesitter.get_parser, buf, lang)
    if not ok or not parser then
      return
    end
    parser:set_included_regions(regions)
    entry = { parser = parser, highlighter = TSHighlighter.new(parser), fixed = input ~= nil }
    ts_cache[buf][key] = entry
  end
  entry.enabled = true
  entry.regions = regions
  entry.parser:set_included_regions(regions)
end

---------------------------------------------------------------------------------------------------
-- Inputs
---------------------------------------------------------------------------------------------------

local function mark_row(s, name)
  local id = s.marks[name]
  return id and api.nvim_buf_get_extmark_by_id(s.buf, NS, id, {})[1]
end

--- 0-based row of the first line below the inputs.
local function header_row(s)
  return mark_row(s, "header") or 0
end

--- 0-based first row of input `i` and the row after it.
local function input_rows(s, i)
  return mark_row(s, INPUTS[i].name), mark_row(s, INPUTS[i + 1] and INPUTS[i + 1].name or "header")
end

local function input_lines(s, i)
  local first, stop = input_rows(s, i)
  return first and stop and api.nvim_buf_get_lines(s.buf, first, stop, false) or { "" }
end

local function input_values(s)
  local values = {}
  for i, input in ipairs(INPUTS) do
    local value = table.concat(input_lines(s, i), "\n")
    values[input.name] = input.trim and vim.trim(value) or value
  end
  return values
end

local function fill_input(s, i, value)
  local row = mark_row(s, INPUTS[i].name)
  if row then
    local lines = vim.split(value, "\n")
    -- Insert, then delete the last old line: that moves the mark of the next input down.
    api.nvim_buf_set_lines(s.buf, row, row + #input_lines(s, i) - 1, true, lines)
    api.nvim_buf_set_lines(s.buf, row + #lines, row + #lines + 1, true, {})
  end
end

local function fill_inputs(s, values)
  for i = #INPUTS, 1, -1 do
    fill_input(s, i, values[INPUTS[i].name] or "")
  end
end

local function input_at(s, row)
  for i = 1, #INPUTS do
    local first, stop = input_rows(s, i)
    if first and stop and row >= first and row < stop then
      return { index = i, first = first, last = stop - 1, value = table.concat(input_lines(s, i), "\n") }
    end
  end
end

local function goto_input(s, step)
  local win = win_of(s)
  local current = input_at(s, api.nvim_win_get_cursor(win)[1] - 1)
  local index = step == 0 and 1
    or current and (current.index + step - 1) % #INPUTS + 1
    or (step > 0 and 1 or #INPUTS)
  pcall(api.nvim_win_set_cursor, win, { mark_row(s, INPUTS[index].name) + 1, 0 })
end

local function key_label(key)
  local localleader, leader = vim.g.maplocalleader, vim.g.mapleader
  return (key:gsub("<localleader>", localleader == " " and "<SPC>" or localleader or "\\")
    :gsub("<leader>", leader == " " and "<SPC>" or leader or "\\"))
end

--- One line of `text key` pairs, as many as fit.
local function keys_line(s, actions)
  local room = api.nvim_win_get_width(win_of(s)) - 6
  local width, line = 0, {}
  for i, action in ipairs(actions) do
    local key = key_label(action.key)
    width = width + #action.text + #key + 4 + (i > 1 and 3 or 0)
    if i > 1 and width > room then
      line[#line + 1] = { " ..." }
      break
    end
    if i > 1 then
      line[#line + 1] = { "   " }
    end
    line[#line + 1] = { " " .. action.text .. " ", "GrugFarHelpHeader" }
    line[#line + 1] = { key, "GrugFarHelpHeaderKey" }
  end
  return line
end

local function render_header(s)
  local engine = s.interpreter and "ripgrep | " .. s.interpreter or "ripgrep"
  local lines = {
    { { "", "Normal" } },
    {
      {
        " " .. STATUS_ICONS[s.status or "ready"] .. " ⟪ " .. engine .. " "
          .. (s.interpreter and "- normal mode search " or "") .. "⟫" .. ("─"):rep(400),
        "GrugFarResultsHeader",
      },
    },
  }
  local info = {}
  if s.stats and s.stats.matches > 0 then
    info[1] = { (" %d matches in %d files "):format(s.stats.matches, s.stats.files), "GrugFarResultsStats" }
  end
  if s.message then
    info[#info + 1] = { "  " .. s.message, "GrugFarResultsActionMessage" }
  end
  if #info > 0 then
    lines[#lines + 1] = info
  end
  lines[#lines + 1] = { { "", "Normal" } }
  s.marks.header = api.nvim_buf_set_extmark(s.buf, NS, header_row(s), 0, {
    id = s.marks.header,
    virt_lines = lines,
    virt_lines_leftcol = true,
    virt_lines_above = true,
    right_gravity = false,
  })
end

local function render_input(s, i)
  local input = INPUTS[i]
  -- Not above the input before it, and at least one line long.
  local first = i == 1 and 0 or mark_row(s, INPUTS[i - 1].name) + 1
  if i > 1 then
    first = math.max(first, mark_row(s, input.name) or 0)
  end
  local _, stop = input_rows(s, i)
  if not stop or stop <= first then
    api.nvim_buf_set_lines(s.buf, first, first, false, { "" })
    stop = first + 1
  end
  local lines = api.nvim_buf_get_lines(s.buf, first, stop, false)

  local interpreter = input.name == "replacement" and INTERPRETERS[s.interpreter]
  local lang, hint = input.lang, input.hint
  local label = input.label
  if interpreter then
    lang, hint = interpreter.lang, interpreter.hint
    label = label .. " [" .. s.interpreter .. "]"
  end
  local virt_lines = i == 1 and { keys_line(s, M.actions), { { "" } } } or {}
  virt_lines[#virt_lines + 1] = { { " " .. input.icon .. label .. ":", "GrugFarInputLabel" } }
  s.marks[input.name] = api.nvim_buf_set_extmark(s.buf, NS, first, 0, {
    id = s.marks[input.name],
    virt_lines = virt_lines,
    virt_lines_leftcol = true,
    virt_lines_above = true,
    right_gravity = false,
  })
  if lang then
    local above = first > 0 and #api.nvim_buf_get_lines(s.buf, first - 1, first, false)[1] or 0
    ts_attach(s.buf, lang, { { { math.max(first - 1, 0), above, stop - 1, #lines[#lines] } } }, input.name)
  end

  local hint_mark = input.name .. "_hint"
  if #lines == 1 and lines[1] == "" then
    local room = api.nvim_win_get_width(win_of(s)) - 6
    s.marks[hint_mark] = api.nvim_buf_set_extmark(s.buf, NS, first, 0, {
      id = s.marks[hint_mark],
      virt_text = { { #hint > room and hint:sub(1, room) .. " ..." or hint, "GrugFarInputPlaceholder" } },
      virt_text_pos = "overlay",
    })
  elseif s.marks[hint_mark] then
    api.nvim_buf_del_extmark(s.buf, NS, s.marks[hint_mark])
    s.marks[hint_mark] = nil
  end
end

local function render(s)
  if win_of(s) == -1 then
    return
  end
  for i = 1, #INPUTS do
    render_input(s, i)
  end
  -- The results start below the inputs, on a line of their own.
  local first = math.max(mark_row(s, INPUTS[#INPUTS].name) + 1, mark_row(s, "header") or 0)
  if api.nvim_buf_line_count(s.buf) <= first then
    api.nvim_buf_set_lines(s.buf, first, first, false, { "" })
  end
  if mark_row(s, "header") ~= first then
    s.marks.header = api.nvim_buf_set_extmark(s.buf, NS, first, 0, { id = s.marks.header, right_gravity = false })
  end
  render_header(s)
end

--- Virtual lines above the first line are not scrolled into view: neovim/neovim#16166.
local function show_top(s)
  local win = win_of(s)
  if win ~= -1 and fn.screenpos(win, 1, 0).row ~= 0 then
    api.nvim_win_call(win, function()
      fn.winrestview({ topfill = 3 })
    end)
  end
end

---------------------------------------------------------------------------------------------------
-- Results
---------------------------------------------------------------------------------------------------

--- Change result lines without adding to what the user can undo separately.
local function set_result_lines(s, first, lines)
  local modifiable = vim.bo[s.buf].modifiable
  vim.bo[s.buf].modifiable = true
  -- Fails right after an undo.
  pcall(vim.cmd.undojoin)
  api.nvim_buf_set_lines(s.buf, first, -1, false, lines)
  vim.bo[s.buf].modifiable = modifiable
end

local function clear_results(s)
  s.locs = {}
  s.count = 0
  s.regions = {}
  s.current = nil
  ts_clear(s.buf)
  api.nvim_buf_clear_namespace(s.buf, NS_LOC, 0, -1)
  api.nvim_buf_clear_namespace(s.buf, NS_RESULT, 0, -1)
  set_result_lines(s, header_row(s), { "" })
end

--- Row at which more result text goes.
local function results_end(s)
  local count, header = api.nvim_buf_line_count(s.buf), header_row(s)
  return count == header + 1 and header or count
end

local function append_text(s, text, hl)
  local first = results_end(s)
  local lines = vim.split(text, "\n")
  set_result_lines(s, first, lines)
  for i, line in ipairs(lines) do
    api.nvim_buf_set_extmark(s.buf, NS_RESULT, first + i - 1, 0, { end_col = #line, hl_group = hl })
  end
end

local function number_label(width, lnum, current)
  local text = lnum and ("%" .. width .. "s "):format(lnum) or (" "):rep(width - 2) .. " " .. " "
  return { { text, current and "GrugFarResultsCursorLineNo" or "GrugFarResultsLineNr" } }
end

--- Split a matched block; positions in it become { line (0-based), col (0-based) }.
local function split_block(text)
  local lines = vim.split(text, "\n", { plain = true })
  local starts, at = {}, 0
  for i, line in ipairs(lines) do
    starts[i] = at
    at = at + #line + 1
    lines[i] = line:gsub("\r$", "")
  end
  return lines, function(offset)
    local line = #starts
    while starts[line] > offset do
      line = line - 1
    end
    return line - 1, math.min(offset - starts[line], #lines[line])
  end
end

--- The block with its replacements, and where those are in it.
local function replaced(block)
  local out, spans, last, length = {}, {}, 0, 0
  local function add(text)
    out[#out + 1] = text
    length = length + #text
  end
  for _, span in ipairs(block.spans) do
    add(block.text:sub(last + 1, span.start))
    spans[#spans + 1] = { start = length, stop = length + #span.replacement }
    add(span.replacement)
    last = span.stop
  end
  add(block.text:sub(last + 1))
  return table.concat(out), spans
end

-- Some filetypes are detected from the content; result files are not read for that.
local empty_buf

--- Append the results of `files` to the buffer.
local function append_files(s, files)
  local first = results_end(s)
  local lines = {}
  -- { row, col, opts } per namespace; locations also carry `loc`.
  local results, locations = {}, {}
  local filename, width, ft_lang

  local function separator(sign)
    results[#results + 1] = {
      #lines,
      0,
      vim.tbl_extend("error", {
        end_col = #DIFF_SEPARATOR,
        invalidate = true,
        virt_text = number_label(width),
        virt_text_pos = "inline",
      }, sign or {}),
    }
    lines[#lines + 1] = DIFF_SEPARATOR
  end

  local function emit(block, text, spans, opts)
    local split, position = split_block(text)
    local base = block.line + s.row_offset
    local marks = {}
    for i, span in ipairs(spans) do
      local line, col = position(span.start)
      local end_line, end_col = position(span.stop)
      marks[i] = { line = line, col = col, end_line = end_line, end_col = end_col }
    end
    for i, line in ipairs(split) do
      local row = #lines
      local shift = base + i - 1 == s.first_row and s.first_col or 0
      local loc = {
        filename = filename,
        lnum = base + i - 1,
        -- Only context lines have none.
        col = block.spans and (marks[1] and marks[1].col or 0) + shift + 1,
        end_col = marks[1] and marks[1].end_col + shift + 1,
        start_lnum = base,
        end_lnum = base + #split - 1,
        width = width,
        source = opts.source or line,
        submatches = opts.spans_in_source and {},
      }
      if #line > MAX_LINE then
        loc.full = line
        line = line:sub(1, MAX_LINE)
      end
      for _, mark in ipairs(marks) do
        if mark.line <= i - 1 and mark.end_line >= i - 1 then
          local from = mark.line == i - 1 and mark.col or 0
          local to = mark.end_line == i - 1 and mark.end_col or #line
          from, to = math.min(from, #line), math.min(to, #line)
          results[#results + 1] = { row, from, { end_col = to, hl_group = opts.hl } }
          if loc.submatches then
            table.insert(loc.submatches, { from + shift, to + shift })
          end
        end
      end
      if loc.full then
        results[#results + 1] = { row, #line, { end_col = #line + #LONG_LINE, hl_group = "GrugFarResultsLongLineStr" } }
        line = line .. LONG_LINE
      end
      loc.text = line
      lines[#lines + 1] = line
      if opts.counted and i == 1 then
        s.count = s.count + 1
        loc.count = s.count
        results[#results + 1] = {
          row,
          0,
          {
            end_col = #line,
            invalidate = true,
            virt_text = { { (" [%d]"):format(s.count), "GrugFarResultsNumberLabel" } },
            virt_text_pos = "right_align",
          },
        }
      end
      locations[#locations + 1] = {
        row,
        0,
        vim.tbl_extend("error", {
          end_col = #line,
          invalidate = true,
          virt_text = number_label(width, loc.lnum),
          virt_text_pos = "inline",
        }, opts.sign or {}),
        loc = loc,
      }
      if ft_lang then
        s.regions[ft_lang] = s.regions[ft_lang] or {}
        local groups = s.regions[ft_lang]
        local group = groups[#groups]
        -- Consecutive lines are parsed as one piece.
        if group and group.filename == filename and group.lnum == loc.lnum - 1 then
          group[1][3], group[1][4] = first + row, #line
        else
          group = { { first + row, 0, first + row, #line }, filename = filename }
          groups[#groups + 1] = group
        end
        group.lnum = loc.lnum
      end
    end
  end

  for _, file in ipairs(files) do
    filename = file.path == "" and s.range_file or vim.fs.normalize(file.path)
    if #lines > 0 or first > header_row(s) then
      lines[#lines + 1] = ""
    end
    local icon, icon_hl = require("weld.icons").file(filename)
    locations[#locations + 1] = {
      #lines,
      0,
      {
        end_col = #filename,
        invalidate = true,
        virt_text = { { icon .. "  ", icon_hl } },
        virt_text_pos = "inline",
      },
      loc = { filename = filename },
    }
    results[#results + 1] = { #lines, 0, { end_col = #filename, hl_group = "GrugFarResultsPath" } }
    lines[#lines + 1] = filename

    local last_line = file.blocks[#file.blocks].line + s.row_offset
    width = math.max(3, #tostring(last_line + select(2, file.blocks[#file.blocks].text:gsub("\n", ""))))
    if not (empty_buf and api.nvim_buf_is_valid(empty_buf)) then
      empty_buf = api.nvim_create_buf(false, true)
    end
    local ft = vim.filetype.match({ filename = filename, buf = empty_buf })
    ft_lang = ft and (vim.treesitter.language.get_lang(ft) or ft)

    local last, last_context
    for _, block in ipairs(file.blocks) do
      local stop = block.line + select(2, block.text:gsub("\n", ""))
      if s.replacing and last and last < block.line - 1 then
        separator(SIGNS.separator)
      elseif not s.replacing and not block.spans and last_context and last_context + 1 < block.line then
        separator()
      end
      last = stop
      last_context = not block.spans and block.line or nil
      if not block.spans then
        emit(block, block.text, {}, { sign = s.replacing and SIGNS.changed })
      elseif not s.replacing then
        emit(block, block.text, block.spans, { hl = "GrugFarResultsMatch", counted = true, spans_in_source = true })
      else
        emit(block, block.text, block.spans, {
          hl = "GrugFarResultsMatchRemoved",
          sign = SIGNS.removed,
          counted = true,
          spans_in_source = true,
        })
        local text, spans = replaced(block)
        emit(block, text, spans, {
          hl = "GrugFarResultsMatchAdded",
          sign = SIGNS.added,
          source = block.text:gsub("\r$", ""),
        })
      end
    end
  end

  set_result_lines(s, first, lines)
  for _, mark in ipairs(results) do
    mark[3].end_row = first + mark[1]
    api.nvim_buf_set_extmark(s.buf, NS_RESULT, first + mark[1], mark[2], mark[3])
  end
  for _, mark in ipairs(locations) do
    mark[3].end_row = first + mark[1]
    s.locs[api.nvim_buf_set_extmark(s.buf, NS_LOC, first + mark[1], 0, mark[3])] = mark.loc
  end
end

--- One language at a time: compiling the queries of a new one takes a while.
local function highlight_results(s)
  local regions = s.regions
  local lang, groups
  local function step()
    lang, groups = next(regions, lang)
    if lang and s.regions == regions and api.nvim_buf_is_valid(s.buf) then
      pcall(ts_attach, s.buf, lang, groups)
      vim.defer_fn(step, 1)
    end
  end
  step()
end

--- The location on a 0-based row, and its mark.
local function location_at(s, row)
  for _, mark in ipairs(api.nvim_buf_get_extmarks(s.buf, NS_LOC, { row, 0 }, { row, 0 }, { details = true })) do
    if not mark[4].invalid then
      return s.locs[mark[1]], mark
    end
  end
end

local function cursor_location(s)
  return location_at(s, api.nvim_win_get_cursor(win_of(s))[1] - 1)
end

--- Set a location mark again with other details.
local function update_mark(s, mark, changes)
  local details = vim.tbl_extend("force", mark[4], changes)
  details.ns_id = nil
  details.id = mark[1]
  pcall(api.nvim_buf_set_extmark, s.buf, NS_LOC, mark[2], mark[3], details)
end

--- { loc, line, mark } for the result lines in a range of rows, in order.
local function result_lines(s, first, last)
  local out = {}
  for _, mark in ipairs(api.nvim_buf_get_extmarks(s.buf, NS_LOC, { first, 0 }, { last, -1 }, { details = true })) do
    local loc = s.locs[mark[1]]
    local line = api.nvim_buf_get_lines(s.buf, mark[2], mark[2] + 1, false)[1]
    if loc and loc.text and line and not mark[4].invalid then
      out[#out + 1] = { loc = loc, line = line, mark = mark }
    end
  end
  return out
end

--- Sign on edited lines. With a replacement every line has a sign of its own.
local function mark_unsynced(s, first, last)
  if s.replacing then
    return
  end
  for _, item in ipairs(result_lines(s, first, last)) do
    local changed = item.line ~= item.loc.text
    update_mark(s, item.mark, {
      sign_text = changed and SIGNS.changed.sign_text or "",
      sign_hl_group = changed and SIGNS.changed.sign_hl_group or nil,
    })
  end
end

--- Give the line number under the cursor its own highlight.
local function mark_current(s)
  local row = api.nvim_win_get_cursor(win_of(s))[1] - 1
  if s.current and s.current.row == row then
    return
  end
  if s.current then
    local mark = api.nvim_buf_get_extmark_by_id(s.buf, NS_LOC, s.current.id, { details = true })
    if mark[1] and not mark[3].invalid then
      local label = number_label(s.current.loc.width, s.current.loc.lnum)
      update_mark(s, { s.current.id, unpack(mark) }, { virt_text = label })
    end
    s.current = nil
  end
  local loc, mark = location_at(s, row)
  if loc and loc.lnum then
    update_mark(s, mark, { virt_text = number_label(loc.width, loc.lnum, true) })
    s.current = { id = mark[1], row = row, loc = loc }
  end
end

---------------------------------------------------------------------------------------------------
-- Buffer ranges: `buffer-range=<file>:<row>:<col>-<row>:<col>` in the paths input
---------------------------------------------------------------------------------------------------

local RANGE_FORMAT = 'Invalid buffer range provided! Format is "buffer-range=<file_path>:<start_row>:<start_col>-<end_row>:<end_col>"'

local function split_paths(text)
  local paths = {}
  for path in text:gsub("\\ ", "\0"):gmatch("%S+") do
    paths[#paths + 1] = (path:gsub("%z", " "))
  end
  return paths
end

--- { file, buf, first, first_col, last, last_col, text }, rows 1-based.
local function buffer_range(s, paths)
  local spec = split_paths(paths)[1]
  if not spec or not vim.startswith(spec, "buffer-range=") then
    return
  end
  local file, first, first_col, last, last_col = spec:match("^buffer%-range=(.+):(%d+):(%d+)-(%d+):(-?%d+)$")
  if not file then
    return nil, RANGE_FORMAT
  end
  local buf = loaded_buffer(absolute(s, file))
  if not buf then
    return nil, "Invalid buffer range provided! No buffer exists for the given file name."
  end
  local count = api.nvim_buf_line_count(buf)
  local range = { file = file, buf = buf }
  range.first = math.max(1, math.min(tonumber(first), count))
  range.last = math.max(range.first, math.min(tonumber(last), count))
  local function line_length(row)
    return #api.nvim_buf_get_lines(buf, row - 1, row, true)[1]
  end
  range.first_col = math.min(tonumber(first_col), line_length(range.first))
  range.last_col = tonumber(last_col)
  if range.last_col < 0 or range.last_col > line_length(range.last) then
    range.last_col = line_length(range.last)
  end
  range.text = table.concat(
    api.nvim_buf_get_text(buf, range.first - 1, range.first_col, range.last - 1, range.last_col, {}),
    "\n"
  )
  return range
end

local function hide_range(s)
  if s.range_buf and api.nvim_buf_is_valid(s.range_buf) then
    api.nvim_buf_clear_namespace(s.range_buf, NS_RANGE, 0, -1)
  end
  s.range_buf = nil
end

--- Highlight the range in its own buffer while this one is focused.
local function show_range(s)
  hide_range(s)
  local range = buffer_range(s, input_values(s).paths)
  s.range_buf = range and range.buf
  if range then
    vim.hl.range(
      range.buf,
      NS_RANGE,
      "GrugFarVisualBufrange",
      { range.first - 1, range.first_col },
      { range.last - 1, range.last_col }
    )
  end
end

---------------------------------------------------------------------------------------------------
-- Search
---------------------------------------------------------------------------------------------------

local function buffer_paths()
  local paths = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if vim.bo[buf].buftype == "" and vim.bo[buf].buflisted then
      paths[#paths + 1] = api.nvim_buf_get_name(buf)
    end
  end
  return paths
end

-- `<name>` in the paths input.
local PATH_PROVIDERS = {
  buflist = buffer_paths,
  ["buflist-cwd"] = function(s)
    return vim.tbl_filter(function(path)
      return vim.fs.relpath(s.cwd, path) ~= nil
    end, buffer_paths())
  end,
  qflist = function()
    return vim.tbl_map(function(item)
      return api.nvim_buf_get_name(item.bufnr)
    end, fn.getqflist())
  end,
  loclist = function(s)
    return vim.tbl_map(function(item)
      return api.nvim_buf_get_name(item.bufnr)
    end, fn.getloclist(s.prev_win))
  end,
}

local function search_paths(s, text)
  local paths = {}
  for _, path in ipairs(split_paths(text)) do
    local provider = PATH_PROVIDERS[path:match("^<(.+)>$")]
    for _, item in ipairs(provider and provider(s) or { path }) do
      if item ~= "" then
        item = vim.startswith(item, ".") and item or vim.fs.normalize(item)
        paths[#paths + 1] = vim.fs.relpath(s.cwd, item) or item
      end
    end
  end
  return fn.uniq(fn.sort(paths))
end

local function flag_list(inputs)
  return vim.split(inputs.flags, "%s+", { trimempty = true })
end

--- Options for the Rust engine, and the buffer range to search if there is one.
local function request(s, inputs, range)
  local replacement = inputs.replacement ~= "" and not s.interpreter and inputs.replacement or nil
  return {
    root = s.cwd,
    pattern = inputs.search,
    replacement = replacement,
    globs = vim.iter(vim.split(inputs.filesFilter, "\n")):map(vim.trim):filter(function(glob)
      return glob ~= ""
    end):totable(),
    flags = flag_list(inputs),
    paths = not range and search_paths(s, inputs.paths) or nil,
    text = range and range.text or nil,
  }
end

--- Fill in the replacements with the interpreter; returns an error message.
local function interpret(s, script, files)
  local eval, err = INTERPRETERS[s.interpreter].compile(script)
  if not eval then
    return err
  end
  for _, file in ipairs(files) do
    for _, block in ipairs(file.blocks) do
      for _, span in ipairs(block.spans or {}) do
        local ok, result = pcall(eval, block.text:sub(span.start + 1, span.stop))
        if not ok then
          return ("Replace [%s]:\n%s"):format(s.interpreter, (tostring(result):gsub("function WeldReplaceEval, ", "")))
        end
        span.replacement = result and tostring(result) or ""
      end
    end
  end
end

local function cancel_search(s)
  if s.search_job then
    bridge.cancel(s.search_job)
  end
  s.search_job, s.search_token = nil, nil
end

local function finish_search(s, status, err)
  s.status = status
  if status == "error" then
    s.stats = nil
    clear_results(s)
    append_text(s, err, "DiagnosticError")
  end
  render_header(s)
  local win = win_of(s)
  if win ~= -1 then
    local cursor = api.nvim_win_get_cursor(win)
    fn.win_execute(win, "normal! zx")
    api.nvim_win_set_cursor(win, cursor)
  end
end

local function search(s)
  if s.writing then
    return notify(s.writing .. " in progress")
  end
  cancel_search(s)
  local inputs = input_values(s)
  local range, range_err = buffer_range(s, inputs.paths)
  s.status, s.stats, s.message = "progress", { matches = 0, files = 0 }, nil
  s.stamps = {}
  s.row_offset = range and range.first - 1 or 0
  s.first_row, s.first_col = range and range.first, range and range.first_col
  s.range_file = range and range.file
  s.replacing = s.interpreter ~= nil or inputs.replacement ~= ""
    or vim.iter(flag_list(inputs)):any(function(flag)
      return flag:find("^%-%-replace") ~= nil or flag:find("^%-r") ~= nil
    end)

  if inputs.search == "" then
    clear_results(s)
    return finish_search(s, nil)
  elseif #inputs.search < MIN_SEARCH_CHARS then
    clear_results(s)
    s.message = "Please enter at least " .. MIN_SEARCH_CHARS .. " search chars to trigger search!"
    return finish_search(s, "success")
  elseif range_err then
    return finish_search(s, "error", range_err)
  end

  local token = {}
  s.search_token = token
  -- Old results stay for a moment, so that fast searches do not flicker.
  vim.defer_fn(function()
    if s.search_token == token and api.nvim_buf_is_valid(s.buf) then
      clear_results(s)
      render_header(s)
    end
  end, 100)

  local options = request(s, inputs, range)
  options.max_matches = MAX_MATCHES
  s.search_job = bridge.submit_replace_preview(options, function(ev)
    if s.search_token ~= token or not api.nvim_buf_is_valid(s.buf) then
      return
    end
    s.search_job, s.search_token = nil, nil
    if not ev.ok then
      return finish_search(s, "error", ev.error)
    end
    local err = s.interpreter and interpret(s, inputs.replacement, ev.files)
    if not err and #ev.files + #ev.errors == 0 and not ev.message then
      err = "no matches"
    end
    if err then
      return finish_search(s, "error", err)
    end
    s.stats = { matches = ev.total_matches, files = #ev.files }
    s.total_matches = ev.total_matches
    clear_results(s)
    if s.show_command then
      append_text(s, "Search Command:\n" .. M.command_line(options) .. "\n\n", "Normal")
      api.nvim_buf_set_extmark(s.buf, NS_RESULT, header_row(s), 0, { end_col = 15, hl_group = "GrugFarResultsCmdHeader" })
    end
    if ev.message then
      append_text(s, ev.message, "Normal")
    end
    for _, file in ipairs(ev.files) do
      s.stamps[file.path] = file.stamp
    end
    append_files(s, ev.files)
    highlight_results(s)
    if ev.truncated then
      s.message = "exceeded " .. MAX_MATCHES .. " matches, aborting early!"
    end
    if #ev.errors > 0 then
      append_text(s, table.concat(ev.errors, "\n"), "DiagnosticWarn")
      local fits = api.nvim_buf_line_count(s.buf) < api.nvim_win_get_height(win_of(s))
      s.message = fits and " warnings!" or " warnings, see end of buffer!"
    end
    finish_search(s, "success")
  end)
end

--- The equivalent ripgrep command.
function M.command_line(options)
  local args = { "rg" }
  local function add(arg)
    args[#args + 1] = fn.shellescape((arg:gsub("\n", "\\n")))
  end
  if options.replacement then
    add("--replace=" .. options.replacement)
  end
  vim.iter(options.flags):each(add)
  for _, glob in ipairs(options.globs) do
    add("--glob=" .. glob)
  end
  add("--regexp=" .. options.pattern)
  if options.paths and #options.paths > 0 then
    add("--")
    vim.iter(options.paths):each(add)
  end
  args[1] = "rg " .. table.remove(args, 2)
  return table.concat(args, " \\\n")
end

--- Search again when the inputs changed.
local function search_on_change(s)
  local inputs = input_values(s)
  if vim.deep_equal(inputs, s.last_inputs) then
    return
  end
  s.last_inputs = inputs
  s.debounce:stop()
  if s.interpreter or inputs.search == "" then
    return search(s)
  end
  s.debounce:start(DEBOUNCE_MS, 0, vim.schedule_wrap(function()
    if api.nvim_buf_is_valid(s.buf) then
      search(s)
    end
  end))
end

---------------------------------------------------------------------------------------------------
-- Moving to results
---------------------------------------------------------------------------------------------------

--- Turn preview buffers into real ones.
local function realize_scratch(only)
  for _, buf in ipairs(only and { only } or api.nvim_list_bufs()) do
    if api.nvim_buf_is_valid(buf) and vim.b[buf].weld_replace_scratch then
      vim.b[buf].weld_replace_scratch = nil
      vim.bo[buf].buftype = ""
      api.nvim_buf_call(buf, function()
        vim.cmd("keepjumps silent! edit!")
      end)
    end
  end
end

--- The nearest file window to the left, or a new one; the second result tells if it is new.
local function target_window(s)
  local own = win_of(s)
  local own_row, own_col = unpack(api.nvim_win_get_position(own))
  local best, best_col
  for _, win in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(own))) do
    local buf = api.nvim_win_get_buf(win)
    local row, col = unpack(api.nvim_win_get_position(win))
    if
      win ~= own
      and (vim.bo[buf].buftype == "" or vim.b[buf].weld_replace_scratch)
      and row == own_row
      and col < own_col
      and col > (best_col or -1)
    then
      best, best_col = win, col
    end
  end
  if best then
    return best, false
  end
  return api.nvim_open_win(s.buf, false, { win = own, split = "left" }), true
end

--- Highlight the matches of the result under the cursor where its file is shown.
local function highlight_match(s, loc)
  if s.match_buf and api.nvim_buf_is_valid(s.match_buf) then
    api.nvim_buf_clear_namespace(s.match_buf, NS_MATCH, 0, -1)
  end
  s.match_buf = nil
  local buf = loc and loc.submatches and loaded_buffer(absolute(s, loc.filename))
  if not buf then
    return
  end
  for _, match in ipairs(loc.submatches) do
    pcall(
      vim.hl.range,
      buf,
      NS_MATCH,
      "GrugFarCurrentMatch",
      { loc.start_lnum - 1, match[1] },
      { loc.end_lnum - 1, match[2] }
    )
  end
  s.match_buf = buf
end

--- Move to result number `count`, or to the next or previous result line with `step`. `edits`
--- also stops at replacement and context lines.
local function goto_match(s, opts)
  local win = win_of(s)
  local cursor = api.nvim_win_get_cursor(win)[1]
  local loc, row
  if opts.step then
    local from = location_at(s, cursor - 1)
    local first, last = cursor, api.nvim_buf_line_count(s.buf) - 1
    if opts.step < 0 then
      first, last = cursor - 2, 0
    end
    local marks = api.nvim_buf_get_extmarks(s.buf, NS_LOC, { math.max(first, 0), 0 }, { last, -1 }, { details = true })
    for _, mark in ipairs(marks) do
      local at = s.locs[mark[1]]
      if
        first >= 0
        and at
        and at.lnum
        and not mark[4].invalid
        and (opts.edits or at.count)
        and not (from and at.filename == from.filename and at.lnum == from.lnum)
      then
        loc, row = at, mark[2] + 1
        break
      end
    end
  elseif opts.count > 0 then
    for id, at in pairs(s.locs) do
      local mark = at.count == opts.count and api.nvim_buf_get_extmark_by_id(s.buf, NS_LOC, id, { details = true })
      if mark and mark[1] and not mark[3].invalid then
        loc, row = at, mark[1] + 1
      end
    end
  else
    loc, row = location_at(s, cursor - 1), cursor
  end
  if loc then
    api.nvim_win_set_cursor(win, { row, 0 })
    fn.win_execute(win, "normal! m`" .. ((opts.step or opts.count > 0) and "zz" or ""))
  end
  return loc
end

local function show_location(win, loc)
  pcall(api.nvim_win_set_cursor, win, { loc.lnum or 1, loc.col and loc.col - 1 or 0 })
end

--- Show the result under the cursor and stay here. `real` skips the preview buffer.
local function open_location(s, real)
  local loc = cursor_location(s)
  if not loc then
    return
  end
  local win = target_window(s)
  local path = absolute(s, loc.filename)
  local buf = loaded_buffer(path)
  if not buf then
    -- A buffer without a filetype, so that no language server starts while browsing results.
    buf = api.nvim_create_buf(true, false)
    api.nvim_buf_set_name(buf, path)
    if real then
      api.nvim_buf_call(buf, function()
        vim.cmd("keepjumps silent! edit!")
      end)
    else
      vim.bo[buf].buftype = "nofile"
      vim.b[buf].weld_replace_scratch = true
      local ok, lines = pcall(fn.readfile, path)
      if ok then
        api.nvim_buf_set_lines(buf, 0, -1, false, lines)
        local ft = vim.filetype.match({ filename = path, buf = buf })
        if ft and not pcall(vim.treesitter.start, buf, vim.treesitter.language.get_lang(ft)) then
          vim.bo[buf].syntax = ft
        end
      end
    end
    local group = api.nvim_create_augroup("weld_replace_open_" .. buf, {})
    api.nvim_create_autocmd("BufHidden", {
      group = group,
      buffer = buf,
      callback = function()
        api.nvim_del_augroup_by_id(group)
        vim.bo[buf].buflisted = false
        vim.schedule(function()
          pcall(vim.cmd.bwipeout, { buf, bang = true })
        end)
      end,
    })
    api.nvim_create_autocmd("WinEnter", {
      group = group,
      buffer = buf,
      callback = function()
        api.nvim_del_augroup_by_id(group)
        vim.schedule(function()
          realize_scratch(buf)
        end)
      end,
    })
  end
  api.nvim_win_set_buf(win, buf)
  show_location(win, loc)
  highlight_match(s, loc)
end

local function goto_location(s)
  local loc = cursor_location(s)
  if not loc then
    return
  end
  local win = target_window(s)
  local buf = loaded_buffer(absolute(s, loc.filename))
  api.nvim_set_current_win(win)
  if buf then
    api.nvim_win_set_buf(win, buf)
  else
    vim.cmd("silent! edit " .. fn.fnameescape(absolute(s, loc.filename)))
  end
  show_location(win, loc)
end

local function preview_location(s)
  local loc = cursor_location(s)
  if not loc then
    return
  end
  local own = win_of(s)
  local win = api.nvim_open_win(0, true, {
    relative = "win",
    win = own,
    width = api.nvim_win_get_width(own),
    height = math.max(1, math.floor(api.nvim_win_get_height(own) / 3)),
    bufpos = { fn.line(".") - 1, fn.col(".") },
    border = "rounded",
    style = "minimal",
  })
  local buf = loaded_buffer(absolute(s, loc.filename))
  if buf then
    api.nvim_win_set_buf(win, buf)
  else
    vim.cmd("edit " .. fn.fnameescape(absolute(s, loc.filename)))
    vim.bo.bufhidden = "wipe"
  end
  show_location(win, loc)
end

local function quickfix(s)
  local items = {}
  for _, item in ipairs(result_lines(s, 0, -1)) do
    local loc = item.loc
    if loc.col then
      items[#items + 1] = {
        filename = absolute(s, loc.filename),
        lnum = loc.lnum,
        col = loc.col,
        end_col = loc.end_col,
        text = loc.text,
      }
    end
  end
  if #items == 0 then
    return
  end
  local pattern = input_values(s).search
  fn.setqflist({}, " ", {
    items = items,
    title = "Grug FAR results" .. (pattern ~= "" and " for: " .. M.ellipsis(pattern) or ""),
  })
  local win, is_new = target_window(s)
  api.nvim_set_current_win(win)
  vim.cmd("botright copen | stopinsert")
  if is_new then
    api.nvim_set_current_win(win)
    vim.cmd("cfirst")
  end
end

---------------------------------------------------------------------------------------------------
-- Writing
---------------------------------------------------------------------------------------------------

--- Paths of files with unsaved changes. Those are never written.
local function unsaved_files()
  local out = {}
  for _, buf in ipairs(api.nvim_list_bufs()) do
    if vim.bo[buf].modified and vim.bo[buf].buftype == "" then
      out[api.nvim_buf_get_name(buf)] = true
    end
  end
  return out
end

local function busy(s)
  if s.writing or s.search_token then
    notify((s.writing or "search") .. " in progress")
    return true
  end
end

--- Report without having written anything.
local function decline(s, message)
  s.message = message
  render_header(s)
  notify(message)
end

--- Run a write job. `done(ev)` runs when it was not aborted.
local function write(s, name, total, submit, done)
  realize_scratch()
  local started = uv.now()
  vim.bo[s.buf].modifiable = false
  s.writing, s.status = name, "progress"
  s.message = name .. " 0 / " .. total .. " (buffer temporarily not modifiable)"
  render_header(s)
  s.write_job = submit(function(ev)
    -- Even when the results are gone: other windows may show the files. `undoreload` keeps the
    -- old text of large files in their undo history too.
    local undoreload = vim.o.undoreload
    vim.o.undoreload = -1
    vim.cmd("silent! checktime")
    vim.o.undoreload = undoreload
    if not api.nvim_buf_is_valid(s.buf) then
      return
    end
    s.writing, s.write_job = nil, nil
    vim.bo[s.buf].modifiable = true
    if not ev.ok then
      s.message = name .. " failed!"
      finish_search(s, "error", ev.error)
      return notify(s.message)
    end
    local failed = vim.tbl_keys(ev.errors)
    table.sort(failed)
    if ev.cancelled then
      s.status = nil
      s.message = name .. " aborted at " .. ev.files_changed .. " files"
    else
      s.status = #failed == 0 and "success" or "error"
      s.message = name .. " completed in " .. uv.now() - started .. "ms!"
    end
    if #failed > 0 then
      s.message = s.message .. " " .. #failed .. " files skipped, see end of buffer!"
      append_text(s, table.concat(vim.tbl_map(function(path)
        return path .. ": " .. ev.errors[path]
      end, failed), "\n"), "DiagnosticWarn")
    end
    render_header(s)
    if not ev.cancelled then
      done(ev, #failed == 0)
    end
  end)
end

--- Write edited (or replaced) result lines in a range of rows back to their files.
local function sync(s, first, last, opts)
  if busy(s) then
    return
  end
  opts = opts or {}
  local inputs = input_values(s)
  local multiline = inputs.replacement:find("\n", 1, true)
    or vim.iter(flag_list(inputs)):any(function(flag)
      return flag:find("^%-%-multiline") ~= nil or flag:find("^%-%a*U") ~= nil
    end)
  if multiline then
    return decline(s, "sync disabled for multiline search/replace!")
  end

  local unsaved = unsaved_files()
  local files, by_name, trimmed = {}, {}, 0
  for _, item in ipairs(result_lines(s, first, last)) do
    local loc = item.loc
    local new = item.line
    if loc.full then
      -- What was cut off a long line is only known while the rest is unchanged.
      trimmed = trimmed + (new ~= loc.text and 1 or 0)
      new = new == loc.text and loc.full or nil
    end
    if new and (s.replacing or new ~= loc.source) then
      local file = by_name[loc.filename]
      if not file then
        file = { path = loc.filename, edits = {}, stamp = unsaved[absolute(s, loc.filename)] and "unsaved" or nil }
        by_name[loc.filename] = file
        files[#files + 1] = file
      end
      -- The last row of a source line wins: the replacement comes after the removed text.
      file.edits[loc.lnum] = { loc.lnum, loc.source, new }
    end
  end
  if trimmed > 0 then
    notify(trimmed .. " edited lines are too long to sync", vim.log.levels.WARN)
  end
  if #files == 0 then
    return decline(s, "no changes to sync!")
  end

  local function done(ev, complete)
    for _, item in ipairs(result_lines(s, 0, -1)) do
      local file = by_name[item.loc.filename]
      local edit = file and not ev.errors[file.path] and file.edits[item.loc.lnum]
      if edit then
        item.loc.source = edit[3]
        if not s.replacing then
          item.loc.text = item.line
        end
      end
    end
    mark_unsynced(s, 0, -1)
    for path in pairs(by_name) do
      s.stamps[path] = nil
    end
    if opts.notify ~= false then
      notify(complete and "synced changes!" or s.message, not complete and vim.log.levels.WARN or nil)
    end
    if complete and opts.on_success then
      opts.on_success()
    end
  end

  local range = buffer_range(s, inputs.paths)
  if range then
    -- In the buffer, for the user to save or undo.
    for lnum, edit in pairs(files[1].edits) do
      local row, shift = lnum - 1, lnum == range.first and range.first_col or 0
      local line = api.nvim_buf_get_lines(range.buf, row, row + 1, false)[1] or ""
      if line:sub(shift + 1, shift + #edit[2]) ~= edit[2] then
        return decline(s, "line " .. lnum .. " changed since the search!")
      end
      api.nvim_buf_set_text(range.buf, row, shift, row, shift + #edit[2], { edit[3] })
    end
    s.status, s.message = "success", "sync completed!"
    render_header(s)
    return done({ errors = {} }, true)
  end

  for _, file in ipairs(files) do
    file.lines = vim.tbl_values(file.edits)
  end
  write(s, "sync", #files, function(cb)
    return bridge.submit_replace_edits(s.cwd, files, cb)
  end, done)
end

--- Splice replacements into the searched text.
local function replaced_text(text, files)
  local out, last = {}, 0
  for _, block in ipairs(files[1] and files[1].blocks or {}) do
    for _, span in ipairs(block.spans or {}) do
      out[#out + 1] = text:sub(last + 1, block.offset + span.start)
      out[#out + 1] = span.replacement
      last = block.offset + span.stop
    end
  end
  out[#out + 1] = text:sub(last + 1)
  return table.concat(out)
end

--- Replace every match, also those that the results do not show.
local function replace(s)
  if s.writing then
    return notify(s.writing .. " in progress")
  end
  cancel_search(s)
  local inputs = input_values(s)
  local range, range_err = buffer_range(s, inputs.paths)
  if #inputs.search < MIN_SEARCH_CHARS or range_err then
    return decline(s, range_err or "replace cannot work with the current arguments!")
  end
  local function by_flag(flag)
    return flag:find("^%-%-replace=.") ~= nil or flag:find("^%-r.") ~= nil
  end
  if inputs.replacement == "" and not s.interpreter and not vim.iter(flag_list(inputs)):any(by_flag) then
    if fn.confirm("Replace matches with empty string?", "&yes\n&cancel") ~= 1 then
      return decline(s, "replace with empty string canceled!")
    end
  end
  local options = request(s, inputs, range)
  options.replacement = not s.interpreter and inputs.replacement or nil

  local function done()
    -- The files are not what the search saw anymore, but the next replace starts from them.
    s.stamps = {}
    notify(s.message)
    M.history_add(s)
  end

  if range then
    return bridge.submit_replace_preview(options, function(ev)
      local err = not ev.ok and ev.error or s.interpreter and interpret(s, inputs.replacement, ev.files)
      local now = buffer_range(s, inputs.paths)
      if not err and (not now or now.text ~= range.text) then
        err = "the buffer changed, try again"
      end
      if err then
        return finish_search(s, "error", err)
      end
      api.nvim_buf_set_text(
        range.buf,
        range.first - 1,
        range.first_col,
        range.last - 1,
        range.last_col,
        vim.split(replaced_text(range.text, ev.files), "\n")
      )
      s.status, s.message = "success", "replace completed!"
      render_header(s)
      done()
    end)
  end

  local stamps = {}
  for path, stamp in pairs(s.stamps) do
    stamps[uv.fs_realpath(absolute(s, path)) or path] = stamp
  end
  for path in pairs(unsaved_files()) do
    stamps[uv.fs_realpath(path) or path] = "unsaved"
  end
  local total = s.stats and s.stats.files or 0
  if not s.interpreter then
    options.stamps = stamps
    return write(s, "replace", total, function(cb)
      return bridge.submit_replace_apply(options, cb)
    end, done)
  end
  -- The interpreter runs here, so find all matches first and write their replacements then.
  write(s, "replace", total, function(cb)
    return bridge.submit_replace_preview(options, function(ev)
      local err = not ev.ok and ev.error or interpret(s, inputs.replacement, ev.files)
      if err or ev.cancelled or not api.nvim_buf_is_valid(s.buf) then
        return cb({ ok = not err, error = err, errors = {}, files_changed = 0, cancelled = true })
      end
      local files = vim.tbl_map(function(file)
        local seen = stamps[uv.fs_realpath(absolute(s, file.path))]
        local spans = {}
        for _, block in ipairs(file.blocks) do
          for _, span in ipairs(block.spans or {}) do
            spans[#spans + 1] = { block.offset + span.start, block.offset + span.stop, span.replacement }
          end
        end
        return { path = file.path, stamp = seen or file.stamp, spans = spans }
      end, ev.files)
      s.write_job = bridge.submit_replace_edits(s.cwd, files, cb)
    end)
  end, done)
end

--- Sync the change under the cursor and move on to the next or previous one.
local function apply_change(s, step, opts)
  -- Quick repeats queue up behind the previous write.
  vim.wait(1000, function()
    return not s.writing
  end, 1)
  local win = win_of(s)
  local start = api.nvim_win_get_cursor(win)[1]
  local loc = location_at(s, start - 1)
  if not (loc and loc.lnum) or busy(s) then
    return
  end

  -- The rows of the same source line: removed and added text.
  local first, last = start, start
  local function same(row)
    local at = location_at(s, row - 1)
    return at and at.filename == loc.filename and at.lnum == loc.lnum
  end
  while first > 1 and same(first - 1) do
    first = first - 1
  end
  while same(last + 1) do
    last = last + 1
  end

  goto_match(s, { step = step, edits = true })
  if opts.open then
    realize_scratch()
    open_location(s, true)
  end
  sync(s, first - 1, last - 1, {
    notify = not opts.open,
    on_success = opts.open and function()
      first = first - 1
      -- Up to the line the cursor went to, unless that is in another file.
      local cursor = api.nvim_win_get_cursor(win)[1] - 1
      local at = location_at(s, cursor)
      if at and at.filename == loc.filename then
        if cursor < first then
          first = cursor + 1
        elseif cursor > last then
          last = cursor
        end
      end
      -- The file header and the empty line above it go with the last result of a file.
      local above, below = location_at(s, first - 1), nil
      for _, mark in ipairs(api.nvim_buf_get_extmarks(s.buf, NS_LOC, { last, 0 }, -1, { details = true })) do
        below = below or not mark[4].invalid and s.locs[mark[1]] or nil
      end
      if above and not above.lnum and not (below and below.filename == loc.filename) then
        first = math.max(first - 2, header_row(s))
      end
      api.nvim_buf_set_lines(s.buf, first, last, false, {})
      local on = cursor_location(s)
      if on and not on.lnum then
        goto_match(s, { step = 1, edits = true })
      end
    end,
  })
end

--- Rows of the results of the file under the cursor.
local function file_rows(s)
  local cursor = api.nvim_win_get_cursor(win_of(s))[1] - 1
  local first, last, current
  for _, mark in ipairs(api.nvim_buf_get_extmarks(s.buf, NS_LOC, 0, -1, { details = true })) do
    local loc = s.locs[mark[1]]
    if loc and not mark[4].invalid then
      if not loc.lnum then
        if mark[2] > cursor and current then
          break
        end
        first, current = mark[2], loc.filename
      end
      last = mark[2]
    end
  end
  return first, last
end

---------------------------------------------------------------------------------------------------
-- History
---------------------------------------------------------------------------------------------------

local HISTORY_LABELS = { "Engine:", "Search:", "Replace:", "Files Filter:", "Flags:", "Paths:" }

local function history_path()
  return fn.stdpath("state") .. "/grug-far/history"
end

function M.history_add(s, announce)
  local inputs = input_values(s)
  local entry = { "", "", "Engine: ripgrep" .. (s.interpreter and "|" .. s.interpreter or "") }
  local empty = true
  for _, input in ipairs(INPUTS) do
    local value = inputs[input.name]
    empty = empty and value == ""
    vim.list_extend(entry, vim.split(input.label .. ": " .. value:gsub("\n", "\n| "), "\n"))
  end
  if empty then
    return
  end
  local text = table.concat(entry, "\n") .. "\n"
  local ok, err = pcall(function()
    local old = bridge.store_read(history_path()) or ""
    if not vim.startswith(old, text) then
      local lines = vim.split(text .. old, "\n")
      if #lines > MAX_HISTORY_LINES then
        local last = MAX_HISTORY_LINES
        while last > 1 and lines[last] ~= "" do
          last = last - 1
        end
        lines = vim.list_slice(lines, 1, last)
      end
      bridge.store_write(history_path(), table.concat(lines, "\n"))
    end
  end)
  if not ok then
    notify("could not add to history: " .. tostring(err), vim.log.levels.ERROR)
  elseif announce then
    notify("added current search to history!")
  end
end

--- The entry around a 0-based row: { engine, <input> = value }.
local function history_entry(lines, row)
  local first, last = row + 1, row + 1
  if (lines[first] or "") == "" then
    return
  end
  while (lines[first - 1] or "") ~= "" do
    first = first - 1
  end
  while (lines[last + 1] or "") ~= "" do
    last = last + 1
  end
  local entry, current = {}, nil
  for i = first, last do
    local more = current and lines[i]:match("^| (.*)$")
    if more then
      entry[current] = entry[current] .. "\n" .. more
    else
      current = nil
      entry.engine = entry.engine or lines[i]:match("^Engine: ?(.*)$")
      for _, input in ipairs(INPUTS) do
        local value = lines[i]:match("^" .. input.label .. ": ?(.*)$")
        if value then
          entry[input.name], current = value, input.name
        end
      end
    end
  end
  return entry
end

local function set_interpreter(s, name)
  name = INTERPRETERS[name] and name or nil
  if s.interpreter ~= name then
    s.interpreter = name
    ts_clear(s.buf, true)
  end
end

--- Fill all inputs and search at once.
local function use_entry(s, entry)
  set_interpreter(s, entry.engine and vim.trim(entry.engine:match("|(.*)$") or ""))
  fill_inputs(s, entry)
  render(s)
  pcall(api.nvim_win_set_cursor, win_of(s), { 1, 0 })
  s.last_inputs = input_values(s)
  search(s)
end

local function history_open(s)
  if s.writing then
    return notify(s.writing .. " in progress")
  end
  if not uv.fs_stat(history_path()) then
    bridge.store_write(history_path(), "\n")
  end
  local own = win_of(s)
  local buf = fn.bufadd(history_path())
  fn.bufload(buf)
  vim.bo[buf].buflisted = false
  local win = api.nvim_open_win(buf, true, {
    relative = "win",
    win = own,
    row = 0,
    col = 2,
    width = api.nvim_win_get_width(own) - 2,
    height = math.max(1, math.floor(api.nvim_win_get_height(own) * 0.66)),
    footer = "   History (press <:q> or <:bd> to close)",
    footer_pos = "center",
    border = "rounded",
    style = "minimal",
  })
  vim.bo[buf].filetype = "grug-far-history"
  api.nvim_create_autocmd("WinClosed", {
    pattern = tostring(win),
    once = true,
    callback = vim.schedule_wrap(function()
      pcall(api.nvim_buf_delete, buf, { force = true })
    end),
  })
  vim.keymap.set("n", "<enter>", function()
    local entry = history_entry(api.nvim_buf_get_lines(buf, 0, -1, false), api.nvim_win_get_cursor(win)[1] - 1)
    if entry then
      api.nvim_win_close(win, true)
      use_entry(s, entry)
    end
  end, { buffer = buf, nowait = true, desc = "Pick history entry" })

  local help_mark
  local function draw()
    if not api.nvim_buf_is_valid(buf) then
      return
    end
    -- The help covers two empty lines at the top.
    local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
    local missing = lines[1] ~= "" and 2 or lines[2] ~= "" and 1 or 0
    if missing > 0 then
      api.nvim_buf_set_lines(buf, 0, 0, false, missing == 2 and { "", "" } or { "" })
      lines = api.nvim_buf_get_lines(buf, 0, -1, false)
    end
    help_mark = api.nvim_buf_set_extmark(buf, NS, 0, 0, {
      id = help_mark,
      virt_text = { { "(edit and save as usual if you need to, make sure to preserve format) ", "GrugFarHelpHeader" } },
      virt_text_pos = "overlay",
      virt_lines = { keys_line(s, { { text = "Pick Entry", key = "<enter>" } }) },
    })
    api.nvim_buf_clear_namespace(buf, NS_RESULT, 0, -1)
    for i, line in ipairs(lines) do
      for _, label in ipairs(HISTORY_LABELS) do
        if vim.startswith(line, label) then
          api.nvim_buf_set_extmark(buf, NS_RESULT, i - 1, 0, { end_col = #label - 1, hl_group = "GrugFarInputLabel" })
        end
      end
    end
  end
  api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, { group = s.group, buffer = buf, callback = draw })
  draw()
  api.nvim_win_set_cursor(win, { math.min(3, api.nvim_buf_line_count(buf)), 0 })
end

---------------------------------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------------------------------

local function help(s)
  local own = win_of(s)
  local width = 0
  for _, action in ipairs(M.actions) do
    width = math.max(width, #action.text + #key_label(action.key))
  end
  local lines, marks = {}, {}
  local function add(segments)
    local text = "  "
    for _, segment in ipairs(segments) do
      if segment[2] then
        marks[#marks + 1] = { #lines, #text, #text + #segment[1], segment[2] }
      end
      text = text .. segment[1]
    end
    lines[#lines + 1] = text
  end
  add({ { "Actions:", "GrugFarHelpWinHeader" } })
  for _, action in ipairs(M.actions) do
    local key = key_label(action.key)
    add({
      { " - ", "GrugFarHelpWinActionPrefix" },
      { action.text, "GrugFarHelpWinActionText" },
      { " " },
      { key, "GrugFarHelpWinActionKey" },
      { (" "):rep(width - #action.text - #key + 3) },
      { action.desc, "GrugFarHelpWinActionDescription" },
    })
  end
  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  for _, mark in ipairs(marks) do
    api.nvim_buf_set_extmark(buf, NS_RESULT, mark[1], mark[2], { end_col = mark[3], hl_group = mark[4] })
  end
  local win = api.nvim_open_win(buf, true, {
    relative = "win",
    win = own,
    row = 0,
    col = 2,
    width = api.nvim_win_get_width(own) - 2,
    height = math.max(1, math.floor(api.nvim_win_get_height(own) / 2)),
    footer = " 󰘥  Help (press <q> or <esc> to close)",
    footer_pos = "center",
    border = "rounded",
    style = "minimal",
  })
  vim.wo[win].wrap = true
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "grug-far-help"
  for _, key in ipairs({ "q", "<esc>" }) do
    vim.keymap.set("n", key, "<cmd>q<cr>", { buffer = buf, nowait = true, silent = true })
  end
end

local function abort(s)
  if s.write_job then
    bridge.cancel(s.write_job)
    notify("task aborted!")
  elseif s.search_token then
    cancel_search(s)
    s.status = nil
    render_header(s)
    notify("task aborted!")
  end
end

local function close(s)
  if s.writing then
    local question = s.writing .. " task will be aborted. Are you sure you want to close grug-far buffer?"
    if fn.confirm(question, "&yes\n&cancel") == 2 then
      return
    end
  end
  local win = win_of(s)
  api.nvim_buf_delete(s.buf, { force = true })
  if win == s.win and api.nvim_win_is_valid(win) then
    fn.win_execute(win, "quit!")
  end
end

local function open_step(s, step)
  if goto_match(s, { step = step }) then
    open_location(s)
  else
    goto_input(s, 0)
  end
end

local function on_result(s)
  return api.nvim_win_get_cursor(win_of(s))[1] > header_row(s)
end

M.actions = {
  { text = "Help", key = "g?", desc = "Open up help window.", run = help },
  {
    text = "Replace",
    key = "<localleader>r",
    desc = "Perform replace. Note that compared to 'Sync All', replace can also handle multiline replacements.",
    run = replace,
  },
  {
    text = "Sync All",
    key = "<localleader>s",
    desc = "Sync all result lines text (potentially manually modified) back to their originating files. You can refine the effect by manually deleting lines to exclude them.",
    run = function(s)
      sync(s, 0, -1, {
        on_success = function()
          M.history_add(s)
        end,
      })
    end,
  },
  {
    text = "Sync Line",
    key = "<localleader>l",
    desc = "Sync current result line text (potentially manually modified) back to its originating file.",
    run = function(s)
      if on_result(s) then
        local row = api.nvim_win_get_cursor(win_of(s))[1] - 1
        sync(s, row, row)
      end
    end,
  },
  {
    text = "Sync Next",
    key = "<localleader>n",
    desc = "Sync change at current line and move cursor to next match",
    run = function(s)
      apply_change(s, 1, {})
    end,
  },
  {
    text = "Sync Prev",
    key = "<localleader>p",
    desc = "Sync change at current line and move cursor to prev match",
    run = function(s)
      apply_change(s, -1, {})
    end,
  },
  {
    text = "Sync File",
    key = "<localleader>v",
    desc = "Sync changes within current file",
    run = function(s)
      local first, last = file_rows(s)
      if first and on_result(s) then
        sync(s, first, last)
      end
    end,
  },
  {
    text = "History Open",
    key = "<localleader>t",
    desc = "Open history window. The history window allows you to select and edit historical searches/replacements.",
    run = history_open,
  },
  {
    text = "History Add",
    key = "<localleader>a",
    desc = "Add current search/replace as a history entry.",
    run = function(s)
      M.history_add(s, true)
    end,
  },
  {
    text = "Refresh",
    key = "<localleader>f",
    desc = "Re-trigger search. This can be useful in situations where files have been changed externally for example.",
    run = search,
  },
  {
    text = "Goto",
    key = "<enter>",
    desc = "When cursor is placed on a result file path, go to that file. When it's placed over a result line, go to the file/line/column of the match. If a <count> is entered beforehand, go to the location corresponding to <count> result line.",
    run = function(s)
      goto_match(s, { count = vim.v.count })
      goto_location(s)
    end,
  },
  {
    text = "Open",
    key = "<localleader>o",
    desc = "Same as 'Goto', but cursor stays in grug-far buffer. This can allow a quicker thumb-through result locations. Alternatively, you can use the '--context <num>' flag to see match contexts. If a <count> is entered beforehand, open the location corresponding to <count> result line.",
    run = function(s)
      goto_match(s, { count = vim.v.count })
      open_location(s)
    end,
  },
  {
    text = "Open Next",
    key = "<down>",
    desc = "Move cursor to next result line relative to current line and trigger 'Open' action",
    run = function(s)
      open_step(s, 1)
    end,
  },
  {
    text = "Open Prev",
    key = "<up>",
    desc = "Move cursor to previous result line relative to current line and trigger 'Open' action",
    run = function(s)
      open_step(s, -1)
    end,
  },
  {
    text = "Apply Next",
    key = "<localleader>j",
    desc = "Apply change at current line, remove it from buffer and move cursor to / open next change",
    run = function(s)
      apply_change(s, 1, { open = true })
    end,
  },
  {
    text = "Apply Prev",
    key = "<localleader>k",
    desc = "Apply change at current line, remove it from buffer and move cursor to / open prev change",
    run = function(s)
      apply_change(s, -1, { open = true })
    end,
  },
  {
    text = "Quickfix",
    key = "<localleader>q",
    desc = "Send result lines to the quickfix list. Deleting result lines will cause them not to be included. ",
    run = quickfix,
  },
  {
    text = "Abort",
    key = "<localleader>b",
    desc = "Abort current operation. Can be useful if you've ended up doing too large of a search or if you've changed your mind about a replacement midway.",
    run = abort,
  },
  {
    text = "Close",
    key = "<localleader>c",
    desc = "Close grug-far buffer/window. This is the same as `:bd` except that it will also ask you to confirm if there is a replace/sync in progress, as those would be aborted.",
    run = close,
  },
  {
    text = "Swap Engine",
    key = "<localleader>e",
    desc = "Swap search engine with the next one.",
    run = function()
      notify("ripgrep is the only engine")
    end,
  },
  {
    text = "Toggle Show Search Command",
    key = "<localleader>w",
    desc = "Toggle showing search command. Can be useful for debugging purposes.",
    run = function(s)
      s.show_command = not s.show_command
      notify("show command toggled " .. (s.show_command and "on" or "off") .. "!")
      search(s)
    end,
  },
  { text = "Preview", key = "<localleader>i", desc = "Preview location in floating window.", run = preview_location },
  {
    text = "Swap Replacement Interpreter",
    key = "<localleader>x",
    desc = 'Swap replacement interpreter with the next one. For example, with the "lua" interpreter, you can use lua to generate your replacement for each match.',
    run = function(s)
      local name = NEXT_INTERPRETER[s.interpreter or "default"]
      set_interpreter(s, name)
      notify("swapped to replacement interpreter: " .. name .. "!")
      render(s)
      search(s)
    end,
  },
  {
    text = "Next Input",
    key = "<tab>",
    desc = "Goto next input. Cycles back.",
    run = function(s)
      goto_input(s, 1)
    end,
  },
  {
    text = "Prev Input",
    key = "<s-tab>",
    desc = "Goto prev input. Cycles back.",
    run = function(s)
      goto_input(s, -1)
    end,
  },
}

---------------------------------------------------------------------------------------------------
-- Editing inside the inputs
---------------------------------------------------------------------------------------------------

--- Run `lhs` as if the buffer did not map it: the mapping it had before, or the built-in key.
local function original_key(buf, mode, lhs)
  local map = api.nvim_buf_call(buf, function()
    return fn.maparg(lhs, mode, false, true)
  end)
  if vim.tbl_isempty(map) then
    return function()
      api.nvim_feedkeys(vim.keycode(lhs), "n", false)
    end
  end
  local plug = "<Plug>(weld-replace-" .. mode .. map.lhs:gsub("[<>]", "") .. ")"
  map.lhs, map.lhsraw, map.lhsrawalt, map.buffer = plug, vim.keycode(plug), nil, 1
  api.nvim_buf_call(buf, function()
    fn.mapset(mode, false, map)
  end)
  return function()
    api.nvim_feedkeys(vim.keycode(plug), "m", false)
  end
end

--- `p` and `P` stay inside the input: a linewise paste on its last line would end up in the next
--- one, and in an empty input it would leave an empty line.
local function paste(s, key, visual, keys)
  local win = win_of(s)
  local cursor = api.nvim_win_get_cursor(win)
  local input = input_at(s, cursor[1] - 1)
  if not input or not visual and cursor[1] - 1 < input.last then
    return keys[key]()
  end
  local empty = input.value == ""
  if key == "p" and empty and not visual then
    key = "P"
  end
  if key == "p" or visual then
    fill_input(s, input.index, input.value .. "\n")
    api.nvim_win_set_cursor(win, cursor)
  end
  if key == "p" or visual or empty then
    M._after_paste = function()
      input = input_at(s, cursor[1] - 1)
      if input and input.value:sub(-1) == "\n" then
        api.nvim_buf_set_lines(s.buf, input.last, input.last + 1, true, {})
      end
    end
  else
    M._after_paste = function() end
  end
  keys[key]()
  api.nvim_feedkeys(vim.keycode("<esc><cmd>lua require('weld.replace')._after_paste()<cr>"), "n", false)
end

local function map_input_keys(s)
  for _, mode in ipairs({ "n", "x" }) do
    local keys = { p = original_key(s.buf, mode, "p"), P = original_key(s.buf, mode, "P") }
    for key in pairs(keys) do
      vim.keymap.set(mode, key, function()
        paste(s, key, mode == "x", keys)
      end, { buffer = s.buf, nowait = true })
    end
  end
  local open_below = original_key(s.buf, "n", "o")
  vim.keymap.set("n", "o", function()
    if input_at(s, api.nvim_win_get_cursor(0)[1] - 1) then
      api.nvim_feedkeys(vim.keycode("A<cr>"), "n", false)
    else
      open_below()
    end
  end, { buffer = s.buf, nowait = true })

  -- Deleting does not join an input with its neighbour. Once autopairs mapped its keys.
  api.nvim_create_autocmd("InsertEnter", {
    group = s.group,
    buffer = s.buf,
    once = true,
    callback = function()
      for _, key in ipairs({ "<BS>", "<C-w>", "<C-u>", "<Del>" }) do
        local original = original_key(s.buf, "i", key)
        vim.keymap.set("i", key, function()
          local row, col = unpack(api.nvim_win_get_cursor(0))
          local input = input_at(s, row - 1)
          local at_edge
          if key == "<Del>" then
            at_edge = input and input.last == row - 1 and col >= #api.nvim_get_current_line()
          else
            at_edge = input and input.first == row - 1 and col == 0
          end
          if not at_edge then
            original()
          end
        end, { buffer = s.buf })
      end
    end,
  })
end

---------------------------------------------------------------------------------------------------
-- The buffer
---------------------------------------------------------------------------------------------------

function M.ellipsis(text)
  return #text > 30 and text:sub(1, 30) .. "..." or text
end

local function rename(s)
  local pattern = input_values(s).search
  local suffix = pattern ~= "" and ": " .. M.ellipsis(pattern) or ""
  local count, name = 1, nil
  repeat
    name = "Grug FAR - " .. count .. suffix
    count = count + 1
    local other = loaded_buffer(vim.fs.joinpath(fn.getcwd(), name))
  until not other or other == s.buf
  local old = api.nvim_buf_get_name(s.buf)
  if old == vim.fs.joinpath(fn.getcwd(), name) then
    return
  end
  api.nvim_buf_set_name(s.buf, name)
  -- Renaming leaves a buffer with the old name behind.
  local leftover = old ~= "" and loaded_buffer(old)
  if leftover and leftover ~= s.buf then
    pcall(api.nvim_buf_delete, leftover, { force = true })
  end
end

local function current_session()
  return sessions[api.nvim_get_current_buf()]
end

function M._foldexpr()
  local s = current_session()
  local row = vim.v.lnum - 1
  if not s or vim.v.lnum <= header_row(s) then
    return 0
  end
  local loc = location_at(s, row)
  return (loc and loc.lnum or fn.getline(vim.v.lnum) == DIFF_SEPARATOR) and 1 or 0
end

function M._foldtext()
  return vim.v.foldend - vim.v.foldstart + 1 .. " matching lines: " .. fn.getline(vim.v.foldstart)
end

local function setup_window(win)
  local wo = vim.wo[win][0]
  wo.number = false
  wo.relativenumber = false
  wo.wrap = true
  wo.breakindent = true
  wo.breakindentopt = "shift:6"
  wo.foldlevel = 1
  wo.foldcolumn = "1"
  wo.foldmethod = "expr"
  wo.foldexpr = "v:lua.require'weld.replace'._foldexpr()"
  wo.foldtext = "v:lua.require'weld.replace'._foldtext()"
end

--- { lines, spec } of the visual selection; with `last` the previous one outside visual mode.
local function selection(last)
  local mode = fn.mode()
  local visual = mode:find("[vV\22]") ~= nil
  if not visual and not last then
    return
  end
  local from, to = fn.getpos(visual and "." or "'<"), fn.getpos(visual and "v" or "'>")
  local options = { type = visual and mode or fn.visualmode(), exclusive = vim.o.selection == "exclusive" }
  local region = fn.getregionpos(from, to, options)
  if #region == 0 then
    return
  end
  local first, stop = region[1][1], region[#region][2]
  local last_line = fn.getline(stop[2])
  local range = ("buffer-range=%s:%d:%d-%d:%d"):format(
    fn.expand("%:p:."):gsub(" ", "\\ "),
    first[2],
    math.max(first[3] - 1, 0),
    stop[2],
    stop[3] >= #last_line and -1 or stop[3]
  )
  return { lines = fn.getregion(from, to, options), range = range }
end

--- opts: cwd, prefills = { search, replacement, filesFilter, flags, paths }, transient,
--- command (creates the window), within (search only inside the selection), last_selection.
function M.open(opts)
  opts = opts or {}
  local prefills = vim.tbl_extend("force", {}, opts.prefills or opts)
  local selected = selection(opts.last_selection)
  if selected and opts.within then
    prefills.paths = selected.range
  elseif selected then
    prefills.search = table.concat(selected.lines, "\n")
    local flags = prefills.flags or ""
    if not flags:find("--fixed-strings", 1, true) then
      flags = flags .. " --fixed-strings"
    end
    if #selected.lines > 1 and not flags:find("--multiline", 1, true) then
      flags = flags .. " --multiline"
    end
    prefills.flags = vim.trim(flags)
  end

  for name, link in pairs(HIGHLIGHTS) do
    api.nvim_set_hl(0, name, { link = link, default = true })
  end
  api.nvim_set_hl(0, "GrugFarResultsChangeIndicator", { fg = "#d1242f", default = true })
  api.nvim_set_hl(0, "GrugFarResultsRemoveIndicator", { fg = "#d1242f", default = true })
  api.nvim_set_hl(0, "GrugFarResultsAddIndicator", { fg = "#055d20", default = true })

  local prev_win = api.nvim_get_current_win()
  vim.cmd(opts.command or "vsplit")
  local win = api.nvim_get_current_win()
  local buf = api.nvim_create_buf(not opts.transient, true)
  api.nvim_win_set_buf(win, buf)
  local s = {
    buf = buf,
    win = win,
    prev_win = prev_win,
    cwd = vim.fs.normalize(opts.cwd or fn.getcwd()),
    group = api.nvim_create_augroup("weld_replace_" .. buf, {}),
    marks = {},
    locs = {},
    regions = {},
    stamps = {},
    count = 0,
    row_offset = 0,
    debounce = assert(uv.new_timer()),
  }
  sessions[buf] = s
  setup_window(win)
  vim.bo[buf].filetype = "grug-far"
  if opts.transient then
    vim.bo[buf].bufhidden = "wipe"
  end

  for _, action in ipairs(M.actions) do
    vim.keymap.set("n", action.key, function()
      action.run(s)
    end, { buffer = buf, nowait = true, desc = action.text })
  end
  map_input_keys(s)

  local function on(events, callback, extra)
    api.nvim_create_autocmd(events, vim.tbl_extend("force", { group = s.group, buffer = buf, callback = callback }, extra or {}))
  end
  on("BufUnload", function()
    pcall(M.history_add, s)
    cancel_search(s)
    if s.write_job then
      bridge.cancel(s.write_job)
    end
    s.debounce:close()
    ts_clear(buf, true)
    highlight_match(s, nil)
    hide_range(s)
    sessions[buf] = nil
    api.nvim_del_augroup_by_id(s.group)
  end)

  on("BufEnter", function()
    show_range(s)
    highlight_match(s, cursor_location(s))
  end)
  on("BufLeave", function()
    highlight_match(s, nil)
    hide_range(s)
  end)
  on({ "CursorMoved", "CursorMovedI" }, function()
    show_top(s)
    mark_current(s)
    highlight_match(s, cursor_location(s))
  end)
  on("InsertLeave", function()
    if s.interpreter then
      search_on_change(s)
    end
  end)
  api.nvim_create_autocmd("WinResized", {
    group = s.group,
    callback = function()
      if vim.tbl_contains(vim.v.event.windows, win_of(s)) then
        render(s)
      end
    end,
  })

  render(s)
  fill_inputs(s, prefills)
  render(s)
  rename(s)
  api.nvim_win_set_cursor(win, { 1, 0 })
  vim.cmd("startinsert!")
  show_top(s)
  show_range(s)
  s.last_inputs = input_values(s)
  search(s)

  api.nvim_buf_attach(buf, false, {
    on_lines = vim.schedule_wrap(function(_, _, _, first, _, last)
      if not sessions[buf] then
        return
      end
      if first > header_row(s) then
        return mark_unsynced(s, first, last)
      end
      render(s)
      rename(s)
      show_range(s)
      -- With an interpreter the replacement is code: not while it is being typed.
      if not (s.interpreter and fn.mode():find("^i")) then
        search_on_change(s)
      end
    end),
  })
  return s
end

--- Close every search and replace buffer.
function M.close()
  for _, s in pairs(sessions) do
    close(s)
  end
end

function M.setup()
  vim.keymap.set({ "n", "x" }, "<leader>sr", function()
    local ext = vim.bo.buftype == "" and fn.expand("%:e") or ""
    M.open({ transient = true, prefills = { filesFilter = ext ~= "" and "*." .. ext or nil } })
  end, { desc = "Search and Replace" })

  for name, within in pairs({ GrugFar = false, GrugFarWithin = true }) do
    api.nvim_create_user_command(name, function(cmd)
      M.open({
        prefills = {},
        within = within,
        last_selection = cmd.range > 0,
        command = cmd.mods ~= "" and cmd.mods .. " split" or nil,
      })
    end, {
      nargs = "?",
      range = true,
      complete = function()
        return { "ripgrep" }
      end,
    })
  end
end

return M
