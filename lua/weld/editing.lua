local M = {}
local api, fn = vim.api, vim.fn
local brackets = { ["("] = ")", ["["] = "]", ["{"] = "}" }
local quotes = { ['"'] = true, ["'"] = true, ["`"] = true }
local markup = { html = true, xml = true, javascriptreact = true, typescriptreact = true,
  vue = true, svelte = true, markdown = true }
local void = {}
for name in ("area base br col embed hr img input link meta param source track wbr"):gmatch("%w+") do
  void[name] = true
end

local function active()
  return vim.bo.buftype == "" and fn.reg_recording() == "" and fn.reg_executing() == ""
    and fn.mode() == "i"
end

local function context()
  local col = api.nvim_win_get_cursor(0)[2]
  local line = api.nvim_get_current_line()
  return line:sub(1, col), line:sub(col + 1)
end

local last
local function reset()
  last = nil
end

local function escape()
  local prev = last
  reset()
  if not active() then return "j" end
  local now = vim.uv.hrtime()
  local row, col = unpack(api.nvim_win_get_cursor(0))
  if prev and now - prev.time <= 220000000 and row == prev.row and col == prev.col + 1
    and vim.b.changedtick == prev.tick + 1 and context():sub(-1) == "j" then
    return "<BS><Esc>"
  end
  last = { time = now, row = row, col = col, tick = vim.b.changedtick }
  return "j"
end

-- Ignore angle brackets inside quoted attributes while looking for the last open tag.
local function autotag(left, right)
  if not markup[vim.bo.filetype] or left:match("/%s*$") then return ">" end
  -- Use the syntax tree when available. Incomplete tags may still be ERROR
  -- nodes, so keep the lexical check for those and for missing parsers.
  local row = api.nvim_win_get_cursor(0)[1] - 1
  local ok, node = pcall(vim.treesitter.get_node, {
    pos = { row, math.max(0, #left - 1) }, ignore_injections = false,
  })
  while ok and node do
    local kind = node:type()
    if kind == "comment" or kind == "code_span" or kind == "fenced_code_block" then return ">" end
    if kind == "start_tag" or kind == "jsx_opening_element" or kind == "STag" then
      local sr, sc = node:start()
      if sr < row then
        left = table.concat(api.nvim_buf_get_text(0, sr, sc, row, #left, {}), "\n")
      end
      break
    end
    node = node:parent()
  end
  local start, quote
  for i, ch in left:gmatch("()([<>\"'])") do
    if quote then
      if ch == quote then quote = nil end
    elseif ch == "<" then
      start = i
    elseif ch == ">" then
      start = nil
    elseif start then
      quote = ch
    end
  end
  if not start or quote then return ">" end
  local name, rest = left:sub(start):match("^<([%a_][%w_.:-]*)(.*)$")
  if not name or void[name:lower()] or (rest ~= "" and not rest:match("^%s")) then return ">" end
  local close = "</" .. name .. ">"
  if vim.startswith(right, close) then return ">" end
  return ">" .. close .. ("<C-g>U<Left>"):rep(#close)
end

local function edit(key)
  reset()
  if key == "<CR>" and fn.pumvisible() == 1 then
    return fn.complete_info({ "selected" }).selected ~= -1 and "<C-y>" or key
  end
  if not active() then return key end
  local left, right = context()
  local before, after = left:sub(-1), right:sub(1, 1)
  local empty = brackets[before] == after
  if key == "<BS>" then
    if empty or (quotes[before] and before == after) then return "<BS><Del>" end
  elseif key == "<CR>" then
    if empty then
      local indent = left:match("^%s*")
      return "<CR>0<C-d>" .. indent .. "<C-o>O0<C-d>" .. indent .. "<C-t>"
    end
  elseif key == ">" then
    return autotag(left, right)
  elseif quotes[key] and #left:match("\\*$") % 2 == 1 then
    return key
  elseif key == after and not brackets[key] then
    return "<C-g>U<Right>"
  elseif brackets[key] or quotes[key] then
    if quotes[key] and (before:match("[%w_]") or (key == "'" and vim.bo.filetype == "rust")) then
      return key
    end
    if not after:match("[%w_]") then return key .. (brackets[key] or key) .. "<C-g>U<Left>" end
  end
  return key
end

function M.setup()
  local group = api.nvim_create_augroup("WeldEditing", { clear = true })
  api.nvim_create_autocmd({ "InsertLeave", "BufLeave" }, { group = group, callback = reset })
  -- Flush pending insert input before evaluating context (see :help map-expression).
  for i, key in ipairs({ "j", "(", ")", "[", "]", "{", "}", "'", '"', "`", "<BS>", "<CR>", ">" }) do
    local plug = "<Plug>(WeldEdit" .. i .. ")"
    vim.keymap.set("i", key, "<Ignore>" .. plug, { desc = key == "j" and "Quick jj escape" or "Contextual pairing" })
    vim.keymap.set("i", plug, key == "j" and escape or function() return edit(key) end, { expr = true })
  end
  api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(args)
      local client = vim.lsp.get_client_by_id(args.data.client_id)
      if client and client:supports_method("textDocument/completion", args.buf) then
        vim.lsp.completion.enable(true, client.id, args.buf, {
          autotrigger = true,
          convert = function(item)
            local kind_name = item.kind and vim.lsp.protocol.CompletionItemKind[item.kind]
            if not kind_name then
              return {}
            end
            local ok_ic, ic = pcall(require, "weld.icons")
            if not ok_ic then
              return {}
            end
            local glyph, hl = ic.lsp_kind(kind_name)
            return {
              kind = glyph .. " " .. kind_name,
              kind_hlgroup = hl,
            }
          end,
        })
      end
    end,
  })
  vim.keymap.set("i", "<C-Space>", function() vim.lsp.completion.get() end, { desc = "LSP completion" })
end

return M
