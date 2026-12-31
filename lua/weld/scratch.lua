-- Persistent scratch buffers and "Run Lua". Derived from snacks.nvim scratch/debug (Apache-2.0, Folke Lemaitre).
-- Uses the same files as Snacks, so existing scratch buffers keep working.
local M = {}
local api = vim.api

local root = vim.fn.stdpath("data") .. "/scratch"

-- Run the buffer (or visual selection) as Lua: print() shows inline, errors become diagnostics.
function M.run_lua(buf, name)
  buf = buf or api.nvim_get_current_buf()
  name = name or vim.fn.fnamemodify(api.nvim_buf_get_name(buf), ":t")
  local ns = api.nvim_create_namespace("weld_run_lua")

  local lines
  local mode = vim.fn.mode()
  if mode:find("^[vV\22]") then
    local from, to = vim.fn.getpos("v"), vim.fn.getpos(".")
    lines = vim.fn.getregion(from, to, { type = mode })
    -- Blank lines on top keep reported line numbers right.
    for _ = 1, math.min(from[2], to[2]) - 1 do
      table.insert(lines, 1, "")
    end
  else
    lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  end

  local function reset()
    vim.diagnostic.reset(ns, buf)
    api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  end
  reset()
  api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = api.nvim_create_augroup("weld_run_lua_" .. buf, { clear = true }),
    buffer = buf,
    callback = reset,
  })

  local function current_line(msg)
    local line = msg and tonumber(msg:match("^" .. vim.pesc(name) .. ":(%d+):"))
    if line then
      return line
    end
    for level = 2, 20 do
      local info = debug.getinfo(level, "Sl")
      if info and info.source == "@" .. name then
        return info.currentline
      end
    end
  end

  local function on_error(err)
    err = tostring(err)
    local line = current_line(err)
    if line then
      vim.diagnostic.set(ns, buf, { { lnum = line - 1, col = 0, message = err, severity = vim.diagnostic.severity.ERROR } })
    end
    vim.notify(debug.traceback(err, 2), vim.log.levels.ERROR, { title = "Error in " .. name })
  end

  local function on_print(...)
    local parts = {}
    for i = 1, select("#", ...) do
      local v = select(i, ...)
      parts[i] = type(v) == "string" and v or vim.inspect(v)
    end
    local virt_lines = {}
    for _, line in ipairs(vim.split(table.concat(parts, " "), "\n", { plain = true })) do
      virt_lines[#virt_lines + 1] = { { "  │ ", "LineNr" }, { line, "NonText" } }
    end
    local row = (current_line() or 1) - 1
    vim.schedule(function()
      if api.nvim_buf_is_valid(buf) then
        api.nvim_buf_set_extmark(buf, ns, row, 0, { virt_lines = virt_lines })
      end
    end)
  end

  local chunk, err = load(table.concat(lines, "\n"), "@" .. name)
  if not chunk then
    return on_error(err)
  end
  setfenv(chunk, setmetatable({ print = on_print }, { __index = _G }))
  xpcall(chunk, on_error)
end

local function write_meta(scratch)
  local key = { scratch.name }
  key[#key + 1] = scratch.count and tostring(scratch.count)
  key[#key + 1] = scratch.cwd
  key[#key + 1] = scratch.branch
  vim.fn.mkdir(root, "p")
  local hash = vim.fn.sha256(table.concat(key, "|")):sub(1, 8)
  local file = vim.fs.normalize(("%s/%s.%s"):format(root, hash, scratch.ft))
  vim.fn.writefile({ vim.json.encode(scratch) }, file .. ".meta")
  return file
end

local function read(file)
  local ok, meta = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(file .. ".meta"), "\n"))
  end)
  meta = ok and type(meta) == "table" and meta or { name = "Scratch", ft = vim.filetype.match({ filename = file }) }
  meta.file = file
  return meta
end

-- opts: { file } to reopen one, or { name, ft, template, on_run }.
function M.open(opts)
  opts = opts or {}
  local scratch
  if opts.file then
    scratch = read(opts.file)
  else
    local ft = opts.ft or (vim.bo.buftype == "" and vim.bo.filetype ~= "" and vim.bo.filetype) or "markdown"
    scratch = {
      name = opts.name or "Scratch",
      ft = ft,
      count = vim.v.count1,
      cwd = vim.fs.normalize(assert(vim.uv.cwd())),
    }
    if vim.uv.fs_stat(".git") then
      local branch = vim.trim(vim.fn.system({ "git", "branch", "--show-current" }))
      scratch.branch = vim.v.shell_error == 0 and branch ~= "" and branch or nil
    end
    scratch.file = write_meta(scratch)
  end

  local buf = vim.fn.bufadd(scratch.file)
  local open_win = vim.fn.bufwinid(buf)
  if open_win ~= -1 then
    return api.nvim_win_close(open_win, false)
  end
  local is_new = not vim.uv.fs_stat(scratch.file)
  vim.fn.bufload(buf)
  local bo = vim.bo[buf]
  bo.buflisted, bo.bufhidden, bo.swapfile, bo.filetype = false, "hide", false, scratch.ft
  if is_new and opts.template and api.nvim_buf_line_count(buf) == 1 then
    api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(opts.template, "\n"))
  end

  local icon, icon_hl = require("weld.icons").file(scratch.file, scratch.ft)
  local width, height = math.min(100, vim.o.columns - 2), math.min(30, vim.o.lines - 2)
  require("weld.hl").set("Snacks", {
    Footer = "FloatFooter",
    FooterDesc = "DiagnosticInfo",
    FooterKey = "DiagnosticVirtualTextInfo",
    Title = "FloatTitle",
  })
  local footer = { { " ", "SnacksFooter" }, { " q ", "SnacksFooterKey" }, { " close ", "SnacksFooterDesc" }, { " ", "SnacksFooter" } }
  if scratch.ft == "lua" then
    vim.list_extend(footer, { { " <cr> ", "SnacksFooterKey" }, { " run ", "SnacksFooterDesc" }, { " ", "SnacksFooter" } })
  end
  local win = api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height - 2) / 2),
    col = math.floor((vim.o.columns - width - 2) / 2),
    zindex = 20,
    border = "rounded",
    title = {
      { " " .. icon .. "  ", icon_hl },
      { scratch.name .. ((scratch.count or 1) > 1 and " " .. scratch.count or "") .. " ", "SnacksTitle" },
    },
    title_pos = "center",
    footer = footer,
    footer_pos = "center",
  })
  vim.wo[win].winhighlight = "NormalFloat:Normal"

  vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, desc = "Close Scratch" })
  if scratch.ft == "lua" then
    vim.keymap.set({ "n", "x" }, "<cr>", function()
      (opts.on_run or M.run_lua)(buf, "scratch.lua")
    end, { buffer = buf, desc = "Source buffer" })
  end
  api.nvim_create_autocmd("BufHidden", {
    group = api.nvim_create_augroup("weld_scratch_" .. buf, { clear = true }),
    buffer = buf,
    callback = function()
      api.nvim_buf_call(buf, function()
        vim.cmd("silent! write")
      end)
      vim.bo[buf].buflisted = false
    end,
  })
end

function M.list()
  local ret = {}
  for name, kind in vim.fs.dir(root) do
    local file = root .. "/" .. name:gsub("%.meta$", "")
    local stat = kind == "file" and name:match("%.meta$") and vim.uv.fs_stat(file)
    if stat then
      local scratch = read(file)
      scratch.mtime = stat.mtime.sec
      ret[#ret + 1] = scratch
    end
  end
  table.sort(ret, function(a, b)
    return a.mtime > b.mtime
  end)
  return ret
end

function M.select()
  local function items()
    return vim.tbl_map(function(s)
      local icon, hl = require("weld.icons").file(s.file, s.ft)
      local cwd = vim.fn.fnamemodify(s.cwd or "", ":~")
      return {
        text = table.concat({ s.name, s.branch or "", s.ft, cwd }, " "),
        display = ("%s  %-20s %-20s %s"):format(icon, s.name, s.branch and "branch:" .. s.branch or "", cwd),
        highlights = { { 0, #icon, hl } },
        path = s.file,
      }
    end, M.list())
  end
  require("weld.picker.ui").open({
    title = "Scratch",
    mode = "static",
    on_open = function(session)
      session:set_items(items())
    end,
    on_confirm = function(item)
      if item then
        M.open({ file = item.path })
      end
    end,
    actions = {
      ["<C-x>"] = { fn = function(session, item)
        if item then
          os.remove(item.path)
          os.remove(item.path .. ".meta")
          session:set_items(items())
        end
      end },
      ["<C-n>"] = { fn = function(session)
        session:close()
        M.open()
      end },
    },
  }, { name = "scratch" })
end

function M.setup()
  local map = vim.keymap.set
  map("n", "<leader>.", function() M.open() end, { desc = "Toggle Scratch Buffer" })
  map("n", "<leader>S", M.select, { desc = "Select Scratch Buffer" })
  api.nvim_create_autocmd("FileType", {
    group = api.nvim_create_augroup("weld_run_lua_keys", { clear = true }),
    pattern = "lua",
    callback = function(ev)
      map({ "n", "x" }, "<localleader>r", function() M.run_lua() end, { buffer = ev.buf, desc = "Run Lua" })
    end,
  })
end

return M
