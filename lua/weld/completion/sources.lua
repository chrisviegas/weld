-- Derived from blink.cmp (MIT, Liam Dyer); Lua module names from lazydev.nvim (Apache-2.0, Folke Lemaitre)
-- Where completion items come from. A source is { triggers, enabled?, offset?, get, resolve? }:
-- `get(ctx, reply)` answers { items, forward, backward }; `forward`/`backward` mean the list is incomplete when
-- the keyword grows/shrinks, so it has to be asked again. It may return a cancel function.
local M = {}
local api, fn, uv = vim.api, vim.fn, vim.uv
local Kind = vim.lsp.protocol.CompletionItemKind
local Format = vim.lsp.protocol.InsertTextFormat

local function rust()
  return require("weld.bridge")
end

local function web()
  return require("weld.web")
end

function M.parse_snippet(text)
  local ok, parsed = pcall(vim.lsp._snippet_grammar.parse, text)
  return ok and parsed or nil
end

function M.cmdtype(types)
  local mode = api.nvim_get_mode().mode
  if mode ~= "c" and fn.win_gettype() ~= "command" then return false end
  return not types or types:find(mode == "c" and fn.getcmdtype() or fn.getcmdwintype(), 1, true) ~= nil
end

-- LSP -----------------------------------------------------------------------

local function clients()
  return vim.lsp.get_clients({ bufnr = 0, method = "textDocument/completion" })
end

local color_groups = {}
local function color_group(item)
  local doc = item.kind == Kind.Color and item.documentation
  local hex = type(doc) == "table" and doc.value or doc
  if type(hex) ~= "string" or not hex:match("^#%x%x%x%x%x%x$") then return end
  local name = "HexColor" .. hex:sub(2)
  if not color_groups[name] then
    color_groups[name] = true
    api.nvim_set_hl(0, name, { fg = hex })
  end
  return name
end

local function lsp_response(ctx, client, result)
  local defaults = result.itemDefaults or {}
  local items = {}
  for _, item in ipairs(result.items or result) do
    -- lua_ls answers buffer words as Text; the buffer source already covers those.
    if client.name ~= "lua_ls" or item.kind ~= Kind.Text then
      item.client_id = client.id
      item.cursor_column = ctx.col
      if ctx.web then item.sortText = item.sortText or item.label end
      if item.deprecated or (item.tags and vim.list_contains(item.tags, 1)) then item.score_offset = -2 end
      for _, key in ipairs({ "commitCharacters", "insertTextFormat", "insertTextMode", "data" }) do
        if item[key] == nil then item[key] = defaults[key] end
      end
      local range = defaults.editRange
      if range and not item.textEdit then
        item.textEdit = {
          newText = item.textEditText or item.insertText or item.label,
          insert = range.insert, replace = range.replace, range = not range.replace and range or nil,
        }
      end
      if client.name == "tailwindcss" or client.name == "cssls" then
        item.color_group = color_group(item)
      end
      items[#items + 1] = item
    end
  end
  return { items = items, forward = result.isIncomplete or false, backward = true }
end

-- lua_ls repeats the detail inside the documentation, usually as a code block: show it once.
local function split_lua_doc(item)
  local detail, doc = item.detail, type(item.documentation) == "table" and item.documentation.value
  if not doc or not detail or detail == "" then return end
  doc, detail = doc:gsub("[\r\n]+", "\n"), detail:gsub("[\r\n]+", "\n")
  local at = doc:find(detail, 1, true)
  if not at then return end
  item.detail, item.documentation.value = "", doc
  local from = 1
  while true do
    local open, body = doc:find("```[^\n]*\n", from)
    if not open or open > at then return end
    local close, stop = doc:find("\n%s*```", body)
    if not close then return end
    if at < close then
      item.detail = doc:sub(body + 1, close - 1)
      item.documentation.value = vim.trim(doc:sub(1, open - 1) .. doc:sub(stop + 1))
      return
    end
    from = stop + 1
  end
end

--- The request for one client, or nil when it has nothing to say about this place in a web page.
local function lsp_request(ctx, client)
  local char = ctx.trigger.char
  local provider = client.server_capabilities.completionProvider or {}
  if ctx.web and char and not web().wants(client, char) then return end
  local params = vim.lsp.util.make_position_params(0, client.offset_encoding)
  params.context = char and vim.list_contains(provider.triggerCharacters or {}, char)
      and { triggerKind = 2, triggerCharacter = char }
    or { triggerKind = 1 }
  local function send(asked)
    return function(reply) return client:request("textDocument/completion", asked, reply, ctx.buf) end
  end
  if ctx.web and client.name == "emmet_language_server" then
    local lang = web().emmet(ctx.line, ctx.col)
    if not lang then return end
    if lang ~= vim.bo[ctx.buf].filetype then
      return function(reply) return web().ask_emmet(client, params, reply, ctx) end
    end
  elseif ctx.web and client.name == "cssls" then
    -- vscode-langservers-extracted offers no variables after their `$` or `--`, only in front of it
    local typed = ctx.line:sub(1, ctx.col):match("%$[%w_-]*$") or ctx.line:sub(1, ctx.col):match("%f[%w-]%-%-[%w_-]*$")
    if typed and web().place() == "value" then
      params.position.character = params.position.character - #typed
      return send(params), ctx.col - #typed
    end
  end
  return send(params)
end

local lsp_cache = {}
M.lsp = {
  triggers = function()
    local chars = {}
    for _, client in ipairs(clients()) do
      vim.list_extend(chars, (client.server_capabilities.completionProvider or {}).triggerCharacters or {})
    end
    if web().lang() then
      chars[#chars + 1] = "$"
      chars = vim.tbl_filter(function(char)
        return vim.iter(clients()):any(function(client) return web().wants(client, char) end)
      end, chars)
    end
    return chars
  end,
  get = function(ctx, reply)
    local answer = { items = {}, forward = false, backward = false }
    local requests, pending = {}, 1
    local function add(response)
      vim.list_extend(answer.items, response.items)
      answer.forward = answer.forward or response.forward
      answer.backward = answer.backward or response.backward
      pending = pending - 1
      if pending == 0 then reply(answer) end
    end
    for _, client in ipairs(clients()) do
      pending = pending + 1
      local cached = lsp_cache[client.id]
      if cached and cached.id == ctx.id and (cached.col == ctx.col or (cached.col < ctx.col and not cached.forward)) then
        add(cached)
      else
        local send, col = lsp_request(ctx, client)
        local sent, id
        if send then
          sent, id = send(function(err, result)
            if err or not result then return add({ items = {}, forward = true, backward = true }) end
            local response = lsp_response(ctx, client, result)
            for _, item in ipairs(col and response.items or {}) do
              local range = item.textEdit and (item.textEdit.range or item.textEdit.insert)
              -- It may cover what is typed already, or stop where it was asked
              if not range or range["end"].character <= col then item.cursor_column = col end
            end
            response.id, response.col = ctx.id, ctx.col
            lsp_cache[client.id] = response
            add(response)
          end)
        end
        if sent then requests[client] = id else add({ items = {}, forward = true, backward = true }) end
      end
    end
    add({ items = {} })
    return function()
      for client, id in pairs(requests) do client:cancel_request(id) end
    end
  end,
  resolve = function(item, reply)
    local client = vim.lsp.get_client_by_id(item.client_id)
    if not client or not (client.server_capabilities.completionProvider or {}).resolveProvider then return reply(item) end
    local request = vim.deepcopy(item)
    for _, key in ipairs({ "score_offset", "source", "cursor_column", "client_id", "color_group" }) do request[key] = nil end
    local sent = client:request("completionItem/resolve", request, function(err, resolved)
      if err or not resolved then return reply(item) end
      if not resolved.detail and resolved.insertTextFormat == Format.Snippet and item.insertText then
        resolved.detail = tostring(M.parse_snippet(item.insertText) or item.insertText)
      end
      if client.name == "lua_ls" then split_lua_doc(resolved) end
      reply(resolved)
    end)
    if not sent then reply(item) end
  end,
}

-- Paths ----------------------------------------------------------------------

local NAME = "[^/\\:*?<>'\"`|]"
local PATH = vim.regex(([[\%(\%(/PAT1*[^/\\\\:\\*?<>\'"`\\| .~]\)\|\%(/\.\.\)\)*/\zePAT2*$]])
  :gsub("PAT1", "\\%%([^/\\\\:\\*?<>'\"`\\|]\\)")
  :gsub("PAT2", "\\%%([^/\\\\:\\*?<>'\"`\\| ]\\)"))

local function path_dir(ctx)
  local before = ctx.line:sub(1, ctx.start + (ctx.col == ctx.start and 0 or 1))
  local at = PATH:match_str(before)
  if not at then return end
  local dir, prefix = before:sub(at + 2):gsub(NAME .. "*$", ""), before:sub(1, at + 1)
  local cwd = ctx.mode == "cmdline" and fn.getcwd() or fn.expand(("#%d:p:h"):format(ctx.buf))
  if prefix:match("%.%./$") then return fn.resolve(cwd .. "/../" .. dir) end
  if prefix:match("%./$") or prefix:match("[\"']$") then return fn.resolve(cwd .. "/" .. dir) end
  if prefix:match("~/$") then return fn.resolve(fn.expand("~") .. "/" .. dir) end
  local env = prefix:match("%${([%w_]+)}/$") or prefix:match("%$([%w_]+)/$")
  if env and vim.env[env] then return fn.resolve(vim.env[env] .. "/" .. dir) end
  -- A lone slash is a root path unless it closes a word, a URL scheme, a tag, a division or a comment.
  if prefix:match("%a:?/$") or prefix:match("%a://$") or prefix:match("</$") or prefix:match("[%d%)]%s*/$") then return end
  if prefix:match("^[%s/]*$") and vim.bo.filetype ~= "" and vim.bo.commentstring:match("/[/*]") then return end
  return fn.resolve("/" .. dir)
end

--- Column (0-based) where the last path component starts.
local function last_part(before)
  for at = #before, 1, -1 do
    local char = before:sub(at, at)
    if char == "/" or (char == "\\" and not before:sub(at + 1, at + 1):match("[ \"'`$&*(){}|;:<>?%[%]]")) then return at end
  end
  return 0
end

local MAX_PATHS = 10000
M.path = {
  triggers = function() return { "/", ".", "\\" } end,
  offset = 3,
  get = function(ctx, reply)
    local none = { items = {} }
    local dir = path_dir(ctx)
    if not dir then return reply(none) end
    local hidden = ctx.line:sub(ctx.start, ctx.start) == "."
    local start = last_part(ctx.line:sub(1, ctx.col))
    local slash = ctx.line:sub(ctx.col + 1, ctx.col + 1) == "/" and 1 or 0
    uv.fs_scandir(dir, vim.schedule_wrap(function(err, handle)
      if err or not handle then return reply(none) end
      local items = {}
      while true do
        local name, type = uv.fs_scandir_next(handle)
        if not name then break end
        if hidden or name:sub(1, 1) ~= "." then
          local folder = type == "directory"
          local text = folder and name .. "/" or name
          items[#items + 1] = {
            label = text, insertText = text, kind = folder and Kind.Folder or Kind.File,
            sortText = (folder and "1" or "2") .. name:lower(),
            path = dir .. "/" .. name,
            textEdit = { newText = text, range = {
              start = { line = ctx.row - 1, character = start },
              ["end"] = { line = ctx.row - 1, character = ctx.col + (folder and slash or 0) },
            } },
          }
          if #items == MAX_PATHS then
            vim.notify(MAX_PATHS .. " path completions reached, further files ignored", vim.log.levels.INFO)
            break
          end
        end
      end
      reply({ items = items })
    end))
  end,
  resolve = function(item, reply)
    reply = vim.schedule_wrap(reply)
    if item.kind == Kind.Folder then return reply(item) end
    uv.fs_open(item.path, "r", 438, function(err, fd)
      if err or not fd then return reply(item) end
      uv.fs_read(fd, 1024, 0, function(read_err, data)
        uv.fs_close(fd)
        if read_err or not data then return reply(item) end
        reply(vim.tbl_extend("force", item, {
          documentation = data:find("\0") and { kind = "plaintext", value = "Binary file" }
            or { kind = "markdown", value = "```" .. (item.label:match("%.([^.]+)$") or "") .. "\n" .. data .. "```" },
        }))
      end)
    end)
  end,
}

-- Snippets -------------------------------------------------------------------

M.snippets = {
  offset = -1,
  get = function(ctx, reply)
    local snippets = require("weld.snippets")
    local before = ctx.line:sub(1, ctx.col)
    local items = {}
    for _, entry in ipairs(ctx.web and snippets.own(vim.bo[ctx.buf].filetype) or snippets.list(vim.bo[ctx.buf].filetype)) do
      -- Reuse what is already typed of the prefix, even symbols a keyword cannot hold (`#!`, `!!!`).
      local start = ctx.start
      for length = #entry.prefix, 1, -1 do
        if before:sub(-length) == entry.prefix:sub(1, length) then
          start = ctx.col - length
          break
        end
      end
      local body = snippets.variables(entry.body)
      items[#items + 1] = {
        label = entry.prefix, kind = Kind.Snippet, insertTextFormat = Format.Snippet, insertText = body,
        description = entry.description,
        textEdit = { newText = body, range = {
          start = { line = ctx.row - 1, character = start },
          ["end"] = { line = ctx.row - 1, character = ctx.col },
        } },
      }
    end
    reply({ items = items })
  end,
  resolve = function(item, reply)
    reply(vim.tbl_extend("force", item, {
      detail = tostring(M.parse_snippet(item.insertText) or item.insertText),
      documentation = { kind = "markdown", value = item.description or "" },
    }))
  end,
}

-- Buffer words ---------------------------------------------------------------

local MAX_BUFFER, MAX_BUFFERS = 200000, 500000
local words_cache = {}

local function buffer_words(buf, skip)
  local tick = api.nvim_buf_get_changedtick(buf)
  local cached = words_cache[buf]
  if cached and cached.tick == tick and cached.skip == skip then return cached.words end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  if skip and buf == api.nvim_get_current_buf() then
    local row, col = unpack(api.nvim_win_get_cursor(0))
    local line = lines[row]
    lines[row] = line:sub(1, col):gsub("[%w_\\-]*$", "") .. " " .. line:sub(col + 1):gsub("^[%w_\\-]*", "")
  end
  local words = rust().complete_words(table.concat(lines, "\n"))
  words_cache[buf] = { tick = tick, skip = skip, words = words }
  return words
end

M.buffer = {
  offset = -3,
  enabled = function() return not M.cmdtype() or M.cmdtype("/?") end,
  get = function(_, reply)
    local search = M.cmdtype("/?")
    local current = api.nvim_get_current_buf()
    local bufs, seen = { current }, { [current] = true }
    if not search then
      if vim.bo.buftype == "nofile" then bufs = {} end
      for _, win in ipairs(api.nvim_list_wins()) do
        local buf = api.nvim_win_get_buf(win)
        if not seen[buf] and vim.bo[buf].buftype ~= "nofile" then
          seen[buf] = true
          bufs[#bufs + 1] = buf
        end
      end
    end
    local known, items, total, cache = {}, {}, 0, {}
    for _, buf in ipairs(bufs) do
      local size = api.nvim_buf_get_offset(buf, api.nvim_buf_line_count(buf))
      if size >= 0 and size < MAX_BUFFER and total + size <= MAX_BUFFERS then
        total = total + size
        for _, word in ipairs(buffer_words(buf, not search)) do
          if not known[word] then
            known[word] = true
            items[#items + 1] = { label = word, insertText = word, kind = Kind.Text, insertTextFormat = Format.PlainText }
          end
        end
        cache[buf] = words_cache[buf]
      end
    end
    words_cache = cache
    reply({ items = items })
  end,
}

-- Lua modules in require() ----------------------------------------------------

M.lazydev = {
  triggers = function() return { '"', "'", ".", "/" } end,
  offset = 100,
  enabled = function() return #vim.lsp.get_clients({ bufnr = 0, name = "lua_ls" }) > 0 end,
  get = function(ctx, reply)
    local before = ctx.line:sub(1, ctx.col)
    local typed = before:match("%-%-%-%s*@module%s*[\"']([%w%.%-_/]*)$")
      or before:match("require%s*,?%s*%(?%s*['\"]([%w%.%-_/]*)$")
    if not typed then return reply({ items = {} }) end
    local slashes, name = typed:find("/", 1, true), typed:gsub("/", ".")
    local items = {}
    local function add(module, path)
      local item = items[module]
      if not item then
        local last = module:match("[^.]*$")
        item = {
          label = slashes and module:gsub("%.", "/") or module, insertText = last,
          kind = Kind.Module, insertTextFormat = Format.PlainText,
          documentation = { kind = "markdown", value = "# Plugins:" },
          textEdit = { newText = last, range = {
            start = { line = ctx.row - 1, character = ctx.start },
            ["end"] = { line = ctx.row - 1, character = ctx.col },
          } },
        }
        items[module] = item
      end
      local plugin = path:match("([^/]+)/lua/")
      if plugin then item.documentation.value = item.documentation.value .. "\n- `" .. plugin .. "`" end
    end
    if not name:find(".", 1, true) then
      for _, module in ipairs(vim.loader.find("*", { all = true, rtp = true })) do add(module.modname, module.modpath) end
    else
      local parent = name:gsub("%.[^.]*$", "")
      for _, dir in ipairs(api.nvim_get_runtime_file("lua/" .. parent:gsub("%.", "/") .. "/", true)) do
        for child, type in vim.fs.dir(dir) do
          local path = vim.fs.joinpath(dir, child)
          if child:match("%.lua$") and child ~= "init.lua" then
            add(parent .. "." .. child:sub(1, -5), path)
          elseif type == "directory" and (uv.fs_stat(path .. "/init.lua") or not child:find(".", 1, true)) then
            add(parent .. "." .. child, path)
          end
        end
      end
    end
    reply({ items = vim.tbl_values(items) })
  end,
}

-- Command line ----------------------------------------------------------------

local PATH_TYPES = { dir = true, dir_in_path = true, file = true, file_in_path = true, runtime = true }
local BUFFER_TYPES = { buffer = true, diff_buffer = true }
local SEARCH_COMMANDS = {
  substitute = true, global = true, vglobal = true, vimgrep = true, vimgrepadd = true,
  grep = true, grepadd = true, lvimgrep = true, lvimgrepadd = true,
}
local MODIFIERS = {
  p = "full path", h = "directory (head)", t = "filename (tail)", r = "basename (root, no ext)", e = "extension",
  s = "substitute first occurrence", gs = "substitute all occurrences", S = "escape for shell",
  ["~"] = "relative to home directory", ["."] = "relative to current directory",
}
local MODIFIER = vim.regex([[\v(\s+|'|")((\%|#\d*|\<\w+\>)(:(h|p|t|r|e|s|S|gs|\~|\.)?)*)\<?(\s+|'|"|$)]])

local function in_search_command()
  if not M.cmdtype(":") then return false end
  local line = api.nvim_get_mode().mode == "c" and fn.getcmdline() or api.nvim_get_current_line()
  -- nvim_parse_cmd reads a half-typed pattern as something else entirely.
  if line == "" or select(2, line:gsub("['\"]", "")) % 2 == 1 or line:match("[/?&]%s*$")
    or line:match("%([^)]*$") or line:match("{[^}]*$") then
    return false
  end
  local ok, cmd = pcall(api.nvim_parse_cmd, line, {})
  return ok and SEARCH_COMMANDS[cmd.cmd] and cmd.args ~= nil and #cmd.args > 0 or false
end

--- Split into command and arguments; paths may hold escaped spaces.
local function split_args(line, paths)
  line = line:gsub("^%s+", "")
  if not paths then return vim.split(line, " ", { plain = true }) end
  local args, current, escaping = {}, "", false
  for char in line:gmatch(".") do
    if char == " " and not escaping then
      args[#args + 1], current = current, ""
    else
      current = current .. char
      escaping = char == "\\" and not escaping
    end
  end
  args[#args + 1] = current
  return args
end

--- Shortest path suffix that tells each path from the others.
local function unique_suffixes(paths)
  local result, parts, count = {}, {}, {}
  for _, path in ipairs(paths) do
    parts[path] = vim.split(path, "/", { plain = true })
    for depth = 1, #parts[path] do
      local suffix = table.concat(parts[path], "/", #parts[path] - depth + 1)
      count[suffix] = (count[suffix] or 0) + 1
    end
  end
  for _, path in ipairs(paths) do
    for depth = 1, #parts[path] do
      local suffix = table.concat(parts[path], "/", #parts[path] - depth + 1)
      result[path] = suffix
      if count[suffix] == 1 then break end
    end
  end
  return result
end

local function call_custom(name, prefix, line, col)
  if name:find("^s:") or name:lower():find("^<sid>") then return {} end
  local ok, result
  if vim.startswith(name, "v:lua.") then
    ok, result = pcall(fn.luaeval, name:sub(7) .. "(unpack(_A))", { prefix, line, col })
  else
    ok, result = pcall(fn.call, name, { prefix, line, col })
  end
  if not ok then error(result) end
  return type(result) == "string" and vim.split(result, "\n") or result or {}
end

local help_tags
local function help_completions(prefix)
  if not help_tags then
    help_tags = {}
    for _, file in ipairs(api.nvim_get_runtime_file("doc/tags", true)) do
      for line in io.lines(file) do help_tags[#help_tags + 1] = line:match("^[^\t]+") end
    end
    api.nvim_create_autocmd("CmdlineLeave", { once = true, callback = function() help_tags = nil end })
  end
  return vim.tbl_filter(function(tag) return vim.startswith(tag, prefix) end, help_tags)
end

--- `%:`, `#`, `<cfile>:` ... at the end of an argument: the modifiers that can follow.
local function modifier_completions(expr)
  local last = expr:sub(-1)
  if last == "%" then return { "" } end
  if last == ":" then return vim.tbl_keys(MODIFIERS) end
  if last == "~" or last == "." then return { last } end
  if last ~= "#" or fn.bufnr("#") == -1 then return {} end
  local result = { "" }
  for _, buf in ipairs(fn.getbufinfo({ bufloaded = 1, buflisted = 1 })) do
    if buf.bufnr ~= api.nvim_get_current_buf() and buf.bufnr ~= fn.bufnr("#") then result[#result + 1] = tostring(buf.bufnr) end
  end
  return result
end

local function cmdline_items(ctx)
  local kind = ctx.mode == "cmdline" and fn.getcmdcompltype() or fn.getcompletiontype(ctx.line)
  local shell_path = kind == "shellcmd" and (ctx.line:sub(2):match("^%s*(%S+)") or ""):match("^[~./]") ~= nil
  local is_path = PATH_TYPES[kind] or shell_path
  local is_buffer = BUFFER_TYPES[kind]
  local is_modifier = kind ~= "help" and MODIFIER:match_str(ctx.line) ~= nil
  local by_path = (is_path or is_buffer) and not is_modifier and not ctx.line:find("[%*%?%[%]]")

  local args = split_args(ctx.line, by_path)
  local count = #split_args(ctx.line:sub(1, ctx.col), by_path)
  local leading = #ctx.line:match("^%s*")
  local before = table.concat(args, " ", 1, count - 1) .. (count > 1 and " " or "")
  local arg = args[count] or ""
  local prefix = arg:sub(1, math.max(0, ctx.start - #before - leading))
  local start = #before + leading
  if count == 1 and kind == "command" then
    -- Skip the range (`'<,'>`, `3,5`) or punctuation in front of the command.
    local skip = 0
    for _, pattern in ipairs({ "^%s*'<%s*,%s*'>%s*", "^%s*%d+%s*,%s*%d+%s*", "^%s*%p+%s*" }) do
      skip = math.max(skip, #(arg:match(pattern) or ""))
    end
    start = start + skip
  end

  local expr = is_modifier and (arg:match("'([^']-)'") or arg:match('"([^"]-)"') or arg:match("'(.*)") or arg:match('"(.*)') or arg)
  local found
  if kind == "help" then
    found = help_completions(prefix)
  elseif M.cmdtype("@") then
    local compltype, func = kind:match("^(custom[^,]*),(.*)$")
    if compltype then
      found = call_custom(func, prefix, ctx.line, ctx.col + 1)
    else
      found = kind ~= "" and fn.getcompletion(is_path and prefix or before .. prefix, kind, true) or {}
    end
  elseif is_modifier then
    found = modifier_completions(expr)
  else
    local query = before .. prefix
    found = fn.getcompletion(query == "=" and "= " or query, "cmdline", true)
  end

  local suffixes = (is_buffer and #found < 2000) and unique_suffixes(found) or {}
  local options = kind == "option" and api.nvim_get_all_options_info() or {}
  local items = {}
  local function add(text, filter, label, description)
    items[#items + 1] = {
      label = label or filter, filterText = filter, kind = Kind.Property,
      labelDetails = description and { description = description },
      sortText = filter:lower():gsub("^([!-@\\[-`])", "~%1"),
      textEdit = { newText = text, range = {
        start = { line = ctx.row - 1, character = start },
        ["end"] = { line = ctx.row - 1, character = ctx.col },
      } },
    }
  end
  for _, word in ipairs(found) do
    if is_modifier then
      local expanded = fn.expand(expr .. word)
      local text = expr:sub(1, 1) == prefix:sub(1, 1) and expanded or prefix .. word
      add(text, word == "" and expr:sub(-1) or word, nil, expr:sub(-1) ~= "#" and MODIFIERS[word] or expanded)
    elseif is_path then
      local base = word:match("[^/]+/?$") or word
      local text = fn.fnameescape(word)
      if kind == "shellcmd" and prefix:sub(1, 1) == "!" then
        text = "!" .. text
      elseif args[1] == "set" then
        text = prefix:sub(1, prefix:find("=") or #prefix) .. text
      end
      add(text, base, arg == "~" and word or nil)
    elseif is_buffer then
      local suffix = suffixes[word]
      add(fn.fnameescape(word), word, suffix, suffix and word:sub(1, -#suffix - 2))
    elseif kind == "option" then
      local info = options[word]
      add(prefix .. word, word, nil, info and info.shortname)
      if info and info.type == "boolean" then add("no" .. prefix .. word, "no" .. word, nil, "no" .. info.shortname) end
    elseif kind == "mapping" then
      word = fn.keytrans((word:gsub("\22", ""))):gsub("<lt>", "<")
      add(word, word)
    elseif kind == "environment" then
      add("$" .. word, "$" .. word)
    elseif kind == "filetype" or kind == "lua" or kind == "shellcmd" then
      add(prefix .. word, word)
    elseif kind == "expression" then
      add(vim.startswith(word, prefix) and word or prefix .. word, word)
    elseif kind == "" or vim.startswith(kind, "custom") then
      if vim.startswith(word, prefix) then add(word, word:sub(#prefix + 1)) else add(prefix .. word, word) end
    else
      add(word, word)
    end
  end
  return { items = items, backward = kind ~= "help" }
end

M.cmdline = {
  triggers = function() return { " ", ".", "#", "&", "-", "=", "/", ":", "!", "%", "~" } end,
  enabled = function() return vim.bo.filetype == "vim" or (M.cmdtype(":@") and not in_search_command()) end,
  get = function(ctx, reply)
    local ok, result = pcall(cmdline_items, ctx)
    if not ok and not tostring(result):match("E433: No tags file") then
      vim.notify("Error while fetching completions: " .. tostring(result), vim.log.levels.ERROR, { title = "weld" })
    end
    reply(ok and result or { items = {} })
  end,
}

return M
