-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/format.lua
local api = vim.api
local U = require("weld.picker.util")
local H = require("weld.picker.highlight")

local M = {}

local uv = vim.uv

function M.severity(item, picker)
  local ret = {}
  local severity = item.severity
  severity = type(severity) == "number" and vim.diagnostic.severity[severity] or severity
  if not severity or type(severity) == "number" then
    return ret
  end
  local lower = severity:lower()
  local cap = severity:sub(1, 1):upper() .. lower:sub(2)

  if picker.opts.formatters.severity.pos == "right" then
    return {
      {
        col = 0,
        virt_text = { { picker.opts.icons.diagnostics[cap], "Diagnostic" .. cap } },
        virt_text_pos = "right_align",
        hl_mode = "combine",
      },
    }
  end

  if picker.opts.formatters.severity.icons then
    ret[#ret + 1] = { picker.opts.icons.diagnostics[cap], "Diagnostic" .. cap, virtual = true }
    ret[#ret + 1] = { " ", virtual = true }
  end

  if picker.opts.formatters.severity.level then
    ret[#ret + 1] = { lower:upper(), "Diagnostic" .. cap, virtual = true }
    ret[#ret + 1] = { " ", virtual = true }
  end

  return ret
end

function M.filename(item, picker)
  local ret = {}
  if not item.file then
    return ret
  end
  local path = U.path(item) or item.file

  local name, cat = path, (item.dir and "directory" or "file")
  if item.buf and api.nvim_buf_is_loaded(item.buf) and vim.bo[item.buf].buftype ~= "" then
    name = vim.bo[item.buf].filetype
    cat = "filetype"
  end
  local icon, hl = U.icon(name, cat)
  if item.buftype == "terminal" then
    icon, hl = " ", "Special"
  end
  ret[#ret + 1] = { U.align(icon, picker.opts.formatters.file.icon_width), hl, virtual = true }

  local base_hl = item.filename_hl or (item.dir and "SnacksPickerDirectory" or "SnacksPickerFile")
  local dir_hl = "SnacksPickerDir"

  if picker.opts.formatters.file.filename_only then
    path = vim.fn.fnamemodify(item.file, ":t")
    path = path == "" and item.file or path
    ret[#ret + 1] = { path, base_hl, field = "file" }
  else
    ret[#ret + 1] = {
      "",
      resolve = function(max_width)
        local truncpath = U.truncpath(
          path,
          math.max(max_width, picker.opts.formatters.file.min_width),
          { cwd = picker:cwd(), kind = picker.opts.formatters.file.truncate }
        )
        local dir, base = truncpath:match("^(.*)/(.+)$")
        local resolved = {}
        if base and dir then
          resolved[#resolved + 1] = { dir .. "/", dir_hl, field = "file" }
          resolved[#resolved + 1] = { base, base_hl, field = "file" }
        else
          resolved[#resolved + 1] = { truncpath, base_hl, field = "file" }
        end
        return resolved
      end,
    }
  end
  if item.pos and item.pos[1] > 0 then
    ret[#ret + 1] = { ":", "SnacksPickerDelim" }
    ret[#ret + 1] = { tostring(item.pos[1]), "SnacksPickerRow" }
    if item.pos[2] > 0 then
      ret[#ret + 1] = { ":", "SnacksPickerDelim" }
      ret[#ret + 1] = { tostring(item.pos[2]), "SnacksPickerCol" }
    end
  end
  ret[#ret + 1] = { " " }
  return ret
end

function M.file(item, picker)
  local ret = {}

  if item.label then
    ret[#ret + 1] = { item.label, "SnacksPickerLabel" }
    ret[#ret + 1] = { " ", virtual = true }
  end

  if item.parent then
    vim.list_extend(ret, M.tree(item, picker))
  end

  if item.status then
    vim.list_extend(ret, M.file_git_status(item, picker))
  end

  if item.severity then
    vim.list_extend(ret, M.severity(item, picker))
  end

  vim.list_extend(ret, M.filename(item, picker))

  if item.comment then
    table.insert(ret, { item.comment, "SnacksPickerComment" })
    table.insert(ret, { " " })
  end

  if item.line then
    if item.positions then
      local offset = H.offset(ret)
      H.matches(ret, item.positions, offset)
    end
    H.format(item, item.line, ret)
    table.insert(ret, { " " })
  end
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
  local a = U.align
  local ret = {}
  ret[#ret + 1] = { picker.opts.icons.git.commit, "SnacksPickerGitCommit" }
  local c = item.commit or item.branch or "HEAD"
  ret[#ret + 1] = { a(c, 8, { truncate = true }), "SnacksPickerGitCommit" }
  ret[#ret + 1] = { " " }

  if item.date then
    ret[#ret + 1] = { a(item.date, 16), "SnacksPickerGitDate" }
  end
  ret[#ret + 1] = { " " }

  H.extend(ret, M.commit_message(item, picker))

  if item.author then
    ret[#ret + 1] = { " <" .. item.author .. ">", "SnacksPickerGitAuthor" }
  end
  return ret
end

function M.git_stash(item, picker)
  local a = U.align
  local ret = {}
  ret[#ret + 1] = { a(item.stash, 10), "SnacksPickerIdx" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { a(item.branch, 10, { truncate = true }), "SnacksPickerGitBranch" }
  ret[#ret + 1] = { " " }
  H.extend(ret, M.git_log(item, picker))
  return ret
end

function M.tree(item, picker)
  local ret = {}
  local icons = picker.opts.icons.tree
  local indent = {}
  local node = item
  while node and node.parent do
    local is_last, icon = node.last, ""
    if node ~= item then
      icon = is_last and "  " or icons.vertical
    else
      icon = is_last and icons.last or icons.middle
    end
    table.insert(indent, 1, icon)
    node = node.parent
  end
  ret[#ret + 1] = { table.concat(indent), "SnacksPickerTree" }
  return ret
end

function M.undo(item, picker)
  local ret = {}
  local entry = item.item
  local a = U.align
  if item.current then
    ret[#ret + 1] = { a("", 2), "SnacksPickerUndoCurrent" }
  else
    ret[#ret + 1] = { a("", 2) }
  end
  vim.list_extend(ret, M.tree(item, picker))
  local w = api.nvim_strwidth(ret[#ret][1])

  ret[#ret + 1] = { tostring(entry.seq), "SnacksPickerIdx" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { a(" ", 8 - w - #tostring(entry.seq)) }
  ret[#ret + 1] = { a(U.reltime(entry.time), 15), "SnacksPickerTime" }
  ret[#ret + 1] = { " " }
  local function num(v, prefix)
    v = v or 0
    return a((v and v > 0 and prefix .. v or ""), 4)
  end
  ret[#ret + 1] = { num(item.added, "+"), "SnacksPickerUndoAdded" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { num(item.removed, "-"), "SnacksPickerUndoRemoved" }
  if entry.save then
    ret[#ret + 1] = { " " }
    ret[#ret + 1] = { a(picker.opts.icons.undo.saved, 2), "SnacksPickerUndoSaved" }
  end
  return ret
end

function M.lsp_symbol(item, picker)
  local opts = picker.opts
  local ret = {}
  if item.tree and not opts.workspace then
    vim.list_extend(ret, M.tree(item, picker))
  end
  local kind = item.lsp_kind or item.kind or "Unknown"
  kind = picker.opts.icons.kinds[kind] and kind or "Unknown"
  local kind_hl = "SnacksPickerIcon" .. kind
  ret[#ret + 1] = { picker.opts.icons.kinds[kind], kind_hl }
  ret[#ret + 1] = { " " }
  local name = vim.trim(item.name:gsub("\r?\n", " "))
  name = name == "" and item.detail or name
  H.format(item, name, ret)

  if opts.workspace then
    local offset = H.offset(ret, { char_idx = true })
    ret[#ret + 1] = { U.align(" ", 40 - offset) }
    vim.list_extend(ret, M.filename(item, picker))
  end
  return ret
end

function M.ui_select(opts)
  return function(item, picker)
    local count = picker:count()
    local ret = {}
    local idx = tostring(item.idx)
    idx = (" "):rep(#tostring(count) - #idx) .. idx
    ret[#ret + 1] = { idx .. ".", "SnacksPickerIdx" }
    ret[#ret + 1] = { " " }

    if opts.kind == "codeaction" then
      local action, ctx = item.item.action, item.item.ctx
      local client = vim.lsp.get_client_by_id(ctx.client_id)
      ret[#ret + 1] = { action.title }
      if client then
        ret[#ret + 1] = { " " }
        ret[#ret + 1] = { ("[%s]"):format(client.name), "SnacksPickerSpecial" }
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

function M.lines(item, picker)
  local ret = {}
  local line_count = api.nvim_buf_line_count(item.buf)
  local idx = U.align(tostring(item.idx), #tostring(line_count), { align = "right" })
  ret[#ret + 1] = { idx, "LineNr", virtual = true }
  ret[#ret + 1] = { "  ", virtual = true }
  ret[#ret + 1] = { item.text }

  local offset = #idx + 2

  -- the colors of the rows around come along: finding the place in a long file is what takes time
  local first = item.idx - (item.idx - 1) % 64
  picker.line_highlights = picker.line_highlights or {}
  local colors = picker.line_highlights[first]
    or H.get_highlights({ buf = item.buf, extmarks = true, rows = { first, first + 63 } })
  picker.line_highlights[first] = colors
  for _, extmark in ipairs(colors[item.idx] or {}) do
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
    ret[#ret + 1] = { " " }
    ret[#ret + 1] = { item.desc, "SnacksPickerDesc" }
  end
  return ret
end

function M.diagnostic(item, picker)
  local ret = {}
  local diag = item.item
  if item.severity then
    vim.list_extend(ret, M.severity(item, picker))
  end

  local message = diag.message
  ret[#ret + 1] = { message }
  H.markdown(ret)
  ret[#ret + 1] = { " " }

  if diag.source then
    ret[#ret + 1] = { diag.source, "SnacksPickerDiagnosticSource" }
    ret[#ret + 1] = { " " }
  end

  if diag.code then
    ret[#ret + 1] = { ("(%s)"):format(diag.code), "SnacksPickerDiagnosticCode" }
    ret[#ret + 1] = { " " }
  end
  vim.list_extend(ret, M.filename(item, picker))
  return ret
end

function M.autocmd(item)
  local ret = {}
  local au = item.item
  local a = U.align
  ret[#ret + 1] = { a(au.event, 15), "SnacksPickerAuEvent" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { a(au.pattern, 10), "SnacksPickerAuPattern" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { a(tostring(au.group_name or ""), 15), "SnacksPickerAuGroup" }
  ret[#ret + 1] = { " " }
  if au.command ~= "" then
    H.format(item, au.command, ret, { lang = "vim" })
  else
    ret[#ret + 1] = { "callback", "Function" }
  end
  return ret
end

function M.hl(item)
  local ret = {}
  ret[#ret + 1] = { item.hl_group, item.hl_group }
  return ret
end

function M.man(item)
  local a = U.align
  local ret = {}
  ret[#ret + 1] = { a(item.page, 20), "SnacksPickerManPage" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { ("(%s)"):format(item.section), "SnacksPickerManSection" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { item.desc, "SnacksPickerManDesc" }
  return ret
end

-- Pretty keymaps using which-key icons when available
function M.keymap(item, picker)
  local ret = {}
  local k = item.item
  local a = U.align

  local icon, hl = require("weld.whichkey").keymap_icon(k)
  ret[#ret + 1] = { icon and a(icon, 3) or "   ", hl }
  local lhs = U.normkey(k.lhs)
  ret[#ret + 1] = { k.mode, "SnacksPickerKeymapMode" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { a(lhs, 15), "SnacksPickerKeymapLhs" }
  ret[#ret + 1] = { " " }
  local icon_nowait = picker.opts.icons.keymaps.nowait

  if k.nowait == 1 then
    ret[#ret + 1] = { icon_nowait, "SnacksPickerKeymapNowait" }
  else
    ret[#ret + 1] = { (" "):rep(api.nvim_strwidth(icon_nowait)) }
  end
  ret[#ret + 1] = { " " }

  if k.buffer and k.buffer > 0 then
    ret[#ret + 1] = { a("buf:" .. k.buffer, 6), "SnacksPickerBufNr" }
  else
    ret[#ret + 1] = { a("", 6) }
  end
  ret[#ret + 1] = { " " }

  local rhs_len = 0
  if k.rhs and k.rhs ~= "" then
    local rhs = k.rhs or ""
    rhs_len = #rhs
    local cmd = rhs:lower():find("<cmd>")
    if cmd then
      ret[#ret + 1] = { rhs:sub(1, cmd + 4), "NonText" }
      rhs = rhs:sub(cmd + 5)
      local cr = rhs:lower():find("<cr>$")
      if cr then
        rhs = rhs:sub(1, cr - 1)
      end
      H.format(item, rhs, ret, { lang = "vim" })
      if cr then
        ret[#ret + 1] = { "<CR>", "NonText" }
      end
    elseif rhs:lower():find("^<plug>") then
      ret[#ret + 1] = { "<Plug>", "NonText" }
      local plug = rhs:sub(7):gsub("^%(", ""):gsub("%)$", "")
      ret[#ret + 1] = { "(", "SnacksPickerDelim" }
      H.format(item, plug, ret, { lang = "vim" })
      ret[#ret + 1] = { ")", "SnacksPickerDelim" }
    elseif rhs:find("v:lua%.") then
      ret[#ret + 1] = { "v:lua", "NonText" }
      ret[#ret + 1] = { ".", "SnacksPickerDelim" }
      H.format(item, rhs:sub(7), ret, { lang = "lua" })
    else
      ret[#ret + 1] = { k.rhs, "SnacksPickerKeymapRhs" }
    end
  else
    ret[#ret + 1] = { "callback", "Function" }
    rhs_len = 8
  end

  if rhs_len < 15 then
    ret[#ret + 1] = { (" "):rep(15 - rhs_len) }
  end

  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { a(k.desc or "", 20) }

  if item.file then
    ret[#ret + 1] = { " " }
    vim.list_extend(ret, M.filename(item, picker))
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
  ret[#ret + 1] = { " " }
  if item.rename then
    local file = item.file
    item.file = item.rename
    item._path = nil
    vim.list_extend(ret, M.filename(item, picker))
    item.file = file
    item._path = nil
    ret[#ret + 1] = { "-> ", "SnacksPickerDelim" }
    ret[#ret + 1] = { " " }
  end
  vim.list_extend(ret, M.filename(item, picker))
  return ret
end

function M.file_git_status(item, picker)
  local ret = {}
  local status = require("weld.picker.source.git").git_status(item.status)

  local hl = "SnacksPickerGitStatus"
  if status.unmerged then
    hl = "SnacksPickerGitStatusUnmerged"
  elseif status.staged then
    hl = "SnacksPickerGitStatusStaged"
  else
    hl = "SnacksPickerGitStatus" .. status.status:sub(1, 1):upper() .. status.status:sub(2)
  end

  item.filename_hl = hl
  local icons = picker.opts.icons.git
  local icon = status.staged and icons.staged
    or icons[status.unmerged and "unmerged" or status.status]
    or status.status:sub(1, 1):upper()

  ret[#ret + 1] = {
    col = 0,
    virt_text = { { icon, hl }, { " " } },
    virt_text_pos = "right_align",
    hl_mode = "combine",
  }
  return ret
end

function M.register(item)
  local ret = {}
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { "[", "SnacksPickerDelim" }
  ret[#ret + 1] = { item.reg, "SnacksPickerRegister" }
  ret[#ret + 1] = { "]", "SnacksPickerDelim" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { item.value }
  return ret
end

function M.buffer(item, picker)
  local ret = {}
  ret[#ret + 1] = { U.align(tostring(item.buf), 3), "SnacksPickerBufNr" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { U.align(item.flags, 2, { align = "right" }), "SnacksPickerBufFlags" }
  ret[#ret + 1] = { " " }

  vim.list_extend(ret, M.filename(item, picker))

  if item.buftype ~= "" then
    ret[#ret + 1] = { " " }
    vim.list_extend(ret, {
      { "[", "SnacksPickerDelim" },
      { item.buftype, "SnacksPickerBufType" },
      { "]", "SnacksPickerDelim" },
    })
  end

  if item.name == "" and item.filetype ~= "" then
    ret[#ret + 1] = { " " }
    vim.list_extend(ret, {
      { "[", "SnacksPickerDelim" },
      { item.filetype, "SnacksPickerFileType" },
      { "]", "SnacksPickerDelim" },
    })
  end

  return ret
end

function M.selected(item, picker)
  local a = U.align
  local selected = picker.opts.icons.ui.selected
  local unselected = picker.opts.icons.ui.unselected
  local width = math.max(api.nvim_strwidth(selected), api.nvim_strwidth(unselected))
  local ret = {}
  if picker.list:is_selected(item) then
    ret[#ret + 1] = { a(selected, width), "SnacksPickerSelected", virtual = true }
  else
    ret[#ret + 1] = { a(unselected, width), "SnacksPickerUnselected", virtual = true }
  end
  return ret
end

function M.icon(item, picker)
  local a = U.align
  local ret = {}

  local icon_width = api.nvim_strwidth(item.icon)
  ret[#ret + 1] = { a(item.icon, icon_width > 3 and 15 or 3), "SnacksPickerIcon" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { a(item.source, 10), "SnacksPickerIconSource" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { a(item.name, 30), "SnacksPickerIconName" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { a(item.category, 8), "SnacksPickerIconCategory" }
  return ret
end

function M.notification(item, picker)
  local a = U.align
  local ret = {}
  local notif = item.item
  ret[#ret + 1] = { a(os.date("%R", notif.time), 5), "SnacksPickerTime" }
  ret[#ret + 1] = { " " }
  if item.severity then
    vim.list_extend(ret, M.severity(item, picker))
  end
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { a(notif.title or "", 15), "SnacksNotifierHistoryTitle" }
  ret[#ret + 1] = { " " }
  ret[#ret + 1] = { notif.msg, "SnacksPickerNotificationMessage" }
  H.markdown(ret)
  return ret
end

return M
