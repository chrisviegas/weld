-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/source/{vim,help,icons,qf,diagnostics,lines,system}.lua
local api = vim.api
local U = require("weld.picker.util")

local M = {}

function M.commands(_, ctx)
  local commands = api.nvim_get_commands({})
  for k, v in pairs(api.nvim_buf_get_commands(ctx.filter.current_buf, {})) do
    if type(k) == "string" then -- fixes vim.empty_dict() bug
      commands[k] = v
    end
  end
  for _, c in ipairs(vim.fn.getcompletion("", "command")) do
    if not commands[c] and c:find("^[a-z]") then
      commands[c] = { definition = "completion" }
    end
  end
  return function(cb)
    local names = vim.tbl_keys(commands)
    table.sort(names)
    for _, name in pairs(names) do
      local def = commands[name]
      cb({
        text = name,
        desc = def.script_id and def.script_id < 0 and def.definition or nil,
        command = def,
        cmd = name,
        preview = {
          text = vim.inspect(def),
          ft = "lua",
        },
      })
    end
  end
end

function M.history(opts)
  local count = vim.fn.histnr(opts.name)
  local items = {}
  for i = count, 1, -1 do
    local line = vim.fn.histget(opts.name, i)
    if not line:find("^%s*$") then
      table.insert(items, {
        text = line,
        cmd = line,
        preview = {
          text = line,
          ft = "text",
        },
      })
    end
  end
  return items
end

function M.marks(opts, ctx)
  local marks = {}
  local current_buf = ctx.filter.current_buf
  if opts.global then
    vim.list_extend(marks, vim.fn.getmarklist())
  end
  if opts["local"] then
    vim.list_extend(marks, vim.fn.getmarklist(current_buf))
  end

  local items = {}
  local bufname = api.nvim_buf_get_name(current_buf)
  for _, mark in ipairs(marks) do
    local file = mark.file or bufname
    local buf = mark.pos[1] and mark.pos[1] > 0 and mark.pos[1] or nil
    local line
    if buf and mark.pos[2] > 0 and api.nvim_buf_is_valid(mark.pos[1]) then
      line = api.nvim_buf_get_lines(buf, mark.pos[2] - 1, mark.pos[2], false)[1]
    end
    local label = mark.mark:sub(2, 2)
    items[#items + 1] = {
      text = table.concat({ label, file, line }, " "),
      label = label,
      line = line,
      buf = buf,
      file = file,
      pos = mark.pos[2] > 0 and { mark.pos[2], mark.pos[3] },
    }
  end
  table.sort(items, function(a, b)
    return a.label < b.label
  end)
  return items
end

function M.jumps(_, ctx)
  local jumps = vim.fn.getjumplist(ctx.filter.current_win)[1]
  local items = {}
  for _, jump in ipairs(jumps) do
    local buf = jump.bufnr and api.nvim_buf_is_valid(jump.bufnr) and jump.bufnr or 0
    local file = jump.filename or buf and api.nvim_buf_get_name(buf) or nil
    if buf or file then
      local line
      if buf then
        line = api.nvim_buf_get_lines(buf, jump.lnum - 1, jump.lnum, false)[1]
      end
      local label = tostring(#jumps - #items)
      table.insert(items, 1, {
        label = U.align(label, #tostring(#jumps), { align = "right" }),
        buf = buf,
        line = line,
        text = table.concat({ file, line }, " "),
        file = file,
        pos = jump.lnum and jump.lnum > 0 and { jump.lnum, jump.col } or nil,
      })
    end
  end
  return items
end

function M.autocmds()
  local autocmds = api.nvim_get_autocmds({})
  local items = {}
  for _, au in ipairs(autocmds) do
    local item = au
    item.text = U.text(item, { "event", "group_name", "pattern", "command" })
    item.preview = {
      text = vim.inspect(au),
      ft = "lua",
    }
    item.item = au
    if au.callback then
      local info = debug.getinfo(au.callback, "S")
      if info.what == "Lua" then
        item.file = info.source:sub(2)
        item.pos = { info.linedefined, 0 }
        item.preview = "file"
      end
    end
    items[#items + 1] = item
  end
  return items
end

function M.highlights()
  local hls = api.nvim_get_hl(0, {})
  local items = {}
  for group, hl in pairs(hls) do
    local defs = {}
    defs[#defs + 1] = { group = group, hl = hl }
    local link = hl.link
    local done = { [group] = true }
    while link and not done[link] do
      done[link] = true
      local hl_link = hls[link]
      if hl_link then
        defs[#defs + 1] = { group = link, hl = hl_link }
        link = hl_link.link
      else
        break
      end
    end
    local code = {}
    local extmarks = {}
    local row = 1
    for _, def in ipairs(defs) do
      for _, prop in ipairs({ "fg", "bg", "sp" }) do
        local v = def.hl[prop]
        if type(v) == "number" then
          def.hl[prop] = ("#%06X"):format(v)
        end
      end
      code[#code + 1] = ("%s = %s"):format(def.group, vim.inspect(def.hl))
      extmarks[#extmarks + 1] = { row = row, col = 0, hl_group = def.group, end_col = #def.group }
      row = row + #vim.split(code[#code], "\n") + 1
    end
    items[#items + 1] = {
      text = vim.inspect(defs):gsub("\n", " "),
      hl_group = group,
      preview = {
        text = table.concat(code, "\n\n"),
        ft = "lua",
        extmarks = extmarks,
      },
    }
  end
  table.sort(items, function(a, b)
    return a.hl_group < b.hl_group
  end)
  return items
end

function M.colorschemes()
  local items = {}
  local files = vim.fn.globpath(vim.o.runtimepath, "colors/*", false, true)
  -- the list previews its first entry at once: the theme in use, not weld's own aether
  if files[1] and vim.endswith(files[1], "/colors/aether.lua") then
    files[#files + 1] = table.remove(files, 1)
  end
  vim.list_extend(files, require("weld.theme").colorschemes())
  for _, file in ipairs(files) do
    local name = vim.fn.fnamemodify(file, ":t:r")
    local ext = vim.fn.fnamemodify(file, ":e")
    if (ext == "vim" or ext == "lua") and name ~= "weld-omarchy" then
      items[#items + 1] = {
        text = name,
        file = file,
      }
    end
  end
  return items
end

function M.keymaps(opts, ctx)
  local items = {}
  local maps = {}
  for _, mode in ipairs(opts.modes) do
    if opts.global then
      vim.list_extend(maps, api.nvim_get_keymap(mode))
    end
    if opts["local"] then
      vim.list_extend(maps, api.nvim_buf_get_keymap(ctx.filter.current_buf, mode))
    end
  end
  local done = {}
  for _, km in ipairs(maps) do
    local key = U.text(km, { "mode", "lhs", "buffer" })
    local keep = true
    if opts.plugs == false and km.lhs:match("^<Plug>") then
      keep = false
    end
    if keep and not done[key] then
      done[key] = true
      local item = {
        mode = km.mode,
        item = km,
        key = km.lhs,
        preview = {
          text = vim.inspect(km),
          ft = "lua",
        },
      }
      if km.callback then
        local info = debug.getinfo(km.callback, "S")
        item.info = info
        if info.what == "Lua" then
          local source = info.source:sub(2)
          item.file = source:gsub("^vim/", vim.env.VIMRUNTIME .. "/lua/vim/")
          if source:find("^vim/") and info.linedefined == 0 then
            item.search = "/vim\\.keymap\\.set.*['\"]" .. km.lhs
          else
            item.pos = { info.linedefined, 0 }
          end
          item.preview = "file"
        end
      end
      item.text = U.normkey(km.lhs)
        .. " "
        .. U.text(km, { "mode", "lhs", "rhs", "desc" })
        .. (item.file or "")
      items[#items + 1] = item
    end
  end
  return items
end

function M.registers()
  local registers = '*+"-:.%/#=_abcdefghijklmnopqrstuvwxyz0123456789'
  local items = {}
  local is_osc52 = vim.g.clipboard and vim.g.clipboard.name == "OSC 52"
  local has_clipboard = vim.g.loaded_clipboard_provider == 2
  for i = 1, #registers, 1 do
    local reg = registers:sub(i, i)
    local value = ""
    if is_osc52 and reg:match("[%+%*]") then
      value = "OSC 52 detected, register not checked to maintain compatibility"
    elseif has_clipboard or not reg:match("[%+%*]") then
      local ok, reg_value = pcall(vim.fn.getreg, reg, 1)
      value = (ok and reg_value or "")
    end
    if value ~= "" then
      table.insert(items, {
        text = ("%s: %s"):format(reg, value:gsub("\n", "\\n"):gsub("\r", "\\r")),
        reg = reg,
        label = reg,
        data = value,
        value = value:gsub("\n", "\\n"):gsub("\r", "\\r"),
        preview = {
          text = value,
          ft = "text",
        },
      })
    end
  end
  return items
end

function M.undo(opts, ctx)
  local buf = ctx.filter.current_buf
  local tree = vim.fn.undotree(buf)
  local file = api.nvim_buf_get_name(buf)
  local items = {}

  -- Copy the current buffer to a temporary file and load the undo history.
  -- This is done to prevent the current buffer from being modified,
  -- and is way better for performance, since LSP change tracking won't be triggered
  local tmp_file = vim.fn.tempname()
  local tmp_undo = tmp_file .. ".undo"
  local tmpbuf = vim.fn.bufadd(tmp_file)
  vim.bo[tmpbuf].swapfile = false
  vim.fn.writefile(api.nvim_buf_get_lines(buf, 0, -1, false), tmp_file)
  local ignored = vim.o.eventignore
  vim.o.eventignore = "all"
  vim.fn.bufload(tmpbuf)
  api.nvim_buf_call(buf, function()
    vim.cmd("silent wundo! " .. tmp_undo)
  end)
  api.nvim_buf_call(tmpbuf, function()
    pcall(vim.cmd, "silent rundo " .. tmp_undo)
  end)
  vim.o.eventignore = ignored

  local function resolve(item)
    local entry = item.item
    local before, after = {}, {}

    local ei = vim.o.eventignore
    vim.o.eventignore = "all"
    api.nvim_buf_call(tmpbuf, function()
      -- state after the undo
      vim.cmd("noautocmd silent undo " .. entry.seq)
      after = api.nvim_buf_get_lines(tmpbuf, 0, -1, false)
      -- state before the undo
      vim.cmd("noautocmd silent undo")
      before = api.nvim_buf_get_lines(tmpbuf, 0, -1, false)
    end)
    vim.o.eventignore = ei

    local diff = vim.text.diff(table.concat(before, "\n") .. "\n", table.concat(after, "\n") .. "\n", opts.diff)
    local changes = {}
    local added_lines = {}
    local removed_lines = {}

    for _, line in ipairs(vim.split(diff, "\n")) do
      if line:sub(1, 1) == "+" then
        changes[#changes + 1] = line:sub(2)
        added_lines[#added_lines + 1] = line:sub(2)
      elseif line:sub(1, 1) == "-" then
        changes[#changes + 1] = line:sub(2)
        removed_lines[#removed_lines + 1] = line:sub(2)
      end
    end
    diff = U.tpl(
      "diff --git a/{file} b/{file}\n--- {file}\n+++ {file}\n{diff}",
      { file = vim.fn.fnamemodify(file, ":."), diff = diff }
    )
    item.text = table.concat(changes, " ")
    item.data = table.concat(added_lines, "\n")
    item.added_lines = table.concat(added_lines, "\n")
    item.removed_lines = table.concat(removed_lines, "\n")
    item.added = #added_lines
    item.removed = #removed_lines
    item.diff = diff
  end

  local function add(entries, parent)
    entries = entries or {}
    table.sort(entries, function(a, b)
      return a.seq < b.seq
    end)
    local last
    for e, entry in ipairs(entries) do
      add(entry.alt, last or parent)
      local item = {
        seq = entry.seq,
        buf = buf,
        resolve = resolve,
        file = file,
        item = entry,
        current = entry.seq == tree.seq_cur,
        parent = parent,
        last = e == #entries,
        action = function()
          api.nvim_buf_call(buf, function()
            vim.cmd("undo " .. entry.seq)
          end)
        end,
      }
      items[#items + 1] = item
      last = item
    end
  end
  add(tree.entries)

  -- A diff per entry takes time: resolved as they are listed, newest first
  return function(cb)
    local cleanup = {
      kill = function()
        api.nvim_buf_delete(tmpbuf, { force = true })
        vim.fn.delete(tmp_file)
        vim.fn.delete(tmp_undo)
      end,
    }
    ctx.run.procs[cleanup] = true
    for i = #items, 1, -1 do
      local item = items[i]
      if item.current then
        ctx.picker.list:set_target(#items - i + 1)
      end
      cb(U.resolve(item))
    end
    ctx.run.procs[cleanup] = nil
    cleanup.kill()
  end
end

function M.lines(_, ctx)
  local buf = ctx.filter.current_buf
  local extmarks = require("weld.picker.highlight").get_highlights({ buf = buf, extmarks = true })
  local items = {}
  for l, line in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
    items[l] = {
      buf = buf,
      text = line,
      pos = { l, (line:find("%S") or 1) - 1 },
      highlights = extmarks[l],
    }
  end
  return items
end

function M.help()
  local langs = vim.opt.helplang:get()
  if not vim.tbl_contains(langs, "en") then
    langs[#langs + 1] = "en"
  end
  local files = {}
  for _, file in ipairs(vim.fn.globpath(vim.o.runtimepath, "doc/tags*", true, true)) do
    local name = vim.fs.basename(file)
    local lang = name == "tags" and "en" or name:match("^tags%-(..)$")
    if lang and vim.tbl_contains(langs, lang) then
      files[#files + 1] = file
    end
  end
  return function(cb)
    local done = {}
    for _, file in ipairs(files) do
      local dir = vim.fs.dirname(file)
      for line in io.lines(file) do
        local tag, name, search = line:match("^([^\t]+)\t([^\t]+)\t(.+)$")
        if tag and not tag:find("^!_TAG_") and not done[tag] then
          done[tag] = true
          local item = { text = tag, tag = tag, file = dir .. "/" .. name, search = "/\\V" .. search:sub(2) }
          if tag:find("^[vbg]?:") or tag:find("^/") then
            item.ft = "vim"
          elseif tag:find("%(%)$") then
            item.ft = "lua"
          elseif tag:find("^'.*'$") then
            item.text_hl = "String"
          elseif tag:find("^E%d+$") then
            item.text_hl = "Error"
          elseif tag:find("^hl%-") then
            item.text_hl = tag:sub(4)
          end
          cb(item)
        end
      end
    end
  end
end

function M.man(_, ctx)
  return ctx:proc({
    cmd = "man",
    args = { "-k", "." },
    transform = function(item)
      item.page, item.section, item.desc = item.text:match("^(%S+)%s*%((%S-)%)%s+-%s+(.+)$")
      if not item.page then
        return false
      end
      item.ref = ("%s(%s)"):format(item.page, item.section)
    end,
  })
end

local severities = {
  E = vim.diagnostic.severity.ERROR,
  W = vim.diagnostic.severity.WARN,
  I = vim.diagnostic.severity.INFO,
  H = vim.diagnostic.severity.HINT,
  N = vim.diagnostic.severity.HINT,
}

-- The quickfix list, or the location list of the window with `loclist`.
function M.qf(opts, ctx)
  local list = opts.loclist and vim.fn.getloclist(ctx.filter.current_win) or vim.fn.getqflist()
  local ret = {}
  for _, item in ipairs(list) do
    local text = item.text or ""
    if item.valid == 1 then
      local row, col = math.max(item.lnum, 1), math.max(item.col, 1) - 1
      local file = item.bufnr > 0 and api.nvim_buf_get_name(item.bufnr) or nil
      ret[#ret + 1] = {
        pos = { row, col },
        end_pos = item.end_lnum ~= 0 and { item.end_lnum, item.end_col == 0 and col or item.end_col - 1 } or nil,
        text = (file or "") .. " " .. text,
        line = text,
        file = file,
        severity = severities[item.type],
        buf = item.bufnr > 0 and item.bufnr or nil,
        item = item,
      }
    elseif #ret > 0 then
      ret[#ret].text = ret[#ret].text .. "\n" .. text
      ret[#ret].line = ret[#ret].line .. "\n" .. text
    end
  end
  return ctx.filter:filter(ret)
end

-- Sorted by `opts.order`.
function M.diagnostics(opts, ctx)
  local items = {}
  local cwd = vim.fs.normalize(vim.uv.cwd() or ".")
  for _, diag in ipairs(vim.diagnostic.get(ctx.filter.buf, { severity = opts.severity })) do
    local buf = diag.bufnr
    if buf and api.nvim_buf_is_valid(buf) then
      local file = vim.fs.normalize(api.nvim_buf_get_name(buf), { expand_env = false })
      local severity = vim.diagnostic.severity[diag.severity] or ""
      items[#items + 1] = {
        text = table.concat({ severity, tostring(diag.code or ""), file, diag.source or "", diag.message }, " "),
        file = file,
        buf = buf,
        is_current = buf == ctx.filter.current_buf and 0 or 1,
        is_cwd = file:sub(1, #cwd) == cwd and 0 or 1,
        lnum = diag.lnum,
        severity = diag.severity,
        pos = { diag.lnum + 1, diag.col },
        end_pos = diag.end_lnum and { diag.end_lnum + 1, diag.end_col } or nil,
        item = diag,
        comment = diag.message,
        order = #items,
      }
    end
  end
  items = ctx.filter:filter(items)
  table.sort(items, function(a, b)
    for _, key in ipairs(opts.order) do
      if a[key] ~= b[key] then
        return a[key] < b[key]
      end
    end
    return a.order < b.order
  end)
  return items
end

-- `opts.items` of the notification history: { time, level, title, msg }, oldest first.
function M.notifications(opts)
  local items, notifs = {}, opts.notifications
  if #notifs > 1 and notifs[1].time < notifs[#notifs].time then
    notifs = vim.iter(notifs):rev():totable() -- newest first
  end
  for _, notif in ipairs(notifs) do
    local level = type(notif.level) == "number" and vim.lsp.log_levels[notif.level] or tostring(notif.level):upper()
    table.insert(items, {
      text = table.concat({ level, notif.title or "", notif.msg }, " "),
      item = notif,
      severity = level,
      preview = { text = notif.msg, ft = "markdown" },
    })
  end
  return items
end

local fonts = {
  cod = "Codicons",
  dev = "Devicons",
  fa = "Font Awesome",
  fae = "Font Awesome Extension",
  iec = "IEC Power Symbols",
  linux = "Font Logos",
  logos = "Font Logos",
  oct = "Octicons",
  ple = "Powerline Extra",
  pom = "Pomicons",
  seti = "Seti-UI",
  weather = "Weather Icons",
  md = "Material Design Icons",
}

local icon_sources = {
  {
    name = "emoji",
    url = "https://raw.githubusercontent.com/muan/unicode-emoji-json/refs/heads/main/data-by-emoji.json",
    build = function(icon, info)
      return { name = info.name, icon = icon, source = "emoji", category = info.group }
    end,
  },
  {
    name = "nerd_fonts",
    url = "https://github.com/ryanoasis/nerd-fonts/raw/refs/heads/master/glyphnames.json",
    build = function(name, info)
      local font, icon = name:match("^([%w_]+)%-(.*)$")
      return font and { name = icon, icon = info.char, source = "nerd fonts", category = fonts[font] or font }
    end,
  },
}

-- Downloaded once, then read from the cache directory.
function M.icons(_, ctx)
  return function(cb)
    for _, source in ipairs(icon_sources) do
      local file = ("%s/weld/icons-%s.json"):format(vim.fn.stdpath("cache"), source.name)
      if not vim.uv.fs_stat(file) then
        U.info("Fetching `" .. source.name .. "` icons")
        vim.fn.mkdir(vim.fs.dirname(file), "p")
        local tmp = file .. "." .. vim.uv.os_getpid()
        ctx:proc({ cmd = "curl", args = { "-sfL", "-o", tmp, source.url } })(function() end)
        if not vim.uv.fs_rename(tmp, file) then
          return
        end
      end
      local items = {}
      for key, info in pairs(vim.json.decode(table.concat(U.lines(file), "\n"))) do
        local item = source.build(key, info)
        if item then
          item.text = U.text(item, { "source", "category", "name" })
          item.data = item.icon
          items[#items + 1] = item
        end
      end
      table.sort(items, function(a, b)
        return a.text .. a.icon < b.text .. b.icon
      end)
      vim.tbl_map(cb, items)
    end
  end
end

return M
