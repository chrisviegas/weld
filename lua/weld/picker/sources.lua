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

return M
