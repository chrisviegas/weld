-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/core/preview.lua
local api = vim.api
local R = require("weld.round")
local U = require("weld.picker.util")
local H = require("weld.picker.highlight")
local Win = require("weld.picker.win")

local M = {}
M.__index = M

local ns = api.nvim_create_namespace("weld.picker.preview")
local ns_loc = api.nvim_create_namespace("weld.picker.preview.loc")

-- HACK: work-around for buffer-local window options mess. From the docs:
-- > When editing a buffer that has been edited before, the options from the window
-- > that was last closed are used again.  If this buffer has been edited in this
-- > window, the values from back then are used.  Otherwise the values from the
-- > last closed window where the buffer was edited last are used.
api.nvim_create_autocmd("BufWinEnter", {
  group = api.nvim_create_augroup("weld.picker.preview.wo", { clear = true }),
  callback = function(ev)
    local buf = ev.buf
    if not vim.b[buf].weld_previewed then
      return
    end
    local win = api.nvim_get_current_win()
    if buf ~= api.nvim_win_get_buf(win) or vim.w[win].weld_picker_preview or U.is_float(win) then
      return
    end
    vim.b[buf].weld_previewed = nil
    local reset = { "winhighlight", "cursorline", "number", "relativenumber", "signcolumn", "statuscolumn" }
    for _, k in ipairs(reset) do
      api.nvim_set_option_value(k, nil, { win = win, scope = "local" })
    end
  end,
})

function M.new(picker)
  local opts = picker.opts
  local self = setmetatable({}, M)
  self.opts = opts.previewers
  self.picker = picker
  local win_opts = U.merge(
    {
      wo = {
        cursorline = false,
        colorcolumn = "",
        number = opts.win.preview.minimal ~= true,
        relativenumber = false,
        list = false,
      },
    },
    opts.win.preview,
    {
      width = 0,
      height = 0,
      on_win = function()
        self.item = nil
        self:reset()
        self:minimal() -- no number beside nothing
      end,
      scratch_ft = "weld_picker_preview",
      w = {
        weld_picker_preview = true,
      },
    }
  )
  self.win = Win.new(win_opts)
  self:update(picker)
  self.state = {}

  self.win:on("WinClosed", function()
    self:clear(self.win.buf)
    vim.schedule(function()
      local ei = vim.o.eventignore
      vim.o.eventignore = "all"
      for _, buf in ipairs(api.nvim_list_bufs()) do
        if
          api.nvim_buf_is_loaded(buf)
          and vim.b[buf].weld_picker_loaded
          and not vim.bo[buf].buflisted
          and #vim.fn.win_findbuf(buf) == 0
        then
          api.nvim_buf_delete(buf, { force = true })
        end
      end
      vim.o.eventignore = ei
    end)
  end, { win = true })

  self.preview = picker.previewer
  return self
end

function M:close()
  self.win:destroy()
  self.item = nil
end

-- The preview lives in the layout, or on top of the main window.
function M:update(picker)
  local main = picker.resolved_layout.preview == "main" and picker.main or nil
  self.main = main
  for name, value in pairs({ signcolumn = "no", statuscolumn = "%{%&nu ? '%=%l  ' : ''%}", fillchars = "eob: " }) do
    self.win.opts.wo[name] = main and vim.wo[main][name] or value
  end
  if main then
    -- zindex below the default (50) so input/help windows stay on top
    self.win.opts = U.merge(self.win.opts, { relative = "win", win = main, zindex = 40 })
    self.win.opts.wo.winhighlight = (vim.wo[main].winhighlight .. ",Normal:Normal,CursorLine:Visual"):gsub("^,", "")
  else
    self.win.opts.relative, self.win.opts.win, self.win.layout = nil, nil, nil
    self.win.opts.wo.winhighlight = ""
  end
end

local spaces = {} -- namespace of the calm colors by the group behind the preview

api.nvim_create_autocmd("User", {
  group = api.nvim_create_augroup("weld.picker.preview.colors", { clear = true }),
  pattern = "WeldRound", -- also after another colorscheme
  callback = function()
    spaces = {}
  end,
})

-- Every text color a bit closer to the background. Groups that link need nothing: they end in one of these.
local function calm(tone)
  if spaces[tone] then
    return spaces[tone]
  end
  local space = api.nvim_create_namespace("weld.picker.preview.calm." .. tone)
  local c = R.colors()
  local bg = tone == "WeldPanel" and c.panel or c.bg
  local text = { fg = R.mix(c.text, bg, 0.25), bg = api.nvim_get_hl(0, { name = tone, link = false }).bg }
  for name, hl in pairs(api.nvim_get_hl(0, {})) do
    if hl.fg and not hl.bg then
      hl.fg, hl.default = R.mix(hl.fg, bg, 0.25), nil
      api.nvim_set_hl(space, name, hl)
    elseif hl.bg and name:find("Diff") then -- code has to stay readable on the changed lines
      hl.default = nil
      while R.contrast(hl.bg, bg) > 1.4 do
        hl.bg = R.mix(hl.bg, bg, 0.2)
      end
      api.nvim_set_hl(space, name, hl)
    end
  end
  for name, hl in pairs({
    Normal = text,
    NormalFloat = text,
    LineNr = { fg = c.faint },
    CursorLineNr = { fg = c.accent },
    CursorLine = { bg = tone == "Normal" and c.panel or c.bg },
    WeldPill = { bg = c.pill },
  }) do
    api.nvim_set_hl(space, name, hl)
  end
  spaces[tone] = space
  return space
end

function M:style()
  if self.win:valid() and not self.main then
    vim.w[self.win.win].weld_indent = false -- no guides: nothing is edited here
    api.nvim_win_set_hl_ns(self.win.win, calm(self.picker.layout:tone("preview")))
  end
end

-- refresh the preview after layout change
function M:refresh(picker)
  self:style()
  self.item = nil
  self:reset()
  self:minimal()
  if self.main then
    self.win:update()
  end
  vim.schedule(function()
    picker:show_preview()
  end)
end

function M:show(picker, opts)
  if not self.win:valid() then
    return
  end
  opts = opts or {}
  self.split_layout = not picker.layout.root:is_floating()
  local item, prev = picker:current({ resolve = false }), self.item
  if not opts.force and self.item == item and self.pos == (item and item.pos or nil) then
    return
  end
  U.resolve(item)
  self.item = item
  self.filter = picker:filter()
  self.pos = item and item.pos or nil
  if item then
    local buf = self.win.buf
    local ok, err = pcall(
      self.preview,
      setmetatable({
        preview = self,
        item = item,
        prev = prev,
        picker = picker,
      }, {
        __index = function(_, k)
          if k == "buf" then
            return self.win.buf
          elseif k == "win" then
            return self.win.win
          end
        end,
      })
    )
    if not ok then
      self:notify(err, "error")
    end
    if self.win.buf ~= buf then
      self:clear(buf)
    end
  else
    self:reset()
    self:minimal()
  end
end

function M:wo(wo)
  if self.win:win_valid() then
    U.wo(self.win.win, wo)
  end
end

function M:clear(buf)
  if not (buf and api.nvim_buf_is_valid(buf)) then
    return
  end
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  api.nvim_buf_clear_namespace(buf, ns_loc, 0, -1)
end

function M:set_buf(buf)
  vim.b[buf].weld_previewed = true
  self.win:set_buf(buf)
  if self.item and self.item.wo and self.win:win_valid() then
    U.wo(self.win.win, self.item.wo)
  end
end

function M:reset()
  if not self.win:valid() then
    return
  end
  if self.win.scratch_buf and api.nvim_buf_is_valid(self.win.scratch_buf) then
    self.win:set_buf(self.win.scratch_buf)
  else
    self.win:scratch()
  end
  api.nvim_buf_clear_namespace(self.win.buf, -1, 0, -1)
  vim.treesitter.stop(self.win.buf)
  vim.bo[self.win.buf].modifiable = true
  self:set_lines({})
  self:clear(self.win.buf)
  local ei = vim.o.eventignore
  vim.o.eventignore = "all"
  vim.bo[self.win.buf].filetype = "weld_picker_preview"
  vim.bo[self.win.buf].syntax = ""
  vim.bo[self.win.buf].buftype = "nofile"
  self:wo({ cursorline = false })
  self:wo(self.win.opts.wo)
  vim.o.eventignore = ei
end

function M:minimal()
  self:wo({ number = false, relativenumber = false, signcolumn = "no" })
end

-- create a new scratch buffer
function M:scratch()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  local ei = vim.o.eventignore
  vim.o.eventignore = "all"
  vim.bo[buf].filetype = "weld_picker_preview"
  vim.o.eventignore = ei
  self.win:set_buf(buf)
  self.win:map()
  self:minimal()
  return buf
end

-- highlight the buffer
function M:highlight(opts)
  opts = opts or {}
  local ft = opts.ft
  if not ft and opts.buf then
    local modeline = U.modeline(opts.buf)
    ft = modeline and modeline.ft
  end
  if not ft and (opts.file or opts.buf) then
    ft = vim.filetype.match({
      buf = opts.buf or self.win.buf,
      filename = opts.file,
    })
  end
  local lang = U.get_lang(opts.lang or ft)
  if lang == "markdown" then
    return self:markdown()
  end
  if not (lang and pcall(vim.treesitter.start, self.win.buf, lang)) and ft then
    vim.bo[self.win.buf].syntax = ft
  end
end

function M:ns()
  return ns
end

-- show the item location
function M:loc()
  api.nvim_buf_clear_namespace(self.win.buf, ns_loc, 0, -1)
  if not self.item then
    return
  end

  local line_count = api.nvim_buf_line_count(self.win.buf)
  U.resolve_loc(self.item, self.win.buf)

  local function show(pos)
    local center = true
    if self.split_layout and self.main and self.item and self.item.buf then
      local main_buf = api.nvim_win_get_buf(self.main)
      if main_buf == self.item.buf then
        center = false
        local view = api.nvim_win_call(self.main, vim.fn.winsaveview)
        api.nvim_win_call(self.win.win, function()
          vim.fn.winrestview(view)
        end)
      end
    end
    api.nvim_win_set_cursor(self.win.win, pos)
    api.nvim_win_call(self.win.win, function()
      if center then
        vim.cmd("norm! zzze")
      end
      self:wo({ cursorline = true })
    end)
  end

  if self.item.pos and self.item.pos[1] > 0 and self.item.pos[1] <= line_count then
    show(self.item.pos)
    if self.item.positions then
      for _, extmark in ipairs(H.matches({}, self.item.positions)) do
        local col, row = extmark.col, self.item.pos[1]
        extmark.col = nil
        extmark.row = nil
        extmark.field = nil
        extmark.hl_group = "WeldPill"
        pcall(api.nvim_buf_set_extmark, self.win.buf, ns_loc, row - 1, col, extmark)
      end
    elseif self.item.end_pos then
      api.nvim_buf_set_extmark(self.win.buf, ns_loc, self.item.pos[1] - 1, self.item.pos[2], {
        end_row = self.item.end_pos[1] - 1,
        end_col = self.item.end_pos[2],
        hl_group = "WeldPill",
      })
    elseif self.filter and vim.trim(self.filter.search) ~= "" then
      local ok, re = pcall(vim.regex, vim.trim(self.filter.search))
      if ok and re then
        local start = self.item.pos[2]
        local from, to
        pcall(function()
          from, to = re:match_line(self.win.buf, self.item.pos[1] - 1, start)
        end)
        if from and to then
          show({ self.item.pos[1], start + to }) -- make sure the to column is visible
          api.nvim_buf_set_extmark(self.win.buf, ns_loc, self.item.pos[1] - 1, start + from, {
            end_col = start + to,
            hl_group = "WeldPill",
          })
        end
      end
    end
  elseif self.item.search then
    api.nvim_win_call(self.win.win, function()
      if pcall(vim.cmd, ":0;" .. self.item.search) then
        vim.fn.histdel("search", -1) -- remove from search history
        vim.cmd("norm! zzze")
        self:wo({ cursorline = true })
      end
    end)
  else -- no position info, go to top
    api.nvim_win_set_cursor(self.win.win, { 1, 0 })
  end
end

function M:set_lines(lines, offset)
  lines = vim.split(table.concat(lines, "\n"), "\n", { plain = true })
  vim.bo[self.win.buf].modifiable = true
  api.nvim_buf_set_lines(self.win.buf, offset or 0, -1, false, lines)
  vim.bo[self.win.buf].modifiable = false
end

-- Tree-sitter plus full-width headings and rules.
function M:markdown()
  local buf = self.win.buf
  if not pcall(vim.treesitter.start, buf, "markdown") then
    vim.bo[buf].syntax = "markdown"
  end
  for l, line in ipairs(api.nvim_buf_get_lines(buf, 0, -1, false)) do
    local level = line:match("^(#+) ")
    if level then
      api.nvim_buf_set_extmark(buf, ns, l - 1, 0, { line_hl_group = "@markup.heading." .. #level .. ".markdown" })
    elseif line:find("^%-%-%-+%s*$") then
      api.nvim_buf_set_extmark(buf, ns, l - 1, 0, {
        virt_text_win_col = 0,
        virt_text = { { ("─"):rep(vim.o.columns), "SnacksPickerRule" } },
      })
    end
  end
end

function M:notify(msg, level, opts)
  if not self.win:buf_valid() then
    return
  end
  self:reset()
  level = level or "info"
  local lines = vim.split(level .. ": " .. msg, "\n", { plain = true })
  local msg_len = #lines
  if not (opts and opts.item == false) then
    lines[#lines + 1] = ""
    vim.list_extend(lines, vim.split(vim.inspect(self.item), "\n", { plain = true }))
  end
  self:set_lines(lines)
  api.nvim_buf_set_extmark(self.win.buf, ns, 0, 0, {
    hl_group = "Diagnostic" .. level:sub(1, 1):upper() .. level:sub(2),
    end_row = msg_len,
  })
  self:highlight({ lang = "lua" })
end

return M
