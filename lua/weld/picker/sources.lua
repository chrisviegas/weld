local bridge = require("weld.bridge")
local icons = require("weld.icons")

local M = {}

local function get_root(opts)
  opts = opts or {}
  if opts.cwd and opts.cwd ~= "" then
    return vim.fs.normalize(opts.cwd)
  end
  local ok, root_mod = pcall(require, "weld.root")
  if ok and type(root_mod.get) == "function" then
    return vim.fs.normalize(root_mod.get())
  end
  return vim.fs.normalize(vim.uv.cwd() or vim.fn.getcwd())
end

local function get_git_root()
  local ok, root_mod = pcall(require, "weld.root")
  if ok and type(root_mod.git) == "function" then
    return vim.fs.normalize(root_mod.git())
  end
  local git_dir = vim.fs.root(0, ".git")
  return vim.fs.normalize(git_dir or vim.uv.cwd() or vim.fn.getcwd())
end

local function dir_highlight(path, offset)
  offset = offset or 0
  local last_slash = path:match("^.*()/")
  if last_slash and last_slash > 0 then
    return { offset, offset + last_slash, "WeldPickerDir" }
  end
  return nil
end

-- 1. Files (async Rust walker + synchronous Rust fuzzy rank)
function M.files(opts)
  opts = opts or {}
  local root = opts.git and get_git_root() or get_root(opts)
  local max_results = opts.max_results or 50000

  return {
    title = opts.title or (opts.git and "Git Files" or "Files"),
    root = root,
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      session:set_loading(true)
      local gen = session.gen
      local job_id = bridge.submit_files(root, max_results, function(ev)
        if not session:is_valid(gen) then
          return
        end
        if not ev.ok then
          session:set_loading(false)
          session:set_status(ev.error or "error")
          return
        end
        if ev.cancelled then
          return
        end

        local files = ev.files or {}
        local items = {}
        for i = 1, #files do
          local rel = files[i]
          local glyph, icon_hl = icons.file(rel)
          local icon_prefix = glyph .. " "
          local hls = { { 0, #icon_prefix, icon_hl } }
          local dhl = dir_highlight(rel, #icon_prefix)
          if dhl then
            hls[#hls + 1] = dhl
          end
          items[i] = {
            text = rel,
            display = icon_prefix .. rel,
            path = root .. "/" .. rel,
            match_offset = #icon_prefix,
            highlights = hls,
          }
        end
        session:set_items(items, { truncated = ev.truncated })
      end)
      session:track_job(job_id)
    end,
  }
end

-- 2. Live Grep (async Rust regex grep with match span highlights)
function M.grep(opts)
  opts = opts or {}
  local root = get_root(opts)
  local max_results = opts.max_results or 2000

  return {
    title = opts.title or "Live Grep",
    root = root,
    mode = "live",
    initial_query = opts.search or opts.query or "",
    on_query = function(session, query, gen)
      session:set_loading(true)
      local job_id = bridge.submit_grep(root, query, max_results, function(ev)
        if not session:is_valid(gen) then
          return
        end
        if not ev.ok then
          session:set_loading(false)
          session:set_status(ev.error or "grep error")
          session:set_filtered({})
          return
        end
        if ev.cancelled then
          return
        end

        session:set_status(nil)
        local matches = ev.matches or {}
        local items = {}
        for i = 1, #matches do
          local m = matches[i]
          local path = m.path or ""
          local lnum = m.line or 1
          local col = m.column or 1
          local end_col = m.end_column or col
          local line_text = (m.text or ""):gsub("[\r\n]", " ")

          local loc_suffix = string.format(":%d:%d: ", lnum, col)
          local glyph, icon_hl = icons.file(path)
          local icon_prefix = glyph .. " "
          local prefix = icon_prefix .. path .. loc_suffix
          local display = prefix .. line_text

          local hls = { { 0, #icon_prefix, icon_hl } }
          local dhl = dir_highlight(path, #icon_prefix)
          if dhl then
            hls[#hls + 1] = dhl
          end
          hls[#hls + 1] = { #icon_prefix + #path, #prefix, "WeldPickerLineNr" }

          if end_col > col then
            local ms = #prefix + (col - 1)
            local me = #prefix + (end_col - 1)
            hls[#hls + 1] = { ms, me, "WeldPickerMatch" }
          end

          items[i] = {
            text = display,
            display = display,
            path = root .. "/" .. path,
            line = lnum,
            col = col,
            end_col = end_col,
            highlights = hls,
            data = { line_text = line_text },
          }
        end

        session:set_filtered(items, { truncated = ev.truncated })
      end)
      session:track_job(job_id)
    end,
  }
end

-- 3. Buffers (MRU sorted, with <C-x> in-place buffer delete)
function M.buffers(opts)
  opts = opts or {}
  local root = get_root(opts)
  local current_buf = vim.api.nvim_get_current_buf()
  local alt_buf = vim.fn.bufnr("#")

  local function collect_buffers()
    local infos = vim.fn.getbufinfo({ buflisted = 1 })
    table.sort(infos, function(a, b)
      return (a.lastused or 0) > (b.lastused or 0)
    end)

    local items = {}
    for _, info in ipairs(infos) do
      local bufnr = info.bufnr
      local name = info.name or ""
      local rel
      if name == "" then
        rel = "[No Name]"
      else
        local norm = vim.fs.normalize(name)
        if vim.startswith(norm, root .. "/") then
          rel = norm:sub(#root + 2)
        else
          rel = vim.fn.fnamemodify(norm, ":~:.")
        end
      end

      local flags = ""
      if bufnr == current_buf then
        flags = flags .. "%"
      elseif bufnr == alt_buf then
        flags = flags .. "#"
      else
        flags = flags .. " "
      end
      flags = flags .. (info.changed == 1 and "+" or " ")

      local glyph, icon_hl = icons.file(rel, vim.bo[bufnr].filetype)
      local num_prefix = string.format("%3d %s ", bufnr, flags)
      local icon_part = glyph .. " "
      local prefix = num_prefix .. icon_part
      local display = prefix .. rel
      local hls = {
        { 0, #num_prefix, "WeldPickerLineNr" },
        { #num_prefix, #prefix, icon_hl },
      }
      local dhl = dir_highlight(rel, #prefix)
      if dhl then
        hls[#hls + 1] = dhl
      end

      items[#items + 1] = {
        text = rel,
        display = display,
        path = name ~= "" and name or nil,
        bufnr = bufnr,
        line = info.lnum and info.lnum > 0 and info.lnum or 1,
        match_offset = #prefix,
        highlights = hls,
      }
    end
    return items
  end

  return {
    title = opts.title or "Buffers",
    root = root,
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      session:set_items(collect_buffers())
    end,
    actions = {
      ["<C-x>"] = {
        modes = { "i", "n" },
        fn = function(session, item)
          if not item or not item.bufnr then
            return
          end
          local ok, err = pcall(vim.api.nvim_buf_delete, item.bufnr, { force = false })
          if not ok then
            vim.notify("weld: " .. tostring(err), vim.log.levels.WARN)
            return
          end
          session:set_items(collect_buffers())
        end,
      },
    },
  }
end

-- 4. Recent Files (vim.v.oldfiles filtered to existing files)
function M.recent(opts)
  opts = opts or {}
  local cwd = vim.fs.normalize(opts.cwd or vim.uv.cwd() or vim.fn.getcwd())
  local cwd_only = opts.cwd_only == true

  return {
    title = opts.title or (cwd_only and "Recent Files (cwd)" or "Recent Files"),
    root = cwd,
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      local seen = {}
      local items = {}
      for _, f in ipairs(vim.v.oldfiles or {}) do
        if type(f) == "string" and f ~= "" then
          local norm = vim.fs.normalize(f)
          if not seen[norm] then
            seen[norm] = true
            local include = true
            if cwd_only and not vim.startswith(norm, cwd .. "/") then
              include = false
            end
            if include then
              local st = vim.uv.fs_stat(norm)
              if st and st.type == "file" then
                local display
                if vim.startswith(norm, cwd .. "/") then
                  display = norm:sub(#cwd + 2)
                else
                  display = vim.fn.fnamemodify(norm, ":~")
                end
                local glyph, icon_hl = icons.file(display)
                local icon_prefix = glyph .. " "
                local hls = { { 0, #icon_prefix, icon_hl } }
                local dhl = dir_highlight(display, #icon_prefix)
                if dhl then
                  hls[#hls + 1] = dhl
                end
                items[#items + 1] = {
                  text = display,
                  display = icon_prefix .. display,
                  path = norm,
                  match_offset = #icon_prefix,
                  highlights = hls,
                }
              end
            end
          end
        end
      end
      session:set_items(items)
    end,
  }
end

-- 5. Diagnostics (Workspace or Buffer)
local SEV_META = {
  [vim.diagnostic.severity.ERROR] = { icon = "", hl = "DiagnosticError" },
  [vim.diagnostic.severity.WARN] = { icon = "", hl = "DiagnosticWarn" },
  [vim.diagnostic.severity.INFO] = { icon = "", hl = "DiagnosticInfo" },
  [vim.diagnostic.severity.HINT] = { icon = "", hl = "DiagnosticHint" },
}

function M.diagnostics(opts)
  opts = opts or {}
  local root = get_root(opts)
  local target_bufnr = opts.bufnr
  if target_bufnr == 0 then
    target_bufnr = vim.api.nvim_get_current_buf()
  end

  return {
    title = opts.title or (target_bufnr and "Buffer Diagnostics" or "Workspace Diagnostics"),
    root = root,
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      local diags = vim.diagnostic.get(target_bufnr)
      table.sort(diags, function(a, b)
        if a.severity ~= b.severity then
          return (a.severity or 9) < (b.severity or 9)
        end
        if a.bufnr ~= b.bufnr then
          return (a.bufnr or 0) < (b.bufnr or 0)
        end
        return (a.lnum or 0) < (b.lnum or 0)
      end)

      local items = {}
      for _, d in ipairs(diags) do
        local meta = SEV_META[d.severity] or { icon = "?", hl = "Normal" }
        local bname = d.bufnr and vim.api.nvim_buf_is_valid(d.bufnr) and vim.api.nvim_buf_get_name(d.bufnr) or ""
        local rel = bname ~= "" and vim.fs.normalize(bname) or "[No Name]"
        if vim.startswith(rel, root .. "/") then
          rel = rel:sub(#root + 2)
        elseif bname ~= "" then
          rel = vim.fn.fnamemodify(rel, ":~:.")
        end

        local lnum = (d.lnum or 0) + 1
        local col = (d.col or 0) + 1
        local msg = (d.message or ""):gsub("[\r\n]+", " ")
        local loc = string.format("%s:%d:%d ", rel, lnum, col)
        local prefix = meta.icon .. " "
        local display = prefix .. loc .. msg

        local hls = {
          { 0, #meta.icon, meta.hl },
          { #prefix + #rel, #prefix + #loc, "WeldPickerLineNr" },
        }
        local dhl = dir_highlight(rel, #prefix)
        if dhl then
          hls[#hls + 1] = dhl
        end

        items[#items + 1] = {
          text = loc .. msg,
          display = display,
          path = bname ~= "" and bname or nil,
          bufnr = d.bufnr,
          line = lnum,
          col = col,
          match_offset = #prefix,
          highlights = hls,
          data = { line_text = msg },
        }
      end

      session:set_items(items)
    end,
  }
end

-- 6. LSP Symbols (Document or Workspace)
local SYMBOL_KINDS = {}
for k, v in pairs(vim.lsp.protocol.SymbolKind) do
  if type(k) == "number" and type(v) == "string" then
    SYMBOL_KINDS[k] = v
  end
end

local function flatten_doc_symbols(symbols, out, parent, bufnr, path)
  for _, sym in ipairs(symbols or {}) do
    local kind = SYMBOL_KINDS[sym.kind] or "Symbol"
    local name = sym.name or ""
    local full_name = parent and (parent .. "." .. name) or name
    local range = sym.selectionRange or sym.range or (sym.location and sym.location.range)
    local lnum = range and range.start and (range.start.line + 1) or 1
    local col = range and range.start and (range.start.character + 1) or 1
    local sym_path = path
    if sym.location and sym.location.uri then
      sym_path = vim.uri_to_fname(sym.location.uri)
    end

    local k_glyph, k_hl = icons.lsp_kind(kind)
    local icon_part = k_glyph .. " "
    local kind_tag = string.format("%-10s ", kind)
    local prefix = icon_part .. kind_tag
    local line_tag = string.format(" :%d", lnum)
    local display = prefix .. full_name .. line_tag

    out[#out + 1] = {
      text = full_name,
      display = display,
      path = sym_path,
      bufnr = (sym_path == path) and bufnr or nil,
      line = lnum,
      col = col,
      match_offset = #prefix,
      highlights = {
        { 0, #icon_part, k_hl },
        { #icon_part, #prefix, "WeldPickerDir" },
        { #prefix + #full_name, #display, "WeldPickerLineNr" },
      },
    }

    if sym.children and #sym.children > 0 then
      flatten_doc_symbols(sym.children, out, full_name, bufnr, path)
    end
  end
end

function M.lsp_symbols(opts)
  opts = opts or {}
  local workspace = opts.workspace == true
  local orig_buf = vim.api.nvim_get_current_buf()
  local orig_path = vim.api.nvim_buf_get_name(orig_buf)
  local root = get_root(opts)

  if workspace then
    return {
      title = opts.title or "Workspace Symbols",
      root = root,
      mode = "live",
      initial_query = opts.query or "",
      on_open = function(session)
        local clients = vim.lsp.get_clients({ bufnr = orig_buf, method = "workspace/symbol" })
        if #clients == 0 then
          session:set_status("no LSP")
          return
        end
        -- Trigger an initial empty query to populate workspace symbols if server supports it
        session.spec.on_query(session, "", session.gen)
      end,
      on_query = function(session, query, gen)
        local clients = vim.lsp.get_clients({ bufnr = orig_buf, method = "workspace/symbol" })
        if #clients == 0 then
          session:set_status("no LSP")
          return
        end
        session:set_loading(true)
        vim.lsp.buf_request_all(orig_buf, "workspace/symbol", { query = query or "" }, function(results)
          if not session:is_valid(gen) then
            return
          end
          local items = {}
          for _, res in pairs(results or {}) do
            if res.result and type(res.result) == "table" then
              flatten_doc_symbols(res.result, items, nil, nil, nil)
            end
          end
          session:set_filtered(items)
        end)
      end,
    }
  end

  return {
    title = opts.title or "Document Symbols",
    root = root,
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      local clients = vim.lsp.get_clients({ bufnr = orig_buf, method = "textDocument/documentSymbol" })
      if #clients == 0 then
        session:set_status("no LSP")
        return
      end
      session:set_loading(true)
      local gen = session.gen
      local params = { textDocument = vim.lsp.util.make_text_document_params(orig_buf) }
      vim.lsp.buf_request_all(orig_buf, "textDocument/documentSymbol", params, function(results)
        if not session:is_valid(gen) then
          return
        end
        local items = {}
        for _, res in pairs(results or {}) do
          if res.result and type(res.result) == "table" then
            flatten_doc_symbols(res.result, items, nil, orig_buf, orig_path)
          end
        end
        session:set_items(items)
      end)
    end,
  }
end

-- 7. Keymaps (global + buffer-local across n/i/v/x/o/t)
function M.keymaps(opts)
  opts = opts or {}
  local orig_buf = vim.api.nvim_get_current_buf()
  local modes = { "n", "i", "v", "x", "o", "t" }

  return {
    title = opts.title or "Keymaps",
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      local items = {}
      local function add_maps(list, scope)
        for _, km in ipairs(list or {}) do
          local mode = km.mode or "n"
          local lhs = km.lhs or ""
          local desc = km.desc or ""
          local rhs = km.rhs or (km.callback and "<Lua callback>" or "")
          local label = desc ~= "" and desc or rhs
          local prefix = string.format("[%s] %-14s ", mode, lhs)
          local display = prefix .. label

          items[#items + 1] = {
            text = mode .. " " .. lhs .. " " .. label,
            display = display,
            match_offset = 0,
            highlights = {
              { 0, 3, "WeldPickerLineNr" },
              { 4, #prefix, "WeldPickerPrompt" },
            },
            preview_title = "Keymap: " .. lhs,
            preview_lines = {
              "Mode:  " .. mode,
              "LHS:   " .. lhs,
              "Scope: " .. scope,
              "Desc:  " .. (desc ~= "" and desc or "(none)"),
              "RHS:   " .. (rhs ~= "" and rhs or "(none)"),
            },
            data = { mode = mode, lhs = lhs, desc = desc, rhs = rhs },
          }
        end
      end

      for _, mode in ipairs(modes) do
        add_maps(vim.api.nvim_buf_get_keymap(orig_buf, mode), "buffer")
        add_maps(vim.api.nvim_get_keymap(mode), "global")
      end

      session:set_items(items)
    end,
    on_confirm = function(item)
      if item and item.data and item.data.mode == "n" and item.data.lhs then
        local keys = vim.api.nvim_replace_termcodes(item.data.lhs, true, false, true)
        vim.api.nvim_feedkeys(keys, "m", false)
      elseif item and item.data then
        vim.notify(
          string.format("[%s] %s -> %s", item.data.mode, item.data.lhs, item.data.desc ~= "" and item.data.desc or item.data.rhs),
          vim.log.levels.INFO,
          { title = "weld" }
        )
      end
    end,
  }
end

-- 8. Help Pages (reads Neovim doc/tags across rtp)
function M.help(opts)
  opts = opts or {}

  return {
    title = opts.title or "Help Pages",
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      local tag_files = vim.api.nvim_get_runtime_file("doc/tags", true)
      local seen = {}
      local items = {}

      for _, tf in ipairs(tag_files) do
        local doc_dir = vim.fn.fnamemodify(tf, ":h")
        local ok, lines = pcall(vim.fn.readfile, tf)
        if ok and type(lines) == "table" then
          for _, line in ipairs(lines) do
            local tag, file = line:match("^([^\t]+)\t([^\t]+)\t")
            if tag and file and not seen[tag] then
              seen[tag] = true
              items[#items + 1] = {
                text = tag,
                display = tag,
                path = doc_dir .. "/" .. file,
                preview_title = file,
                match_offset = 0,
                data = { tag = tag, file = file },
              }
            end
          end
        end
      end

      session:set_items(items)
    end,
    on_confirm = function(item, cmd)
      if not item or not item.data or not item.data.tag then
        return
      end
      local prefix = ""
      if cmd == "vsplit" then
        prefix = "vert "
      elseif cmd == "tabedit" then
        prefix = "tab "
      end
      pcall(vim.cmd, prefix .. "help " .. item.data.tag)
    end,
  }
end

-- 9. Commands (:command / nvim_get_commands)
function M.commands(opts)
  opts = opts or {}
  local orig_buf = vim.api.nvim_get_current_buf()

  return {
    title = opts.title or "Commands",
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      local items = {}
      local seen = {}

      local function add_cmds(tbl, scope)
        for name, info in pairs(tbl or {}) do
          if not seen[name] then
            seen[name] = true
            local desc = info.definition or ""
            local prefix = ":" .. name .. " "
            local display = desc ~= "" and (prefix .. desc) or (":" .. name)
            local hls = {
              { 0, desc ~= "" and #prefix or #display, "WeldPickerPrompt" },
            }
            if desc ~= "" then
              hls[#hls + 1] = { #prefix, #display, "WeldPickerDir" }
            end
            items[#items + 1] = {
              text = name,
              display = display,
              match_offset = 1, -- skip leading ':'
              highlights = hls,
              preview_title = ":" .. name,
              preview_lines = {
                "Command:    :" .. name,
                "Scope:      " .. scope,
                "Nargs:      " .. tostring(info.nargs or "0"),
                "Bang:       " .. tostring(info.bang or false),
                "Definition: " .. (desc ~= "" and desc or "(Lua callback)"),
              },
              data = { name = name, nargs = info.nargs },
            }
          end
        end
      end

      add_cmds(vim.api.nvim_buf_get_commands(orig_buf, {}), "buffer")
      add_cmds(vim.api.nvim_get_commands({}), "global")

      table.sort(items, function(a, b)
        return a.text < b.text
      end)

      session:set_items(items)
    end,
    on_confirm = function(item)
      if not item or not item.data or not item.data.name then
        return
      end
      if item.data.nargs == "0" then
        pcall(vim.cmd, item.data.name)
      else
        vim.api.nvim_feedkeys(":" .. item.data.name .. " ", "n", false)
      end
    end,
  }
end

-- 10. Command History (vim.fn.histget(":", -i))
function M.command_history(opts)
  opts = opts or {}

  return {
    title = opts.title or "Command History",
    mode = "static",
    preview = false,
    initial_query = opts.query,
    on_open = function(session)
      local total = vim.fn.histnr(":")
      local seen = {}
      local items = {}

      for i = 1, math.min(total, 500) do
        local entry = vim.fn.histget(":", -i)
        if type(entry) == "string" and entry ~= "" and not seen[entry] then
          seen[entry] = true
          items[#items + 1] = {
            text = entry,
            display = ":" .. entry,
            match_offset = 1,
            highlights = {
              { 0, 1, "WeldPickerLineNr" },
            },
          }
        end
      end

      session:set_items(items)
    end,
    on_confirm = function(item)
      if not item or not item.text or item.text == "" then
        return
      end
      vim.fn.histadd(":", item.text)
      local ok, err = pcall(vim.cmd, item.text)
      if not ok then
        vim.notify("weld: " .. tostring(err), vim.log.levels.ERROR)
      end
    end,
  }
end

-- Shared helpers for extra LazyVim-parity sources
local NS_HL_PREVIEW = vim.api.nvim_create_namespace("weld_picker_hl_preview")

local function rel_path(path, root)
  if not path or path == "" then
    return "[No Name]"
  end
  local norm = vim.fs.normalize(path)
  local rel
  if root and root ~= "" and vim.startswith(norm, root .. "/") then
    rel = norm:sub(#root + 2)
  else
    rel = vim.fn.fnamemodify(norm, ":~:.")
  end
  return (rel:gsub("[\r\n]+", " "))
end

local function open_item_location(item, cmd, push_jump)
  cmd = cmd or "edit"
  if push_jump and cmd == "edit" then
    pcall(vim.cmd, "normal! m'")
  end
  if item.bufnr and vim.api.nvim_buf_is_valid(item.bufnr) then
    if cmd == "split" then
      vim.cmd("split")
      vim.api.nvim_win_set_buf(0, item.bufnr)
    elseif cmd == "vsplit" then
      vim.cmd("vsplit")
      vim.api.nvim_win_set_buf(0, item.bufnr)
    elseif cmd == "tabedit" then
      vim.cmd("tab split")
      vim.api.nvim_win_set_buf(0, item.bufnr)
    else
      vim.api.nvim_win_set_buf(0, item.bufnr)
    end
  elseif item.path and item.path ~= "" then
    pcall(vim.cmd, cmd .. " " .. vim.fn.fnameescape(item.path))
  end

  if item.line and item.line >= 1 then
    local win = vim.api.nvim_get_current_win()
    local function place()
      if not vim.api.nvim_win_is_valid(win) then
        return
      end
      local buf = vim.api.nvim_win_get_buf(win)
      local total = vim.api.nvim_buf_line_count(buf)
      local lnum = math.max(1, math.min(item.line, total))
      local line_str = vim.api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ""
      local col0 = math.max(0, math.min((item.col or 1) - 1, math.max(0, #line_str - 1)))
      pcall(vim.api.nvim_win_set_cursor, win, { lnum, col0 })
      pcall(vim.api.nvim_win_call, win, function()
        vim.cmd("normal! zz")
      end)
    end
    place()
    vim.schedule(place)
  end
end

local function fmt_hex(color)
  if type(color) ~= "number" then
    return nil
  end
  return string.format("#%06x", color)
end

local function format_rel_time(ts, now)
  if not ts or ts <= 0 then
    return "initial"
  end
  local diff = math.max(0, (now or os.time()) - ts)
  if diff < 5 then
    return "just now"
  elseif diff < 60 then
    return string.format("%ds ago", diff)
  elseif diff < 3600 then
    return string.format("%dm ago", math.floor(diff / 60))
  elseif diff < 86400 then
    return string.format("%dh ago", math.floor(diff / 3600))
  else
    return string.format("%dd ago", math.floor(diff / 86400))
  end
end

-- 11. Marks (buffer + global marks)
function M.marks(opts)
  opts = opts or {}
  local orig_buf = vim.api.nvim_get_current_buf()
  local orig_path = vim.api.nvim_buf_get_name(orig_buf)
  local root = get_root(opts)

  return {
    title = opts.title or "Marks",
    root = root,
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      local items = {}
      local seen = {}

      local function add_mark(m, is_local)
        local raw_mark = m.mark or ""
        local mark_char = raw_mark:gsub("^'", "")
        if mark_char == "" or seen[mark_char] then
          return
        end
        local pos = m.pos or {}
        local lnum = pos[2] or 0
        if lnum <= 0 then
          return
        end
        local col = math.max(1, pos[3] or 1)

        local bufnr = nil
        local abs_path = nil
        if is_local then
          bufnr = orig_buf
          abs_path = orig_path ~= "" and orig_path or nil
        else
          local pbuf = pos[1]
          if pbuf and pbuf > 0 and vim.api.nvim_buf_is_valid(pbuf) then
            bufnr = pbuf
            local bname = vim.api.nvim_buf_get_name(pbuf)
            if bname ~= "" then
              abs_path = bname
            end
          end
          if (not abs_path or abs_path == "") and m.file and m.file ~= "" then
            abs_path = vim.fn.fnamemodify(vim.fn.expand(m.file), ":p")
          end
        end

        seen[mark_char] = true
        local rel = abs_path and rel_path(abs_path, root) or "[No Name]"
        local ft = (bufnr and vim.api.nvim_buf_is_valid(bufnr)) and vim.bo[bufnr].filetype or nil
        local glyph, icon_hl = icons.file(rel, ft)
        local icon_part = glyph .. " "
        local mark_part = string.format("%-2s ", mark_char)
        local line_tag = ":" .. tostring(lnum)
        local body = mark_part .. rel .. line_tag
        local display = icon_part .. body

        local hls = {
          { 0, #icon_part, icon_hl },
          { #icon_part, #icon_part + #mark_part, "WeldPickerPrompt" },
          { #icon_part + #mark_part + #rel, #display, "WeldPickerLineNr" },
        }
        local dhl = dir_highlight(rel, #icon_part + #mark_part)
        if dhl then
          hls[#hls + 1] = dhl
        end

        items[#items + 1] = {
          text = body,
          display = display,
          path = abs_path,
          bufnr = bufnr,
          line = lnum,
          col = col,
          match_offset = #icon_part,
          highlights = hls,
          data = { mark = mark_char, is_local = is_local },
        }
      end

      if vim.api.nvim_buf_is_valid(orig_buf) then
        for _, m in ipairs(vim.fn.getmarklist(orig_buf) or {}) do
          add_mark(m, true)
        end
      end
      for _, m in ipairs(vim.fn.getmarklist() or {}) do
        add_mark(m, false)
      end

      session:set_items(items)
    end,
    on_confirm = function(item, cmd)
      if not item then
        return
      end
      open_item_location(item, cmd, true)
    end,
  }
end

-- 12. Jumps (vim.fn.getjumplist(orig_win), most recent first)
function M.jumps(opts)
  opts = opts or {}
  local orig_win = vim.api.nvim_get_current_win()
  local root = get_root(opts)

  return {
    title = opts.title or "Jumplist",
    root = root,
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      local jl = vim.api.nvim_win_is_valid(orig_win) and vim.fn.getjumplist(orig_win) or { {}, 0 }
      local entries = (type(jl) == "table" and type(jl[1]) == "table") and jl[1] or {}
      local cur_idx = (type(jl) == "table" and tonumber(jl[2]) or #entries) + 1

      local items = {}
      for i = #entries, 1, -1 do
        local e = entries[i]
        local bufnr = (e.bufnr and e.bufnr > 0 and vim.api.nvim_buf_is_valid(e.bufnr)) and e.bufnr or nil
        local abs_path = bufnr and vim.api.nvim_buf_get_name(bufnr) or ""
        if abs_path == "" and e.filename and e.filename ~= "" then
          abs_path = vim.fn.fnamemodify(vim.fn.expand(e.filename), ":p")
        end

        if bufnr or abs_path ~= "" then
          local rel = abs_path ~= "" and rel_path(abs_path, root) or ("[Buffer " .. tostring(bufnr) .. "]")
          local lnum = math.max(1, e.lnum or 1)
          local col = (e.col or 0) + 1
          local ft = bufnr and vim.bo[bufnr].filetype or nil
          local glyph, icon_hl = icons.file(rel, ft)

          local delta = i - cur_idx
          local idx_part = delta == 0 and "  0 " or string.format("%+3d ", delta)
          local icon_part = glyph .. " "
          local loc = string.format("%s:%d", rel, lnum)

          local snippet = ""
          if bufnr and vim.api.nvim_buf_is_loaded(bufnr) then
            local line_text = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1]
            if line_text then
              snippet = vim.trim(line_text)
            end
          end

          local body = snippet ~= "" and (loc .. "  " .. snippet) or loc
          local prefix = idx_part .. icon_part
          local display = prefix .. body

          local hls = {
            { 0, #idx_part, delta == 0 and "WeldPickerPrompt" or "WeldPickerLineNr" },
            { #idx_part, #prefix, icon_hl },
            { #prefix + #rel, #prefix + #loc, "WeldPickerLineNr" },
          }
          local dhl = dir_highlight(rel, #prefix)
          if dhl then
            hls[#hls + 1] = dhl
          end
          if snippet ~= "" then
            hls[#hls + 1] = { #prefix + #loc + 2, #display, "WeldPickerDir" }
          end

          items[#items + 1] = {
            text = body,
            display = display,
            path = abs_path ~= "" and abs_path or nil,
            bufnr = bufnr,
            line = lnum,
            col = col,
            match_offset = #prefix,
            highlights = hls,
            data = { index = i, delta = delta, line_text = snippet ~= "" and snippet or loc },
          }
        end
      end

      session:set_items(items)
    end,
    on_confirm = function(item, cmd)
      if not item then
        return
      end
      open_item_location(item, cmd, false)
    end,
  }
end

-- 13. Highlights (live colored swatch + resolved attributes + styled preview + yank)
function M.highlights(opts)
  opts = opts or {}

  return {
    title = opts.title or "Highlights",
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      local groups = vim.fn.getcompletion("", "highlight")
      table.sort(groups)

      local swatch_glyph = "██"
      local swatch = swatch_glyph .. " "
      local items = {}

      for _, name in ipairs(groups) do
        local ok_raw, raw = pcall(vim.api.nvim_get_hl, 0, { name = name, link = true })
        local ok_res, res = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
        raw = ok_raw and raw or {}
        res = ok_res and res or {}

        local attrs = {}
        for _, key in ipairs({ "bold", "italic", "underline", "undercurl", "strikethrough", "reverse" }) do
          if res[key] then
            attrs[#attrs + 1] = key
          end
        end

        local parts = {}
        if raw.link then
          parts[#parts + 1] = "-> " .. raw.link
        end
        local fg_hex = fmt_hex(res.fg)
        local bg_hex = fmt_hex(res.bg)
        local sp_hex = fmt_hex(res.sp)
        if fg_hex then
          parts[#parts + 1] = "fg=" .. fg_hex
        end
        if bg_hex then
          parts[#parts + 1] = "bg=" .. bg_hex
        end
        if sp_hex then
          parts[#parts + 1] = "sp=" .. sp_hex
        end
        if #attrs > 0 then
          parts[#parts + 1] = table.concat(attrs, ",")
        end

        local summary = table.concat(parts, " ")
        local name_col = string.format("%-32s ", name)
        local display = swatch .. name_col .. summary

        local hls = {
          { 0, #swatch_glyph, name },
        }
        if summary ~= "" then
          hls[#hls + 1] = { #swatch + #name_col, #display, "WeldPickerDir" }
        end

        items[#items + 1] = {
          text = name,
          display = display,
          match_offset = #swatch,
          highlights = hls,
          preview_title = "Highlight: " .. name,
          preview_lines = {
            "Highlight:  " .. name,
            "Link:       " .. (raw.link or "(none)"),
            "Foreground: " .. (fg_hex or "(none)"),
            "Background: " .. (bg_hex or "(none)"),
            "Special:    " .. (sp_hex or "(none)"),
            "Attributes: " .. (#attrs > 0 and table.concat(attrs, ", ") or "(none)"),
            "",
            "Sample:",
            "  ████████  " .. name,
            "  The quick brown fox jumps over the lazy dog 0123456789",
            "  local function weld(opts) return opts.accent or '#6e94b2' end",
            "  struct Highlight { fg: Option<u32>, bg: Option<u32> }",
          },
          data = { name = name },
        }
      end

      local orig_render = session.render_preview_now
      session.render_preview_now = function(self)
        orig_render(self)
        if self.closed or not self.preview_buf or not vim.api.nvim_buf_is_valid(self.preview_buf) then
          return
        end
        vim.api.nvim_buf_clear_namespace(self.preview_buf, NS_HL_PREVIEW, 0, -1)
        local cur = self:get_selected()
        if not cur or not cur.data or not cur.data.name then
          return
        end
        local hl_name = cur.data.name
        local line_count = vim.api.nvim_buf_line_count(self.preview_buf)
        for row = 8, math.min(11, line_count - 1) do
          local line_str = vim.api.nvim_buf_get_lines(self.preview_buf, row, row + 1, false)[1] or ""
          if #line_str > 2 then
            pcall(vim.api.nvim_buf_set_extmark, self.preview_buf, NS_HL_PREVIEW, row, 2, {
              end_row = row,
              end_col = #line_str,
              hl_group = hl_name,
              priority = 200,
            })
          end
        end
      end

      session:set_items(items)
    end,
    on_confirm = function(item)
      if not item or not item.data or not item.data.name then
        return
      end
      local name = item.data.name
      pcall(vim.fn.setreg, "+", name)
      pcall(vim.fn.setreg, '"', name)
      vim.notify("Yanked highlight: " .. name, vim.log.levels.INFO, { title = "weld" })
    end,
  }
end

-- 14. Autocmds (vim.api.nvim_get_autocmds({}))
function M.autocmds(opts)
  opts = opts or {}

  return {
    title = opts.title or "Autocmds",
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      local list = vim.api.nvim_get_autocmds({})
      local glyph, icon_hl = icons.lsp_kind("Event")
      local icon_part = glyph .. " "
      local items = {}

      for _, au in ipairs(list) do
        local event = au.event or ""
        local group = au.group_name or (au.group and tostring(au.group) or "")
        local pattern = au.pattern or (au.buffer and ("<buf:" .. tostring(au.buffer) .. ">") or "*")
        local desc = (au.desc or ""):gsub("[\r\n]+", " ")
        local cmd = (au.command or ""):gsub("[\r\n]+", " ")

        local cb_src, cb_line = nil, nil
        if type(au.callback) == "function" then
          local info = debug.getinfo(au.callback, "Sl")
          if info and type(info.source) == "string" and vim.startswith(info.source, "@") then
            cb_src = info.source:sub(2)
            cb_line = (info.linedefined and info.linedefined > 0) and info.linedefined or 1
          end
        end

        local action = desc ~= "" and desc
          or (cmd ~= "" and cmd
            or (cb_src and (vim.fn.fnamemodify(cb_src, ":t") .. ":" .. tostring(cb_line)) or "<Lua callback>"))

        local ev_part = string.format("%-18s ", event)
        local grp_part = string.format("%-18s ", group ~= "" and group or "-")
        local pat_part = string.format("%-12s ", pattern)
        local body = ev_part .. grp_part .. pat_part .. action
        local display = icon_part .. body

        local preview_lines = {
          "Event:    " .. event,
          "Group:    " .. (group ~= "" and group or "(none)"),
          "Pattern:  " .. pattern,
          "Buffer:   " .. (au.buffer and tostring(au.buffer) or "global"),
          "Once:     " .. tostring(au.once or false),
          "Desc:     " .. (desc ~= "" and desc or "(none)"),
          "Command:  " .. (cmd ~= "" and cmd or "(none)"),
        }
        if cb_src then
          preview_lines[#preview_lines + 1] = "Callback: " .. cb_src .. ":" .. tostring(cb_line)
        elseif au.callback then
          preview_lines[#preview_lines + 1] = "Callback: <Lua function>"
        end

        items[#items + 1] = {
          text = body,
          display = display,
          match_offset = #icon_part,
          highlights = {
            { 0, #icon_part, icon_hl },
            { #icon_part, #icon_part + #ev_part, "WeldPickerPrompt" },
            { #icon_part + #ev_part, #icon_part + #ev_part + #grp_part, "WeldIconCyan" },
            { #icon_part + #ev_part + #grp_part, #icon_part + #ev_part + #grp_part + #pat_part, "WeldPickerLineNr" },
            { #icon_part + #ev_part + #grp_part + #pat_part, #display, "WeldPickerDir" },
          },
          preview_title = "Autocmd: " .. event,
          preview_lines = preview_lines,
          data = {
            event = event,
            group = group,
            pattern = pattern,
            action = action,
            cb_src = cb_src,
            cb_line = cb_line,
          },
        }
      end

      session:set_items(items)
    end,
    on_confirm = function(item, cmd)
      if not item or not item.data then
        return
      end
      if item.data.cb_src and vim.uv.fs_stat(item.data.cb_src) then
        open_item_location({ path = item.data.cb_src, line = item.data.cb_line or 1, col = 1 }, cmd, true)
      else
        vim.notify(
          string.format("[%s] %s (%s): %s", item.data.event, item.data.group ~= "" and item.data.group or "-", item.data.pattern, item.data.action),
          vim.log.levels.INFO,
          { title = "weld" }
        )
      end
    end,
  }
end

-- 15. Icons (Nerd Font browser — curated from weld.icons + verified JetBrainsMono Nerd Font glyphs)
local ICON_CATALOG = {
  -- Files & Languages
  { glyph = "", name = "lua", category = "file", hl = "WeldIconBlue" },
  { glyph = "", name = "rust", category = "file", hl = "WeldIconRed" },
  { glyph = "", name = "go", category = "file", hl = "WeldIconBrightCyan" },
  { glyph = "", name = "python", category = "file", hl = "WeldIconYellow" },
  { glyph = "", name = "typescript", category = "file", hl = "WeldIconAzure" },
  { glyph = "", name = "react / tsx", category = "file", hl = "WeldIconBrightCyan" },
  { glyph = "", name = "javascript", category = "file", hl = "WeldIconYellow" },
  { glyph = "", name = "nodejs / package.json", category = "file", hl = "WeldIconGreen" },
  { glyph = "", name = "json", category = "file", hl = "WeldIconYellow" },
  { glyph = "", name = "toml", category = "file", hl = "WeldIconYellow" },
  { glyph = "", name = "yaml / config", category = "file", hl = "WeldIconMagenta" },
  { glyph = "", name = "markdown", category = "file", hl = "WeldIconCyan" },
  { glyph = "", name = "shell / terminal", category = "file", hl = "WeldIconGreen" },
  { glyph = "", name = "html", category = "file", hl = "WeldIconRed" },
  { glyph = "", name = "css", category = "file", hl = "WeldIconBlue" },
  { glyph = "", name = "scss / sass", category = "file", hl = "WeldIconMagenta" },
  { glyph = "", name = "c", category = "file", hl = "WeldIconBlue" },
  { glyph = "", name = "cpp", category = "file", hl = "WeldIconBlue" },
  { glyph = "", name = "c-header", category = "file", hl = "WeldIconMagenta" },
  { glyph = "", name = "java", category = "file", hl = "WeldIconRed" },
  { glyph = "", name = "ruby", category = "file", hl = "WeldIconRed" },
  { glyph = "", name = "php", category = "file", hl = "WeldIconMagenta" },
  { glyph = "", name = "sql / database", category = "file", hl = "WeldIconCyan" },
  { glyph = "", name = "vim / neovim", category = "file", hl = "WeldIconGreen" },
  { glyph = "", name = "zig", category = "file", hl = "WeldIconYellow" },
  { glyph = "", name = "nix", category = "file", hl = "WeldIconBlue" },
  { glyph = "󰡨", name = "docker", category = "file", hl = "WeldIconBlue" },
  { glyph = "", name = "makefile / justfile", category = "file", hl = "WeldIconYellow" },
  { glyph = "", name = "editorconfig", category = "file", hl = "WeldIconMuted" },
  { glyph = "", name = "env / secrets", category = "file", hl = "WeldIconYellow" },
  { glyph = "", name = "lock", category = "file", hl = "WeldIconMuted" },
  { glyph = "󰐅", name = "treesitter / query", category = "file", hl = "WeldIconGreen" },
  { glyph = "󰜡", name = "svg / vector", category = "file", hl = "WeldIconYellow" },
  { glyph = "󰋩", name = "image", category = "file", hl = "WeldIconMagenta" },
  { glyph = "", name = "pdf", category = "file", hl = "WeldIconRed" },
  { glyph = "󰈙", name = "file / text", category = "file", hl = "WeldIconMuted" },
  { glyph = "󰗀", name = "xml", category = "file", hl = "WeldIconYellow" },
  { glyph = "", name = "csv / table", category = "file", hl = "WeldIconGreen" },
  { glyph = "", name = "vue", category = "file", hl = "WeldIconGreen" },
  { glyph = "", name = "svelte", category = "file", hl = "WeldIconRed" },
  { glyph = "", name = "astro", category = "file", hl = "WeldIconMagenta" },
  { glyph = "", name = "graphql", category = "file", hl = "WeldIconMagenta" },
  { glyph = "", name = "protobuf", category = "file", hl = "WeldIconCyan" },
  { glyph = "󱁢", name = "terraform", category = "file", hl = "WeldIconMagenta" },
  { glyph = "󰂺", name = "readme / docs", category = "file", hl = "WeldIconCyan" },
  { glyph = "󰿃", name = "license", category = "file", hl = "WeldIconYellow" },
  { glyph = "󰋖", name = "help", category = "file", hl = "WeldIconCyan" },
  -- LSP Kinds
  { glyph = "󰉿", name = "Text", category = "lsp", hl = "WeldIconMuted" },
  { glyph = "", name = "Folder", category = "lsp", hl = "WeldIconBlue" },
  { glyph = "", name = "FolderOpen", category = "lsp", hl = "WeldIconBlue" },
  { glyph = "󰏗", name = "Module / Package", category = "lsp", hl = "WeldIconMagenta" },
  { glyph = "󰌗", name = "Namespace", category = "lsp", hl = "WeldIconMagenta" },
  { glyph = "󰠱", name = "Class", category = "lsp", hl = "WeldIconYellow" },
  { glyph = "󰊕", name = "Function / Method", category = "lsp", hl = "WeldIconBlue" },
  { glyph = "󰜢", name = "Property", category = "lsp", hl = "WeldIconAzure" },
  { glyph = "󰇽", name = "Field", category = "lsp", hl = "WeldIconAzure" },
  { glyph = "", name = "Constructor", category = "lsp", hl = "WeldIconYellow" },
  { glyph = "", name = "Enum", category = "lsp", hl = "WeldIconYellow" },
  { glyph = "", name = "Interface", category = "lsp", hl = "WeldIconCyan" },
  { glyph = "󰀫", name = "Variable", category = "lsp", hl = "WeldIconAccent" },
  { glyph = "󰏿", name = "Constant", category = "lsp", hl = "WeldIconYellow" },
  { glyph = "󰀬", name = "String", category = "lsp", hl = "WeldIconGreen" },
  { glyph = "󰎠", name = "Number / Value", category = "lsp", hl = "WeldIconYellow" },
  { glyph = "◩", name = "Boolean", category = "lsp", hl = "WeldIconYellow" },
  { glyph = "󰅪", name = "Array", category = "lsp", hl = "WeldIconCyan" },
  { glyph = "󰅩", name = "Object", category = "lsp", hl = "WeldIconCyan" },
  { glyph = "󰌋", name = "Key / Keyword", category = "lsp", hl = "WeldIconMagenta" },
  { glyph = "", name = "Snippet", category = "lsp", hl = "WeldIconGreen" },
  { glyph = "󰏘", name = "Color / Palette", category = "lsp", hl = "WeldIconMagenta" },
  { glyph = "󰈇", name = "Reference", category = "lsp", hl = "WeldIconCyan" },
  { glyph = "󰑭", name = "Unit", category = "lsp", hl = "WeldIconYellow" },
  { glyph = "󰟢", name = "Null", category = "lsp", hl = "WeldIconMuted" },
  { glyph = "󰙅", name = "Struct", category = "lsp", hl = "WeldIconYellow" },
  { glyph = "", name = "Event / Zap", category = "lsp", hl = "WeldIconYellow" },
  { glyph = "󰆕", name = "Operator", category = "lsp", hl = "WeldIconCyan" },
  { glyph = "󰊄", name = "TypeParameter", category = "lsp", hl = "WeldIconMagenta" },
  { glyph = "󰆧", name = "Symbol / Cube", category = "lsp", hl = "WeldIconMuted" },
  -- Git
  { glyph = "", name = "git", category = "git", hl = "WeldIconRed" },
  { glyph = "", name = "git-branch", category = "git", hl = "WeldIconMagenta" },
  { glyph = "", name = "git-diff / hunks", category = "git", hl = "WeldIconRed" },
  { glyph = "▎", name = "git-bar", category = "git", hl = "WeldIconGreen" },
  { glyph = "", name = "git-delete-triangle", category = "git", hl = "WeldIconRed" },
  -- Diagnostics & Status
  { glyph = "", name = "error", category = "status", hl = "DiagnosticError" },
  { glyph = "", name = "warning", category = "status", hl = "DiagnosticWarn" },
  { glyph = "", name = "info", category = "status", hl = "DiagnosticInfo" },
  { glyph = "", name = "hint / lightbulb", category = "status", hl = "DiagnosticHint" },
  { glyph = "", name = "check / done", category = "status", hl = "WeldIconGreen" },
  { glyph = "", name = "bug / fixme", category = "status", hl = "WeldIconRed" },
  { glyph = "", name = "fire / hack", category = "status", hl = "WeldIconYellow" },
  { glyph = "", name = "clock / perf", category = "status", hl = "WeldIconCyan" },
  { glyph = "", name = "note", category = "status", hl = "WeldIconBlue" },
  { glyph = "", name = "gears / lsp-active", category = "status", hl = "WeldIconAccent" },
  -- UI, Which-Key & Navigation
  { glyph = "", name = "search / find", category = "ui", hl = "WeldIconBlue" },
  { glyph = "󰍉", name = "magnify", category = "ui", hl = "WeldIconBlue" },
  { glyph = "", name = "ai / copilot", category = "ui", hl = "WeldIconGreen" },
  { glyph = "󰓩", name = "buffers / tabs", category = "ui", hl = "WeldIconCyan" },
  { glyph = "", name = "code", category = "ui", hl = "WeldIconYellow" },
  { glyph = "󰖟", name = "web / live-server", category = "ui", hl = "WeldIconGreen" },
  { glyph = "󰗼", name = "quit / exit", category = "ui", hl = "WeldIconRed" },
  { glyph = "󰙵", name = "ui / toggle", category = "ui", hl = "WeldIconMagenta" },
  { glyph = "", name = "windows", category = "ui", hl = "WeldIconAzure" },
  { glyph = "󱡅", name = "harpoon / bookmark", category = "ui", hl = "WeldIconAccent" },
  { glyph = "", name = "symlink", category = "ui", hl = "WeldIconCyan" },
  { glyph = "󰈔", name = "new-file", category = "ui", hl = "WeldIconBlue" },
  { glyph = "󰈞", name = "find-file", category = "ui", hl = "WeldIconBlue" },
  { glyph = "󰋚", name = "recent / history", category = "ui", hl = "WeldIconYellow" },
  { glyph = "󰁯", name = "restore-session", category = "ui", hl = "WeldIconGreen" },
  { glyph = "󰉋", name = "folder-outline", category = "ui", hl = "WeldIconAccent" },
  { glyph = "󱉭", name = "root-folder", category = "ui", hl = "WeldIconAccent" },
  { glyph = "󰓙", name = "project", category = "ui", hl = "WeldIconMagenta" },
  { glyph = "󰝒", name = "file-plus", category = "ui", hl = "WeldIconGreen" },
  -- Symbols, Checkboxes & Markdown
  { glyph = "➜", name = "arrow-heavy", category = "symbol", hl = "WeldIconAccent" },
  { glyph = "→", name = "arrow-right", category = "symbol", hl = "WeldIconMuted" },
  { glyph = "", name = "chevron-right", category = "symbol", hl = "WeldIconMuted" },
  { glyph = "", name = "chevron-down", category = "symbol", hl = "WeldIconMuted" },
  { glyph = "󰄱", name = "checkbox-unchecked", category = "markdown", hl = "WeldIconMuted" },
  { glyph = "󰱒", name = "checkbox-checked", category = "markdown", hl = "WeldIconGreen" },
  { glyph = "󰉫", name = "heading-1", category = "markdown", hl = "WeldIconAccent" },
  { glyph = "󰉬", name = "heading-2", category = "markdown", hl = "WeldIconGreen" },
  { glyph = "󰉭", name = "heading-3", category = "markdown", hl = "WeldIconYellow" },
  { glyph = "󰉮", name = "heading-4", category = "markdown", hl = "WeldIconMagenta" },
  { glyph = "󰉯", name = "heading-5", category = "markdown", hl = "WeldIconCyan" },
  { glyph = "󰉰", name = "heading-6", category = "markdown", hl = "WeldIconRed" },
  { glyph = "●", name = "dot-filled", category = "symbol", hl = "WeldIconAccent" },
  { glyph = "•", name = "bullet", category = "symbol", hl = "WeldIconAccent" },
  { glyph = "■", name = "swatch-square", category = "symbol", hl = "WeldIconMagenta" },
  { glyph = "█", name = "block-full", category = "symbol", hl = "WeldIconAccent" },
}

function M.icons(opts)
  opts = opts or {}

  return {
    title = opts.title or "Icons",
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      icons.setup()
      local items = {}

      for _, entry in ipairs(ICON_CATALOG) do
        local glyph = entry.glyph
        local glyph_part = glyph .. "  "
        local name_col = string.format("%-24s ", entry.name)
        local cat_tag = "[" .. entry.category .. "]"
        local body = name_col .. cat_tag
        local display = glyph_part .. body

        local cp = vim.fn.char2nr(glyph)
        local hex_bytes = {}
        for i = 1, #glyph do
          hex_bytes[i] = string.format("\\x%02x", glyph:byte(i))
        end

        items[#items + 1] = {
          text = body,
          display = display,
          match_offset = #glyph_part,
          highlights = {
            { 0, #glyph, entry.hl },
            { #glyph_part + #name_col, #display, "WeldPickerDir" },
          },
          preview_title = "Icon: " .. entry.name,
          preview_lines = {
            "Glyph:     " .. glyph,
            "Name:      " .. entry.name,
            "Category:  " .. entry.category,
            "Highlight: " .. entry.hl,
            string.format("Codepoint: U+%04X", cp),
            "UTF-8:     " .. table.concat(hex_bytes, ""),
            "",
            'Lua:       "' .. glyph .. '"',
            "",
            "Press <CR> to copy glyph to clipboard (+ & \")",
          },
          data = entry,
        }
      end

      session:set_items(items)
    end,
    on_confirm = function(item)
      if not item or not item.data or not item.data.glyph then
        return
      end
      local glyph = item.data.glyph
      pcall(vim.fn.setreg, "+", glyph)
      pcall(vim.fn.setreg, '"', glyph)
      vim.notify(string.format("Copied icon %s (%s)", glyph, item.data.name), vim.log.levels.INFO, { title = "weld" })
    end,
  }
end

-- 16. Undo History (flattened undotree newest-first + scratch diff preview + silent undo <seq>)
function M.undo(opts)
  opts = opts or {}
  local orig_buf = vim.api.nvim_get_current_buf()

  return {
    title = opts.title or "Undo History",
    mode = "static",
    initial_query = opts.query,
    on_open = function(session)
      icons.setup()
      if not vim.api.nvim_buf_is_valid(orig_buf) then
        session:set_items({})
        return
      end

      local ok_tree, tree = pcall(vim.api.nvim_buf_call, orig_buf, vim.fn.undotree)
      if not ok_tree or type(tree) ~= "table" then
        session:set_items({})
        return
      end

      local seq_cur = tree.seq_cur or 0
      local now = os.time()
      local flat = {}

      local function flatten(entries, depth)
        for _, e in ipairs(entries or {}) do
          if e.alt then
            flatten(e.alt, depth + 1)
          end
          flat[#flat + 1] = {
            seq = e.seq or 0,
            time = e.time or 0,
            save = e.save,
            depth = depth,
            is_cur = (e.seq == seq_cur),
          }
        end
      end

      flatten(tree.entries, 0)

      -- Include initial state (seq 0)
      flat[#flat + 1] = {
        seq = 0,
        time = 0,
        save = nil,
        depth = 0,
        is_cur = (seq_cur == 0),
      }

      table.sort(flat, function(a, b)
        return a.seq > b.seq
      end)

      -- Prepare isolated scratch buffer clone of undo history so preview NEVER mutates orig_buf
      local cur_lines = vim.api.nvim_buf_get_lines(orig_buf, 0, -1, false)
      local cur_text = table.concat(cur_lines, "\n") .. "\n"
      local scratch_buf = nil
      local diff_cache = {}

      if tree.entries and #tree.entries > 0 then
        local tmp = vim.fn.tempname()
        local ok_w = pcall(vim.api.nvim_buf_call, orig_buf, function()
          vim.cmd("noautocmd silent wundo! " .. vim.fn.fnameescape(tmp))
        end)
        if ok_w and vim.uv.fs_stat(tmp) then
          local sbuf = vim.api.nvim_create_buf(false, true)
          vim.bo[sbuf].bufhidden = "wipe"
          vim.bo[sbuf].buftype = "nofile"
          vim.bo[sbuf].swapfile = false
          vim.bo[sbuf].buflisted = false
          pcall(function()
            vim.bo[sbuf].fileformat = vim.bo[orig_buf].fileformat
            vim.bo[sbuf].endofline = vim.bo[orig_buf].endofline
            vim.bo[sbuf].fixendofline = vim.bo[orig_buf].fixendofline
          end)
          vim.api.nvim_buf_set_lines(sbuf, 0, -1, false, cur_lines)
          local ok_r = pcall(vim.api.nvim_buf_call, sbuf, function()
            vim.cmd("noautocmd silent rundo " .. vim.fn.fnameescape(tmp))
          end)
          if ok_r then
            scratch_buf = sbuf
          else
            pcall(vim.api.nvim_buf_delete, sbuf, { force = true })
          end
        end
        pcall(vim.uv.fs_unlink, tmp)
      end

      local function cleanup_scratch()
        if scratch_buf and vim.api.nvim_buf_is_valid(scratch_buf) then
          pcall(vim.api.nvim_buf_delete, scratch_buf, { force = true })
        end
        scratch_buf = nil
      end

      local orig_close = session.close
      session.close = function(self)
        cleanup_scratch()
        return orig_close(self)
      end

      if session.prompt_buf and vim.api.nvim_buf_is_valid(session.prompt_buf) then
        vim.api.nvim_create_autocmd("BufWipeout", {
          buffer = session.prompt_buf,
          once = true,
          callback = cleanup_scratch,
        })
      end

      local items = {}
      for _, entry in ipairs(flat) do
        local marker = entry.save and "● " or (entry.is_cur and "▶ " or "  ")
        local marker_hl = entry.save and "WeldIconGreen" or (entry.is_cur and "WeldIconAccent" or "WeldPickerDir")
        local seq_part = string.format("#%-4d ", entry.seq)
        local rel_t = format_rel_time(entry.time, now)
        local time_part = string.format("%-10s ", rel_t)

        local tags = {}
        if entry.is_cur then
          tags[#tags + 1] = "(current)"
        end
        if entry.save then
          tags[#tags + 1] = "(saved #" .. tostring(entry.save) .. ")"
        end
        if entry.seq == 0 then
          tags[#tags + 1] = "(initial)"
        end
        if entry.depth > 0 then
          tags[#tags + 1] = "[branch]"
        end
        local tag_str = table.concat(tags, " ")

        local body = seq_part .. time_part .. tag_str
        local display = marker .. body
        local hls = {
          { 0, #marker, marker_hl },
          { #marker, #marker + #seq_part, "WeldPickerLineNr" },
          { #marker + #seq_part, #marker + #seq_part + #time_part, "WeldPickerDir" },
        }
        if tag_str ~= "" then
          hls[#hls + 1] = {
            #marker + #seq_part + #time_part,
            #display,
            entry.is_cur and "WeldPickerPrompt" or "WeldIconGreen",
          }
        end

        items[#items + 1] = {
          text = body,
          display = display,
          match_offset = #marker,
          highlights = hls,
          preview_title = "Undo #" .. tostring(entry.seq),
          data = entry,
        }
      end

      local orig_render = session.render_preview_now
      session.render_preview_now = function(self)
        local cur = self:get_selected()
        if cur and cur.data then
          local entry = cur.data
          local seq = entry.seq
          local cached = diff_cache[seq]
          if not cached then
            local ts_str = entry.time > 0 and os.date("%Y-%m-%d %H:%M:%S", entry.time) or "initial buffer state"
            local meta_lines = {
              "Undo Seq: #" .. tostring(seq),
              "Time:     " .. ts_str .. " (" .. format_rel_time(entry.time, now) .. ")",
              "Saved:    " .. (entry.save and ("yes (save #" .. tostring(entry.save) .. ")") or "no"),
              "Branch:   " .. (entry.depth > 0 and ("alt depth " .. tostring(entry.depth)) or "main"),
            }

            if entry.is_cur then
              meta_lines[#meta_lines + 1] = ""
              meta_lines[#meta_lines + 1] = "Current buffer state (no diff)."
              cached = { lines = meta_lines, ft = nil }
            elseif scratch_buf and vim.api.nvim_buf_is_valid(scratch_buf) then
              local ok_u, state_lines = pcall(vim.api.nvim_buf_call, scratch_buf, function()
                vim.cmd("noautocmd silent undo " .. tostring(seq))
                return vim.api.nvim_buf_get_lines(scratch_buf, 0, -1, false)
              end)
              if ok_u and type(state_lines) == "table" then
                local state_text = table.concat(state_lines, "\n") .. "\n"
                local diff_str = vim.text.diff(cur_text, state_text, { ctxlen = 3 })
                if diff_str and diff_str ~= "" then
                  local dlines = {
                    "--- current (seq #" .. tostring(seq_cur) .. ")",
                    "+++ undo #" .. tostring(seq) .. " (" .. ts_str .. ")",
                  }
                  for _, dl in ipairs(vim.split((diff_str:gsub("\n$", "")), "\n", { plain = true })) do
                    dlines[#dlines + 1] = dl
                  end
                  cached = { lines = dlines, ft = "diff" }
                else
                  meta_lines[#meta_lines + 1] = ""
                  meta_lines[#meta_lines + 1] = "Content identical to current buffer state."
                  cached = { lines = meta_lines, ft = nil }
                end
              else
                meta_lines[#meta_lines + 1] = ""
                meta_lines[#meta_lines + 1] = "(Diff unavailable for this state)"
                cached = { lines = meta_lines, ft = nil }
              end
            else
              meta_lines[#meta_lines + 1] = ""
              meta_lines[#meta_lines + 1] = "(No undo diff available)"
              cached = { lines = meta_lines, ft = nil }
            end
            diff_cache[seq] = cached
          end
          cur.preview_lines = cached.lines
          cur.preview_ft = cached.ft
        end
        orig_render(self)
      end

      session:set_items(items)
    end,
    on_confirm = function(item)
      if not item or not item.data or item.data.seq == nil then
        return
      end
      if not vim.api.nvim_buf_is_valid(orig_buf) then
        return
      end
      local seq = item.data.seq
      local ok, err = pcall(vim.api.nvim_buf_call, orig_buf, function()
        vim.cmd("silent undo " .. tostring(seq))
      end)
      if not ok then
        vim.notify("weld undo: " .. tostring(err), vim.log.levels.ERROR, { title = "weld" })
      end
    end,
  }
end

return M
