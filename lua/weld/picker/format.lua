-- The rows of the list. At the left what you look for, at the right (`side = "right"`) where it lives, muted.
-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/format.lua
local api = vim.api
local U = require("weld.picker.util")
local H = require("weld.picker.highlight")

local M = {}

function M.severity(item, picker)
  local severity = item.severity
  severity = type(severity) == "number" and vim.diagnostic.severity[severity] or severity
  if type(severity) ~= "string" then
    return {}
  end
  local cap = severity:sub(1, 1):upper() .. severity:sub(2):lower()
  return { { U.align(picker.opts.icons.diagnostics[cap], 3), "Diagnostic" .. cap, virtual = true } }
end

local function file_icon(item)
  local name, cat = U.path(item) or item.file, item.dir and "directory" or "file"
  if item.buf and api.nvim_buf_is_loaded(item.buf) and vim.bo[item.buf].buftype ~= "" then
    name = vim.bo[item.buf].filetype
    cat = "filetype"
  end
  local icon, hl = U.icon(name, cat)
  if item.buftype == "terminal" then
    icon, hl = " ", "Special"
  end
  return { U.align(icon, 3), hl, virtual = true }
end

-- The name of the item's file at the left and its directory at the right.
function M.filename(item, picker)
  if not item.file then
    return {}
  end
  local path = U.short_path(U.path(item) or item.file, picker:cwd())
  local dir, base = path:match("^(.*)/(.+)$")
  local ret = { file_icon(item) }
  if dir then
    ret[2] = { dir, "WeldMuted", field = "file", side = "right" }
    ret[3] = { "/", side = "skip" }
  end
  ret[#ret + 1] = { base or path, item.dir and "SnacksPickerDirectory" or "SnacksPickerFile", field = "file" }
  if item.pos and item.pos[1] > 0 then
    ret[#ret + 1] = { ":" .. item.pos[1], "WeldMuted" }
  end
  return ret
end

-- Everything about where the item is at the right, for rows that show something else at the left.
function M.place(item, picker)
  if not item.file then
    return {}
  end
  local ret = {
    { U.short_path(U.path(item) or item.file, picker:cwd()), "WeldMuted", field = "file", side = "right" },
  }
  if item.pos and item.pos[1] > 0 then
    ret[2] = { ":" .. item.pos[1], "WeldMuted", side = "right" }
  end
  return ret
end

-- The file, or its line when the item has one.
function M.file(item, picker)
  local ret = {}
  if item.label then
    ret[#ret + 1] = { item.label, "SnacksPickerLabel" }
    ret[#ret + 1] = { "  " }
  end
  if item.severity then
    vim.list_extend(ret, M.severity(item, picker))
  end
  if not item.line then
    return vim.list_extend(ret, M.filename(item, picker))
  end
  if item.file then
    ret[#ret + 1] = file_icon(item)
  end
  vim.list_extend(ret, M.place(item, picker))
  local indent = #item.line:match("^%s*")
  if item.positions then
    local positions = vim.tbl_filter(function(position)
      return position > indent
    end, item.positions)
    H.matches(ret, positions, H.offset(ret) - indent)
  end
  H.format(item, item.line:sub(indent + 1), ret)
  return ret
end

function M.commit_message(item, picker)
  local ret = {}
  local msg = item.msg
  local type, scope, breaking, body = msg:match("^(%S+)%s*(%(.-%))(!?):%s*(.*)$")
  if not type then
    type, breaking, body = msg:match("^(%S+)(!?):%s*(.*)$")
  end
  local msg_hl = "SnacksPickerGitMsg"
  if type and body then
    local dimmed = vim.tbl_contains({ "chore", "bot", "build", "ci", "style", "test" }, type)
    msg_hl = dimmed and "SnacksPickerDimmed" or "SnacksPickerGitMsg"
    ret[#ret + 1] =
      { type, breaking ~= "" and "SnacksPickerGitBreaking" or dimmed and "SnacksPickerBold" or "SnacksPickerGitType" }
    if scope and scope ~= "" then
      ret[#ret + 1] = { scope, "SnacksPickerGitScope" }
    end
    if breaking ~= "" then
      ret[#ret + 1] = { "!", "SnacksPickerGitBreaking" }
    end
    ret[#ret + 1] = { ":", "SnacksPickerDelim" }
    ret[#ret + 1] = { " " }
    msg = body
  end
  ret[#ret + 1] = { msg, msg_hl }
  H.markdown(ret)
  H.highlight(ret, {
    ["#%d+"] = "SnacksPickerGitIssue",
  })
  return ret
end

function M.git_log(item, picker)
  local ret = M.commit_message(item, picker)
  local commit = item.commit or item.branch or "HEAD"
  local place = (item.date and item.date .. "  " or "") .. commit
  if item.author and api.nvim_win_get_width(picker.list.win.win) >= 80 then
    place = item.author .. "  " .. place
  end
  ret[#ret + 1] = { place, "WeldMuted", side = "right" }
  return ret
end

function M.git_stash(item, picker)
  local ret = M.commit_message(item, picker)
  ret[#ret + 1] = { item.branch .. "  " .. item.stash, "WeldMuted", side = "right" }
  return ret
end

-- The depth of an item, as space.
function M.tree(item)
  local depth, node = 0, item.parent
  while node and not node.root do
    depth, node = depth + 1, node.parent
  end
  return { { ("  "):rep(depth) } }
end

function M.undo(item, picker)
  local entry = item.item
  local ret = M.tree(item)
  vim.list_extend(ret, {
    { U.align(tostring(entry.seq), 4), item.current and "WeldAccent" or "WeldMuted" },
    { U.reltime(entry.time) },
  })
  if entry.save then
    ret[#ret + 1] = { "  " .. picker.opts.icons.undo.saved, "SnacksPickerUndoSaved" }
  end
  if (item.added or 0) > 0 then
    ret[#ret + 1] = { " +" .. item.added, "SnacksPickerUndoAdded", side = "right" }
  end
  if (item.removed or 0) > 0 then
    ret[#ret + 1] = { " -" .. item.removed, "SnacksPickerUndoRemoved", side = "right" }
  end
  return ret
end

function M.lsp_symbol(item, picker)
  local ret = item.tree and not picker.opts.workspace and M.tree(item) or {}
  local kinds = picker.opts.icons.kinds
  local kind = item.lsp_kind or item.kind or "Unknown"
  kind = kinds[kind] and kind or "Unknown"
  ret[#ret + 1] = { U.align(kinds[kind], 3), "SnacksPickerIcon" .. kind }
  local name = vim.trim(item.name:gsub("\r?\n", " "))
  H.format(item, name == "" and item.detail or name, ret)
  if picker.opts.workspace then
    vim.list_extend(ret, M.place(item, picker))
  end
  return ret
end

function M.ui_select(opts)
  return function(item, picker)
    local count = picker:count()
    local ret = {}
    local idx = tostring(item.idx)
    idx = (" "):rep(#tostring(count) - #idx) .. idx
    ret[#ret + 1] = { idx .. "  ", "WeldMuted" }

    if opts.kind == "codeaction" then
      local action, ctx = item.item.action, item.item.ctx
      local client = vim.lsp.get_client_by_id(ctx.client_id)
      ret[#ret + 1] = { action.title }
      if client then
        ret[#ret + 1] = { client.name, "WeldMuted", side = "right" }
      end
    elseif opts.format_item then
      local t = opts.format_item(item.item, true)
      if type(t) == "string" then
        ret[#ret + 1] = { t }
      elseif type(t) == "table" then
        vim.list_extend(ret, t)
      end
    else
      ret[#ret + 1] = { tostring(item.item) }
    end
    return ret
  end
end

function M.lines(item)
  local ret = {}
  local line_count = api.nvim_buf_line_count(item.buf)
  local idx = U.align(tostring(item.idx), #tostring(line_count), { align = "right" })
  ret[#ret + 1] = { idx, "LineNr", virtual = true }
  ret[#ret + 1] = { "  ", virtual = true }
  ret[#ret + 1] = { item.text }

  local offset = #idx + 2

  for _, extmark in ipairs(item.highlights or {}) do
    extmark = vim.deepcopy(extmark)
    if type(extmark[1]) ~= "string" then
      extmark.col = extmark.col + offset
      if extmark.end_col then
        extmark.end_col = extmark.end_col + offset
      end
    end
    ret[#ret + 1] = extmark
  end
  return ret
end

function M.text(item, picker)
  local ret = {}
  local ft = item.ft or picker.opts.formatters.text.ft
  if ft then
    H.format(item, item.text, ret, { lang = ft })
  else
    ret[#ret + 1] = { item.text, item.text_hl }
  end
  return ret
end

function M.command(item)
  local ret = {}
  ret[#ret + 1] = { item.cmd, "SnacksPickerCmd" .. (item.cmd:find("^[a-z]") and "Builtin" or "") }
  if item.desc then
    ret[#ret + 1] = { "  " .. item.desc, "WeldMuted" }
  end
  return ret
end

function M.diagnostic(item, picker)
  local ret = M.severity(item, picker)
  local diag = item.item
  ret[#ret + 1] = { diag.message }
  H.markdown(ret)
  local source = vim.trim(("%s %s"):format(diag.source or "", diag.code or ""))
  if source ~= "" then
    ret[#ret + 1] = { "  " .. source, "WeldMuted" }
  end
  return vim.list_extend(ret, M.place(item, picker))
end

function M.autocmd(item)
  local au = item.item
  local ret = {
    { U.align(au.event, 15), "SnacksPickerAuEvent" },
    { "  " },
    { U.align(au.pattern, 10), "SnacksPickerAuPattern" },
    { "  " },
    { tostring(au.group_name or ""), "WeldMuted", side = "right" },
  }
  if au.command ~= "" then
    H.format(item, au.command, ret, { lang = "vim" })
  else
    ret[#ret + 1] = { "callback", "WeldMuted" }
  end
  return ret
end

function M.hl(item)
  local ret = {}
  ret[#ret + 1] = { item.hl_group, item.hl_group }
  return ret
end

function M.man(item)
  return {
    { item.page },
    { "  " .. item.desc, "WeldMuted" },
    { item.section, "WeldMuted", side = "right" },
  }
end

function M.keymap(item)
  local k = item.item
  local ret = {
    { k.mode .. "  ", "WeldMuted" },
    { U.align(U.normkey(k.lhs), 12), "SnacksPickerKeymapLhs" },
    { "  " },
  }
  if k.desc and k.desc ~= "" then
    ret[#ret + 1] = { k.desc }
  elseif k.rhs and k.rhs ~= "" then
    H.format(item, k.rhs, ret, { lang = "vim" })
  else
    ret[#ret + 1] = { "callback", "WeldMuted" }
  end
  if k.buffer and k.buffer > 0 then
    ret[#ret + 1] = { "buffer", "WeldMuted", side = "right" }
  end
  return ret
end

function M.git_status(item, picker)
  local status = item.status
  if not status and item.block then
    local block = item.block
    status = block.new and "A" or block.delete and "D" or block.rename and "R" or block.copy and "C" or "M"
    status = block.unmerged and (status .. status) or item.staged and (status .. " ") or (" " .. status)
  elseif not status then
    return M.filename(item, picker)
  end
  local ret = {}
  local a = U.align
  local s = vim.trim(status):sub(1, 1)
  local hls = {
    ["A"] = "SnacksPickerGitStatusAdded",
    ["M"] = "SnacksPickerGitStatusModified",
    ["D"] = "SnacksPickerGitStatusDeleted",
    ["R"] = "SnacksPickerGitStatusRenamed",
    ["C"] = "SnacksPickerGitStatusCopied",
    ["?"] = "SnacksPickerGitStatusUntracked",
  }
  local hl = hls[s] or "SnacksPickerGitStatus"
  hl = status:sub(1, 1) == "M" and "SnacksPickerGitStatusStaged" or hl
  ret[#ret + 1] = { a(status, 2, { align = "right" }), hl }
  ret[#ret + 1] = { "  " }
  vim.list_extend(ret, M.filename(item, picker))
  if item.rename then
    ret[#ret + 1] = { "  from " .. vim.fs.basename(item.rename), "WeldMuted" }
  end
  return ret
end

function M.register(item)
  return { { item.reg .. "  ", "SnacksPickerRegister" }, { item.value } }
end

function M.buffer(item, picker)
  local ret = M.filename(vim.tbl_extend("force", item, { pos = false }), picker)
  if item.info.changed == 1 then
    ret[#ret + 1] = { " ●", "WeldAccent" }
  end
  local kind = item.buftype ~= "" and item.buftype or item.name == "" and item.filetype or ""
  if kind ~= "" then
    ret[#ret + 1] = { "  " .. kind, "WeldMuted" }
  end
  return ret
end

function M.icon(item)
  return {
    { U.align(item.icon, api.nvim_strwidth(item.icon) > 3 and 15 or 3), "SnacksPickerIcon" },
    { " " },
    { item.name },
    { item.category, "WeldMuted", side = "right" },
  }
end

function M.notification(item, picker)
  local notif = item.item
  local ret = { { os.date("%R", notif.time) .. "  ", "WeldMuted" } }
  vim.list_extend(ret, M.severity(item, picker))
  ret[#ret + 1] = { notif.msg }
  H.markdown(ret)
  if notif.title then
    ret[#ret + 1] = { notif.title, "WeldMuted", side = "right" }
  end
  return ret
end

return M
