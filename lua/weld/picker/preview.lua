-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/preview.lua
local api = vim.api
local U = require("weld.picker.util")
local H = require("weld.picker.highlight")
local F = require("weld.picker.format")

local M = {}

local uv = vim.uv
local ns = api.nvim_create_namespace("weld.picker.preview")

function M.directory(ctx)
  ctx.preview:reset()
  ctx.preview:minimal()
  local path = U.path(ctx.item)
  if not path then
    ctx.preview:notify("Item has no `file`", "error")
    return
  end
  local name = vim.fn.fnamemodify(path, ":t")
  ctx.preview:set_title(ctx.item.title or name)
  local ls = {}
  for file, t in vim.fs.dir(path) do
    t = t or U.path_type(path .. "/" .. file)
    ls[#ls + 1] = { file = file, type = t }
  end
  ctx.preview:set_lines(vim.split(string.rep("\n", #ls), "\n"))
  table.sort(ls, function(a, b)
    if a.type ~= b.type then
      return a.type == "directory"
    end
    return a.file < b.file
  end)
  for i, item in ipairs(ls) do
    local is_dir = item.type == "directory"
    local cat = is_dir and "directory" or "file"
    local hl = is_dir and "Directory" or nil
    local icon, icon_hl = U.icon(item.file, cat)
    local line = { { icon .. " ", icon_hl }, { item.file, hl } }
    api.nvim_buf_set_extmark(ctx.buf, ns, i - 1, 0, {
      virt_text = line,
    })
  end
end

local images = {}
for ext in ("png jpg jpeg gif bmp webp tiff heic avif ico mp4 mov avi mkv webm pdf"):gmatch("%S+") do
  images[ext] = true
end

function M.none(ctx)
  ctx.preview:reset()
  ctx.preview:notify("no preview available", "warn")
end

function M.preview(ctx)
  if ctx.item.preview == "file" then
    return M.file(ctx)
  end
  assert(type(ctx.item.preview) == "table", "item.preview must be a table")
  ctx.preview:reset()
  local lines = vim.split(ctx.item.preview.text, "\n")
  ctx.preview:set_lines(lines)
  if ctx.item.preview.ft then
    ctx.preview:highlight({ ft = ctx.item.preview.ft })
  end
  for _, extmark in ipairs(ctx.item.preview.extmarks or {}) do
    local e = vim.deepcopy(extmark)
    e.col, e.row = nil, nil
    api.nvim_buf_set_extmark(ctx.buf, ns, (extmark.row or 1) - 1, extmark.col, e)
  end
  if ctx.item.preview.loc ~= false then
    ctx.preview:loc()
  end
end

function M.file(ctx)
  if ctx.item.buf and not ctx.item.file and not api.nvim_buf_is_valid(ctx.item.buf) then
    ctx.preview:notify("Buffer no longer exists", "error")
    return
  end
  if ctx.item.buf and not api.nvim_buf_is_valid(ctx.item.buf) and (ctx.item.file or ""):sub(1, 1) == "[" then
    ctx.preview:notify("Buffer no longer exists", "error")
    return
  end

  local title = ctx.item.preview_title or ctx.item.title

  -- used by some LSP servers that load buffers with custom URIs
  if ctx.item.buf and vim.uri_from_bufnr(ctx.item.buf):sub(1, 4) ~= "file" then
    if not api.nvim_buf_is_loaded(ctx.item.buf) then
      vim.b[ctx.item.buf].weld_picker_loaded = true
      vim.fn.bufload(ctx.item.buf)
    end
  elseif ctx.item.file and ctx.item.file:find("^%w+://") then
    ctx.item.buf = vim.fn.bufadd(ctx.item.file)
    vim.b[ctx.item.buf].weld_picker_loaded = true
    vim.fn.bufload(ctx.item.buf)
  end

  if ctx.item.buf and api.nvim_buf_is_loaded(ctx.item.buf) then
    if not title then
      local name = api.nvim_buf_get_name(ctx.item.buf)
      title = uv.fs_stat(name) and vim.fn.fnamemodify(name, ":t") or name
    end
    ctx.preview:set_title(title)
    ctx.preview:set_buf(ctx.item.buf)
  else
    local path = U.path(ctx.item)
    if not path then
      ctx.preview:notify("Item has no `file`", "error")
      return
    end

    -- shortcut: images only get a notice, render them when weld draws images in the terminal
    if images[(path:match("%.(%w+)$") or ""):lower()] then
      ctx.preview:reset()
      ctx.preview:set_title(title or vim.fn.fnamemodify(path, ":t"))
      return ctx.preview:notify("image file", "warn", { item = false })
    end

    -- re-use existing preview when path is the same
    if path ~= U.path(ctx.prev) then
      ctx.preview:reset()
      vim.bo[ctx.buf].buftype = ""

      title = title or vim.fn.fnamemodify(path, ":t")
      ctx.preview:set_title(title)

      local stat = uv.fs_stat(path)
      if not stat then
        ctx.preview:notify("file not found: " .. path, "error")
        return false
      end
      if stat.type == "directory" then
        return M.directory(ctx)
      end
      if stat.size > ctx.picker.opts.previewers.file.max_size then
        ctx.preview:notify("large file > 1MB", "warn")
        return false
      end
      if stat.size == 0 then
        ctx.preview:notify("empty file", "warn")
        return false
      end

      local file = assert(io.open(path, "r"))

      local is_binary = false
      local ft = ctx.picker.opts.previewers.file.ft or vim.filetype.match({ filename = path })
      if ft == "bigfile" then
        ft = nil
      end
      local lines = {}
      for line in file:lines() do
        if #line > ctx.picker.opts.previewers.file.max_line_length then
          line = line:sub(1, ctx.picker.opts.previewers.file.max_line_length) .. "..."
        end
        -- Check for binary data in the current line
        if line:find("[%z\1-\8\11\12\14-\31]") then
          is_binary = true
          if not ft then
            ctx.preview:notify("binary file", "warn")
            return
          end
        end
        table.insert(lines, line)
      end

      file:close()

      if is_binary then
        ctx.preview:wo({ number = false, relativenumber = false, cursorline = false, signcolumn = "no" })
      end
      ctx.preview:set_lines(lines)
      ctx.preview:highlight({ file = path, ft = ctx.picker.opts.previewers.file.ft, buf = ctx.buf })
    end
  end
  ctx.preview:loc()
end

local function show_diff(diff, ctx, buf)
  if not buf then
    buf = ctx.preview:scratch()
  end
  require("weld.picker.diff").render(buf, ns, diff, { annotations = ctx.item.annotations })
  U.wo(ctx.win, ctx.picker.opts.previewers.diff.wo)
end

-- Run a command and hand its output lines to `cb(lines, buf)` while its preview is still shown.
local function run(cmd, ctx, opts, cb)
  local buf = ctx.preview:scratch()
  local proc = vim.system(
    cmd,
    { cwd = ctx.item.cwd or ctx.picker:cwd(), env = opts.env },
    vim.schedule_wrap(function(res)
      if not api.nvim_buf_is_valid(buf) or ctx.buf ~= buf then
        return
      end
      if res.code ~= 0 then
        return ctx.preview:notify(("`%s` failed\n%s"):format(table.concat(cmd, " "), vim.trim(res.stderr or "")), "error")
      end
      local out = res.stdout:gsub("\r\n", "\n"):gsub("\n$", "")
      cb(vim.split(out, "\n", { plain = true }), buf)
    end)
  )
  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      proc:kill("sigterm")
    end,
  })
end

local function git(ctx, ...)
  run({ "git", "-c", "core.quotepath=false", "--no-pager", ... }, ctx, {}, function(lines, buf)
    show_diff(lines, ctx, buf)
  end)
end

function M.git_show(ctx)
  local cmd = { "show", ctx.item.commit }
  if ctx.item.files and #ctx.item.files > 0 then
    cmd[#cmd + 1] = "--"
    vim.list_extend(cmd, ctx.item.files)
  end
  git(ctx, unpack(cmd))
end

function M.diff(ctx)
  show_diff(ctx.item.diff, ctx)
end

function M.git_stash(ctx)
  git(ctx, "stash", "show", "--patch", ctx.item.stash)
end

function M.git_status(ctx)
  local ss = ctx.item.status
  if ss:find("^[A?]") then
    return M.file(ctx)
  end
  local cmd = { "diff" }
  if ss:find("[UAD][UAD]") then
    cmd[2] = "--cc" -- combined diff for conflicts
  elseif ss:sub(1, 1) ~= " " then
    cmd[2] = "--cached" -- staged changes
  end
  vim.list_extend(cmd, { "--", ctx.item.file })
  git(ctx, unpack(cmd))
end

function M.colorscheme(ctx)
  if not ctx.preview.state.colorscheme then
    ctx.preview.state.colorscheme = vim.g.colors_name or "default"
    ctx.preview.state.background = vim.o.background
    ctx.preview.win:on("WinClosed", function()
      vim.schedule(function()
        if not ctx.preview.state.colorscheme then
          return
        end
        vim.cmd("colorscheme " .. ctx.preview.state.colorscheme)
        vim.o.background = ctx.preview.state.background
      end)
    end, { win = true })
  end
  vim.schedule(function()
    vim.cmd("colorscheme " .. ctx.item.text)
  end)
  M.file(ctx)
end

function M.man(ctx)
  run({ "man", ctx.item.section, ctx.item.page }, ctx, {
    env = {
      MANPAGER = vim.fn.executable("col") == 1 and "col -bx" or "cat",
      PAGER = "cat",
      MANWIDTH = tostring(ctx.preview.win:dim().width),
      MANPATH = vim.env.MANPATH,
    },
  }, function(lines, buf)
    ctx.preview:set_lines(lines)
    vim.bo[buf].syntax = "man"
  end)
end

return M
