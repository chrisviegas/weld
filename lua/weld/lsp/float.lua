-- Derived from noice.nvim (Apache-2.0, folke): the hover and signature floats, with the options LazyVim gives them.
-- Every float of `vim.lsp.util` also stays clear of the tree and the bar, is as tall as its text and has no empty rows
-- below the last line.
local api, fn, lsp = vim.api, vim.fn, vim.lsp
local baseline = require("weld.lsp.baseline")
local M = {}

local NS = api.nvim_create_namespace("weld_lsp_float")
local MAX_WIDTH, MAX_HEIGHT = 120, 20
local SIGNATURE = "textDocument/signatureHelp"

-- Room --------------------------------------------------------------------------------------------

--- The first row of the bar at the bottom.
function M.bottom()
  return vim.o.lines - vim.o.cmdheight - (vim.o.laststatus > 0 and 1 or 0)
end

--- The columns a float at `col` (1-based) can take: those left of a tree at the right, unless it is opened in there.
function M.right(col)
  local right = vim.o.columns
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    local start = api.nvim_win_get_position(win)[2]
    local tree = vim.bo[api.nvim_win_get_buf(win)].filetype == "weld_explorer"
    if tree and start > 0 and start - 1 >= col and api.nvim_win_get_config(win).relative == "" then
      right = math.min(right, start - 1)
    end
  end
  return right
end

-- Contents ----------------------------------------------------------------------------------------

---@class weld.Doc what a float says
---@field lines string[]
---@field spans {first: integer, last: integer, lang: string}[] rows from `first` (0-based) up to `last`, in one language
---@field rules integer[] rows with a line across
---@field marks {row: integer, col: integer, end_col: integer, hl: string}[]

local function new_doc()
  return { lines = {}, spans = {}, rules = {}, marks = {} }
end

local ENTITIES = { nbsp = " ", lt = "<", gt = ">", amp = "&", quot = '"', apos = "'", ensp = " ", emsp = " " }
local TITLES = { "^%s*()Parameters:()", "^%s*()Return:()", "^%s*()See also:()" }

local function is_fence(line)
  return line:find("^%s*```") ~= nil
end

local function is_rule(line)
  return line:find("^%s*[%*%-_][%*%-_][%*%-_]+%s*$") ~= nil
end

local function add_rule(doc)
  doc.rules[#doc.rules + 1] = #doc.lines
  doc.lines[#doc.lines + 1] = ""
end

--- Add Markdown to `doc`: fences go away, blank lines come one at a time and rules are drawn.
---@param ft string the language of code that does not name one
local function add_markdown(doc, lines, ft)
  lines = vim.split(table.concat(lines, "\n"):gsub("</?pre>", "```"):gsub("\r", ""), "\n")
  local previous ---@type "text"|"code"|"rule"|nil
  local blank, i = false, 1
  while i <= #lines do
    local line = lines[i]
    if is_fence(line) then
      local lang = line:match("```%s*([^%s`{]+)") or ft
      local code = {}
      while lines[i + 1] and not is_fence(lines[i + 1]) do
        i = i + 1
        code[#code + 1] = lines[i]
      end
      i = i + 1 -- the closing fence
      if #code > 0 then
        if previous and previous ~= "rule" then
          doc.lines[#doc.lines + 1] = ""
        end
        doc.spans[#doc.spans + 1] = { first = #doc.lines, last = #doc.lines + #code, lang = lang }
        vim.list_extend(doc.lines, code)
        previous = "code"
      end
      blank = false
    elseif not line:find("%S") then
      blank = true
    elseif is_rule(line) then
      add_rule(doc)
      previous, blank = "rule", false
    else
      if previous == "code" or (blank and previous == "text") then
        doc.lines[#doc.lines + 1] = ""
      end
      line = line:gsub("&(%a+);", ENTITIES)
      local row, last = #doc.lines, doc.spans[#doc.spans]
      if previous == "text" and last and last.lang == "markdown" then
        last.last = row + 1
      else
        doc.spans[#doc.spans + 1] = { first = row, last = row + 1, lang = "markdown" }
      end
      doc.lines[row + 1] = line
      local function mark(pattern, hl)
        for from, to in line:gmatch(pattern) do
          doc.marks[#doc.marks + 1] = { row = row, col = from - 1, end_col = to - 1, hl = hl }
        end
      end
      mark("()|%S-|()", "@text.reference")
      mark("()@%S+()", "@parameter")
      mark("(){%S-}()", "@parameter")
      for _, pattern in ipairs(TITLES) do
        local from, to = line:match(pattern)
        if from then
          doc.marks[#doc.marks + 1] = { row = row, col = from - 1, end_col = to - 1, hl = "@text.title" }
        end
      end
      previous, blank = "text", false
    end
    i = i + 1
  end
end

--- Color rows `first` (0-based) up to `last` of `buf` as `filetype`. Not with the parser of the buffer: a doc has several
--- languages.
function M.highlight(buf, ns, first, last, filetype)
  local lang = vim.treesitter.language.get_lang(filetype) or filetype:lower()
  local ok, added = pcall(vim.treesitter.language.add, lang)
  if not ok or not added then
    return
  end
  local parser = vim.treesitter.languagetree.new(buf, lang, { injections = { php = "", html = "" } })
  parser:set_included_regions({ { { first, 0, last, 0 } } })
  parser:parse(true)
  parser:for_each_tree(function(tree, language)
    local query = vim.treesitter.query.get(language:lang(), "highlights")
    if not query then
      return
    end
    for id, node, metadata in query:iter_captures(tree:root(), buf, first, last) do
      local name = query.captures[id]
      if name ~= "spell" and name ~= "nospell" then
        local range = vim.treesitter.get_range(node, buf, metadata[id])
        api.nvim_buf_set_extmark(buf, ns, range[1], range[2], {
          end_row = range[4],
          end_col = range[5],
          strict = false,
          hl_group = name:sub(1, 1) ~= "_" and ("@%s.%s"):format(name, language:lang()) or nil,
          priority = (tonumber(metadata.priority) or 100) + 10,
          conceal = metadata[id] and metadata[id].conceal or metadata.conceal,
        })
      end
    end
  end)
end

local function draw(buf, doc, width)
  api.nvim_buf_clear_namespace(buf, NS, 0, -1)
  for _, span in ipairs(doc.spans) do
    M.highlight(buf, NS, span.first, span.last, span.lang == "markdown" and "markdown_inline" or span.lang)
  end
  for _, row in ipairs(doc.rules) do
    api.nvim_buf_set_extmark(buf, NS, row, 0, {
      virt_text = { { ("─"):rep(width), "@punctuation.special.markdown" } },
      virt_text_win_col = 0,
    })
  end
  for _, mark in ipairs(doc.marks) do
    api.nvim_buf_set_extmark(buf, NS, mark.row, mark.col, { end_col = mark.end_col, hl_group = mark.hl, priority = 200 })
  end
  baseline.paint(buf)
end

--- `gx` and `K` follow the link under the cursor.
local function map_links(buf)
  for _, lhs in ipairs({ "gx", "K" }) do
    vim.keymap.set("n", lhs, function()
      local line, col = api.nvim_get_current_line(), fn.col(".")
      for from, target, to in line:gmatch("()%[.-%]%((%S-)%)()") do
        if col >= from and col < to then
          return vim.ui.open(target)
        end
      end
      for from, target, to in line:gmatch("()|(%S-)|()") do
        if col >= from and col < to then
          return vim.cmd.help(target)
        end
      end
      api.nvim_feedkeys(lhs, "n", false)
    end, { buffer = buf, silent = true, desc = "Follow the link" })
  end
end

-- Windows -----------------------------------------------------------------------------------------

local blank ---@type integer? the buffer of the windows without text
local parts = {} ---@type table<integer, table<string, integer>> windows that go with a float: its edge and scrollbar

--- A window without text at column `col` of the float `win`; none without `config`.
local function part(win, name, group, config)
  local own = parts[win] or {}
  parts[win] = own
  local open = own[name] and api.nvim_win_is_valid(own[name])
  if not config then
    if open then
      api.nvim_win_close(own[name], true)
    end
    own[name] = nil
    return
  end
  config = vim.tbl_extend("force", { relative = "win", win = win, width = 1 }, config)
  if open then
    return api.nvim_win_set_config(own[name], config)
  end
  if not blank or not api.nvim_buf_is_valid(blank) then
    blank = api.nvim_create_buf(false, true)
  end
  config.style, config.focusable, config.noautocmd, config.border = "minimal", false, true, "none"
  own[name] = api.nvim_open_win(blank, false, config)
  vim.wo[own[name]].winhighlight = ("Normal:%s,EndOfBuffer:%s"):format(group, group)
end

local function is_doc(win)
  return vim.w[win].weld_lsp_float == "doc"
end

--- The scrollbar covers the last column of the float.
local function scrollbar(win)
  local height, width = api.nvim_win_get_height(win), api.nvim_win_get_width(win)
  local total = api.nvim_win_text_height(win, {}).all
  if height >= total then
    part(win, "bar")
    part(win, "thumb")
    return
  end
  local view = api.nvim_win_call(win, fn.winsaveview)
  local above = view.topline > 1 and api.nvim_win_text_height(win, { end_row = view.topline - 2 }).all or 0
  if view.skipcol > 0 then
    above = above + math.ceil(view.skipcol / width)
  end
  local size = math.max(1, math.floor(height * height / total + 0.5))
  local offset = math.floor(math.min((above + 1) / (total - height + 1), 1) * (height - size) + 0.5)
  local zindex = api.nvim_win_get_config(win).zindex
  -- 'foldcolumn' is within the width; the edge that a wrapped text leaves out comes after the border
  local col = width + (parts[win] and parts[win].edge and 1 or 0)
  part(win, "bar", "NoiceScrollbar", { row = 0, col = col, height = height, zindex = zindex + 2 })
  part(win, "thumb", "NoiceScrollbarThumb", { row = offset, col = col, height = size, zindex = zindex + 3 })
end

local settling = false

--- Keep the last line of an LSP float at the bottom, with no empty rows below it.
function M.settle(win)
  if settling or not (api.nvim_win_is_valid(win) and vim.w[win].weld_lsp_float) then
    return
  end
  settling = true
  pcall(api.nvim_win_call, win, function()
    local view = fn.winsaveview()
    if view.topline <= 1 and view.skipcol == 0 then
      return
    end
    local height = api.nvim_win_get_height(win)
    local start_row, last_row = view.topline - 1, api.nvim_buf_line_count(0) - 1
    while
      start_row < last_row
      and api.nvim_win_text_height(win, { start_row = start_row, end_row = start_row }).all == 0
    do
      start_row = start_row + 1
    end
    local below = api.nvim_win_text_height(win, { start_row = start_row, start_vcol = view.skipcol }).all
    if below < height then
      vim.cmd("normal! " .. (height - below) .. "\25")
      api.nvim__redraw({ win = win, valid = false })
    end
  end)
  settling = false
end

--- Neovim's size counts rows cut at any character, and lines break between words; its side does not know the screen.
---@param at {row: integer, col: integer} the cursor on the screen
local function place(win, at, max_height)
  local config = api.nvim_win_get_config(win)
  if config.relative == "" then
    return
  end
  local doc = is_doc(win)
  local air = doc and 2 or 0 -- blank columns at each side
  local border = 0
  if not doc and type(config.border) == "table" then
    border = 1
  end
  local right = M.right(at.col)
  local width = math.min(config.width, right - 2 * math.max(air, border))
  -- One of the two blank columns of a doc is the border's; the other is 'foldcolumn' and the end of the window. A text
  -- that wraps would go on into that end, so it has a window of its own.
  local inner, wraps = width, false
  if doc then
    for _, line in ipairs(api.nvim_buf_get_lines(api.nvim_win_get_buf(win), 0, -1, false)) do
      wraps = wraps or api.nvim_strwidth(line) > width
    end
    inner = width + (wraps and 1 or 2)
  end
  api.nvim_win_set_width(win, inner)
  local rows = math.min(api.nvim_win_text_height(win, {}).all, max_height or math.huge)
  local above, below = at.row - 1 - 2 * border, M.bottom() - at.row - 2 * border
  local down = below > above or doc and rows <= below
  rows = math.max(1, math.min(rows, down and below or above))
  api.nvim_win_set_config(win, {
    relative = "editor",
    anchor = "NW",
    width = inner,
    height = rows,
    row = down and at.row or at.row - 1 - rows - 2 * border,
    col = math.max(0, math.min(at.col - 1 - air, right - width - 2 * math.max(air, border))),
  })
  if doc then
    part(win, "edge", "NormalFloat", wraps and { row = 0, col = width + 2, height = rows, zindex = config.zindex + 1 } or nil)
    scrollbar(win)
  end
end

local open = lsp.util.open_floating_preview

---@param doc weld.Doc
local function open_doc(doc, opts)
  while doc.lines[#doc.lines] == "" and doc.rules[#doc.rules] ~= #doc.lines - 1 do
    doc.lines[#doc.lines] = nil
  end
  opts.border, opts.title = { "", "", "", " ", "", "", "", " " }, nil
  opts.max_width = math.min(opts.max_width or MAX_WIDTH, MAX_WIDTH)
  opts.max_height = math.min(opts.max_height or MAX_HEIGHT, MAX_HEIGHT)
  opts.wrap_at = opts.wrap_at or vim.o.columns
  opts.close_events = opts.close_events or { "CursorMoved", "CursorMovedI", "InsertCharPre", "InsertEnter" }
  local lines = vim.list_slice(doc.lines)
  if lines[1] == "" then
    lines[1] = " " -- Neovim would drop it, and the rows would not be those of `doc`
  end
  local at = fn.screenpos(0, fn.line("."), fn.col("."))
  if at.row == 0 then
    at = { row = fn.screenrow(), col = fn.screencol() }
  end
  local buf, win = open(lines, nil, opts)
  if vim.w[win].weld_lsp_float and not opts._update_win then
    return buf, win -- it was already open and now has the focus
  end
  if not opts._update_win then
    vim.w[win].weld_lsp_float = "doc"
    vim.bo[buf].filetype = "weld_docs"
    for name, value in pairs({
      foldcolumn = "1", scrolloff = 0, spell = false, conceallevel = 3, concealcursor = "nvic", breakindent = false,
      winhighlight = "FloatBorder:NormalFloat,FoldColumn:NormalFloat",
    }) do
      api.nvim_set_option_value(name, value, { scope = "local", win = win })
    end
    map_links(buf)
  end
  -- `open` keeps the text inside the window it comes from; a doc may be as wide as the screen
  local width = math.max(1, math.min(fn.max(vim.tbl_map(api.nvim_strwidth, doc.lines)), opts.max_width))
  draw(buf, doc, width)
  api.nvim_win_set_width(win, width)
  place(win, at, opts.max_height)
  return buf, win
end

---@diagnostic disable-next-line: duplicate-set-field
function M.open(contents, syntax, opts)
  opts = opts or {}
  local ft = vim.bo.filetype
  if syntax == "plaintext" and opts.focus_id == "textDocument/hover" then
    contents = vim.list_extend(vim.list_extend({ "```" }, contents), { "```" })
    syntax = "markdown"
  end
  if syntax == "markdown" then
    local doc = new_doc()
    add_markdown(doc, baseline.replace(contents), ft)
    if #doc.lines > 0 then
      return open_doc(doc, opts)
    end
  end
  local at = fn.screenpos(0, fn.line("."), fn.col("."))
  local buf, win = open(contents, syntax, opts)
  if vim.w[win].weld_lsp_float or opts._update_win then
    return buf, win
  end
  vim.w[win].weld_lsp_float = "text"
  vim.wo[win].scrolloff = 0
  if (opts.relative or "cursor") == "cursor" and at.row > 0 and not opts.height then
    place(win, at, opts.max_height)
  end
  return buf, win
end

-- Signature help ----------------------------------------------------------------------------------

--- The bytes of `label` that parameter `index` (1-based) takes.
---@return integer? from
---@return integer? to
local function parameter_range(signature, index)
  local label, parameters = signature.label, signature.parameters
  if type(parameters[index].label) == "table" then
    local from, to = unpack(parameters[index].label)
    return vim.str_byteindex(label, "utf-16", from, false), vim.str_byteindex(label, "utf-16", to, false)
  end
  local from = label:find("(", 1, true) or 0 -- a name may also be in that of the function
  for i = 1, index do
    local start, stop = label:find(parameters[i].label, from + 1, true)
    if not start then
      return
    elseif i == index then
      return start - 1, stop
    end
    from = stop
  end
end

local function documentation(value)
  return type(value) == "string" and value ~= "" and vim.split(value, "\n")
    or type(value) == "table" and value.value ~= "" and lsp.util.convert_input_to_markdown_lines(value)
    or {}
end

---@param signatures {signature: table, active: boolean, parameter: any}[]
---@return weld.Doc
---@return integer row of the active one
local function signature_doc(signatures, ft)
  local doc, shown = new_doc(), 0
  for i, item in ipairs(signatures) do
    local signature = item.signature
    local parameters = type(signature.parameters) == "table" and signature.parameters or {}
    if i > 1 then
      if doc.lines[#doc.lines] ~= "" then
        doc.lines[#doc.lines + 1] = ""
      end
      add_rule(doc)
    end
    local row = #doc.lines
    vim.list_extend(doc.lines, vim.split(signature.label, "\n"))
    doc.spans[#doc.spans + 1] = { first = row, last = #doc.lines, lang = ft }
    if item.active then
      shown = row
      local index = type(signature.activeParameter) == "number" and signature.activeParameter or item.parameter
      index = type(index) == "number" and parameters[index + 1] and index + 1 or 1
      local from, to = nil, nil
      if parameters[index] then
        from, to = parameter_range(signature, index)
      end
      local start = 0
      for offset, line in ipairs(from and vim.split(signature.label, "\n") or {}) do
        local first, last = math.max(from - start, 0), math.min(to - start, #line)
        if first < last then
          doc.marks[#doc.marks + 1] = { row = row + offset - 1, col = first, end_col = last, hl = "LspSignatureActiveParameter" }
        end
        start = start + #line + 1
      end
    end
    local about = documentation(signature.documentation)
    if #about > 0 then
      add_rule(doc)
      add_markdown(doc, baseline.replace(about), ft)
    end
    local list = {}
    for _, parameter in ipairs(parameters) do
      local text = documentation(parameter.documentation)
      if type(parameter.documentation) == "string" or type(parameter.documentation) == "table" then
        local label = parameter.label
        if type(label) == "table" then
          label = signature.label:sub(
            vim.str_byteindex(signature.label, "utf-16", label[1], false) + 1,
            vim.str_byteindex(signature.label, "utf-16", label[2], false)
          )
        end
        list[#list + 1] = vim.trim(("- `[%s]` %s"):format(label, table.concat(text, "\n")))
      end
    end
    if #list > 0 then
      if #about == 0 then
        doc.lines[#doc.lines + 1] = ""
      end
      add_markdown(doc, baseline.replace(vim.split(table.concat(list, "\n"), "\n")), ft)
    end
  end
  return doc, shown
end

--- The character before the cursor, blanks aside.
local function typed()
  return vim.trim(api.nvim_get_current_line():sub(1, api.nvim_win_get_cursor(0)[2])):sub(-1)
end

---@param trigger? table<string, boolean> characters that keep the float open while the cursor is after one of them
local function request_signature(opts, trigger)
  local buf, win = api.nvim_get_current_buf(), api.nvim_get_current_win()
  local cursor = api.nvim_win_get_cursor(win)
  lsp.buf_request_all(buf, SIGNATURE, function(client)
    return lsp.util.make_position_params(win, client.offset_encoding)
  end, function(replies)
    if api.nvim_get_current_win() ~= win or api.nvim_get_current_buf() ~= buf
      or not vim.deep_equal(api.nvim_win_get_cursor(win), cursor) then
      return
    end
    local signatures = {}
    local ids = vim.tbl_keys(replies)
    table.sort(ids)
    for _, id in ipairs(ids) do
      local result = replies[id].result
      local list = type(result) == "table" and type(result.signatures) == "table" and result.signatures or {}
      local active = type(result) == "table" and type(result.activeSignature) == "number" and result.activeSignature or 0
      active = list[active + 1] and active or 0
      for i, signature in ipairs(list) do
        signatures[#signatures + 1] = { signature = signature, active = i == active + 1, parameter = result.activeParameter }
      end
    end
    if #signatures == 0 then
      if not trigger and not opts.silent then
        vim.notify("No signature help available")
      end
      return
    end
    local doc, row = signature_doc(signatures, vim.bo[buf].filetype)
    opts.focus_id = SIGNATURE
    if trigger then
      opts.focus, opts.close_events = false, {}
    end
    local _, float = open_doc(doc, opts)
    if row > 0 and float ~= api.nvim_get_current_win() and api.nvim_win_text_height(float, {}).all > api.nvim_win_get_height(float) then
      api.nvim_win_call(float, function()
        fn.winrestview({ topline = row + 1, lnum = row + 1 })
      end)
      M.settle(float)
      scrollbar(float)
    end
    if trigger then
      api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "InsertEnter" }, {
        group = api.nvim_create_augroup("weld_lsp_signature_close", { clear = true }),
        buffer = buf,
        callback = function()
          if not api.nvim_win_is_valid(float) then
            return true
          elseif not trigger[typed()] then
            api.nvim_win_close(float, true)
            return true
          end
        end,
      })
    end
  end)
end

function M.signature_help(opts)
  request_signature(vim.deepcopy(opts or {}))
end

local debounce = assert(vim.uv.new_timer())

--- Show the signature after a character that starts or parts arguments.
local function check_signature()
  debounce:stop()
  local char = typed()
  if char == "" or char:find("[%w_]") then
    return
  end
  local chars = {}
  for _, client in ipairs(lsp.get_clients({ bufnr = 0, method = SIGNATURE })) do
    for _, trigger in ipairs(vim.tbl_get(client.server_capabilities, "signatureHelpProvider", "triggerCharacters") or {}) do
      chars[trigger] = true
    end
  end
  if chars[char] then
    debounce:start(50, 0, vim.schedule_wrap(function()
      if api.nvim_get_mode().mode:find("^[is]") and chars[typed()] then
        request_signature({}, chars)
      end
    end))
  end
end

-- Setup -------------------------------------------------------------------------------------------

local function highlights()
  api.nvim_set_hl(0, "NoiceScrollbar", { link = "PmenuSbar", default = true })
  api.nvim_set_hl(0, "NoiceScrollbarThumb", { link = "PmenuThumb", default = true })
  api.nvim_set_hl(0, "LspReferenceTarget", {}) -- the word a hover is about is not marked
end

function M.setup()
  highlights()
  lsp.util.open_floating_preview = M.open
  lsp.buf.signature_help = M.signature_help

  local group = api.nvim_create_augroup("weld_lsp_float", { clear = true })
  local function on(event, callback, pattern)
    api.nvim_create_autocmd(event, { group = group, pattern = pattern, callback = callback })
  end
  on("ColorScheme", highlights)
  on("WinScrolled", function()
    for key in pairs(vim.v.event) do
      local win = tonumber(key)
      if win and api.nvim_win_is_valid(win) and vim.w[win].weld_lsp_float then
        M.settle(win)
        if is_doc(win) then
          scrollbar(win)
        end
      end
    end
  end)
  on("WinClosed", function(ev)
    local win = tonumber(ev.match)
    local own = win and parts[win]
    if own then
      parts[win] = nil
      for _, other in pairs(own) do
        if api.nvim_win_is_valid(other) then
          api.nvim_win_close(other, true)
        end
      end
    end
  end)
  on("CursorMoved", function()
    M.settle(api.nvim_get_current_win())
  end)
  on({ "TextChangedI", "TextChangedP", "InsertEnter" }, check_signature)
  on("ModeChanged", check_signature, "*:s")
end

return M
