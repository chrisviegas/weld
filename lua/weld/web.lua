-- HTML and CSS as VS Code edits them. The servers are the same; what VS Code adds around them is here: which server a
-- character asks, where Emmet may answer, quotes after `=`, the end tag after `</`, and Enter between two tags.
-- Rules reimplemented from its emmet, html-language-features and suggest sources (MIT, Microsoft).
local M = {}
local api, fn = vim.api, vim.fn

local LANGS = { html = "html", css = "css", scss = "scss", less = "less" }

function M.lang(buf)
  return LANGS[vim.bo[buf or 0].filetype]
end

local last = {}
--- Where the cursor is ("text", "tag", "property", "value"...) and whether that is inside a style attribute.
function M.place()
  local buf, tick = api.nvim_get_current_buf(), api.nvim_buf_get_changedtick(0)
  local row, col = unpack(api.nvim_win_get_cursor(0))
  if last.buf ~= buf or last.tick ~= tick or last.row ~= row or last.col ~= col then
    local text = table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
    local offset = api.nvim_buf_get_offset(buf, row - 1) + col
    if vim.bo.fileformat == "dos" then offset = offset - row + 1 end
    last = { buf = buf, tick = tick, row = row, col = col }
    last.place, last.inline = require("weld.bridge").web_position(text, offset, M.lang(buf) or "html")
  end
  return last.place, last.inline
end

-- Completion -----------------------------------------------------------------

--- Whether typing `char` should ask `client`: each one is asked for its own characters only.
function M.wants(client, char)
  if char == "$" then return client.name == "cssls" and vim.bo.filetype == "scss" end
  if char == "@" and client.name == "cssls" then return vim.bo.filetype ~= "html" end
  -- Quotes and end tags come by themselves, see M.typed
  if client.name == "html" and (char == "=" or char == "/" and fn.getline("."):sub(1, fn.col(".") - 1):match("</$")) then
    return false
  end
  local provider = client.server_capabilities.completionProvider or {}
  return vim.list_contains(provider.triggerCharacters or {}, char)
end

--- Whether the menu may open on its own here: not in comments, and not for a bare number.
function M.quiet(word)
  local place = M.place()
  return place == "comment" or (place == "value" and word:match("^%d+$") ~= nil)
end

--- How to ask Emmet at the cursor: nil for not at all, else the language to read the line as.
function M.emmet(line, col)
  local place, inline = M.place()
  local before = line:sub(1, col)
  local allowed = place == "text" or place == "property"
    -- `m:10` is an abbreviation still; `margin: 10` is a value, where only colours and !important are
    or place == "value" and (before:match("[%s:]#%x*$") or before:match("!$") or before:match("^%s*[%w-]+:[%w-]+$"))
  if not allowed then return end
  return inline and "css" or vim.bo.filetype
end

--- Ask Emmet, which reads a style attribute as part of its tag and stays silent: there it gets that value alone.
function M.ask_emmet(client, params, reply, ctx)
  local before = ctx.line:sub(1, ctx.col)
  local outside = before:match("^.*[\"']") or ""
  local blank = (" "):rep(vim.str_utfindex(outside, client.offset_encoding))
  local uri = params.textDocument.uri .. ".css"
  client:notify("textDocument/didOpen", { textDocument = {
    uri = uri, languageId = "css", version = 1,
    text = ("\n"):rep(ctx.row - 1) .. blank .. before:sub(#outside + 1),
  } })
  params = vim.tbl_extend("force", params, { textDocument = { uri = uri } })
  local sent, id = client:request("textDocument/completion", params, reply, ctx.buf)
  client:notify("textDocument/didClose", { textDocument = { uri = uri } })
  return sent, id
end

--- VS Code compares an item with all it would replace, and only from the beginning of a word of the item: `my` does
--- not find `summary`, nor `.ca` find `canvas`.
function M.matches(item, line, start, col)
  local edit = item.textEdit
  local range = edit and (edit.range or edit.insert)
  local client = item.client_id and vim.lsp.get_client_by_id(item.client_id)
  if range and client then
    start = math.min(start, vim.str_byteindex(line, client.offset_encoding, range.start.character, false))
  end
  local first = vim.trim(line:sub(start + 1, col)):sub(1, 1):lower()
  if first == "" or first:byte() > 127 then return true end
  local text = item.filterText or item.label
  for at = 1, #text do
    local char, before = text:sub(at, at), text:sub(at - 1, at - 1)
    if char:lower() == first
      and (at == 1 or not before:match("%w") or not char:match("%w") or (char:match("%u") and before:match("%l"))) then
      return true
    end
  end
  return false
end

-- Typing ---------------------------------------------------------------------

local PAUSE_MS = 100 -- of VS Code: typing on, one gets to write the quotes and the tag oneself
local added -- { buf, row, col, line } right after quotes were added
local timer = assert(vim.uv.new_timer())

local function just_added()
  local row, col = unpack(api.nvim_win_get_cursor(0))
  return added ~= nil and vim.deep_equal(added, { api.nvim_get_current_buf(), row, col, api.nvim_get_current_line() })
end

local function insert(char)
  local client = vim.lsp.get_clients({ bufnr = 0, name = "html" })[1]
  if not client then return end
  local buf, tick, at = api.nvim_get_current_buf(), api.nvim_buf_get_changedtick(0), api.nvim_win_get_cursor(0)
  local params = vim.lsp.util.make_position_params(0, client.offset_encoding)
  params.kind = char == "=" and "autoQuote" or "autoClose"
  client:request("html/autoInsert", params, function(err, text)
    if err or type(text) ~= "string" or api.nvim_get_current_buf() ~= buf or fn.mode() ~= "i"
      or api.nvim_buf_get_changedtick(buf) ~= tick or not vim.deep_equal(at, api.nvim_win_get_cursor(0)) then
      return
    end
    local before, after = text:match("^(.-)%$%d(.*)$")
    before, after = before or text, after or ""
    local line = api.nvim_get_current_line()
    added = { buf, at[1], at[2] + #before, line:sub(1, at[2]) .. before .. after .. line:sub(at[2] + 1) }
    -- Typed rather than set, so that `.` repeats it
    api.nvim_feedkeys(before .. after .. vim.keycode("<C-g>U<Left>"):rep(fn.strchars(after)), "in", false)
  end, buf)
end

--- Quotes after an attribute's `=` and the end tag after `</`, both asked from the HTML server.
--- Returns whether what was typed is that very text.
function M.typed(char)
  timer:stop()
  if just_added() then return true end
  if vim.bo.filetype == "html" and (char == "=" or char == "/") then
    local tick = api.nvim_buf_get_changedtick(0)
    timer:start(PAUSE_MS, 0, vim.schedule_wrap(function()
      if fn.mode() == "i" and api.nvim_buf_get_changedtick(0) == tick then insert(char) end
    end))
  end
  return false
end

--- Whether `char` is a quote typed out of habit right after the quotes were added.
function M.swallows(char)
  if (char ~= '"' and char ~= "'") or not just_added() then return false end
  added = nil
  return true
end

--- Whether the cursor is right between a start tag and an end tag, where Enter opens a line of its own.
function M.between_tags(before, after)
  if vim.bo.filetype ~= "html" or not after:match("^</[%w:-]") then return false end
  return before:match("<%a[^<>]*>$") ~= nil and not before:match("/>$")
end

return M
