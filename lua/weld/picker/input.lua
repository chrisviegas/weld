-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/core/input.lua
local api = vim.api
local U = require("weld.picker.util")
local H = require("weld.picker.highlight")
local Win = require("weld.picker.win")
local Filter = require("weld.picker.filter")

local M = {}
M.__index = M

local ns = api.nvim_create_namespace("weld.picker.input")

function M.new(picker)
  local self = setmetatable({}, M)
  self.totals = ""
  self.picker = picker
  self.filter = Filter.new(picker)
  self.mode = vim.fn.mode()

  self.win = Win.new(U.merge(picker.opts.win.input, {
    minimal = true,
    height = 1,
    ft = "regex",
    on_buf = function(win)
      -- HACK: this is needed to prevent Neovim from stopping insert mode,
      -- for any other picker input we are leaving.
      local buf = api.nvim_get_current_buf()
      if buf ~= win.buf and vim.bo[buf].filetype == "weld_picker_prompt" then
        vim.bo[buf].buftype = "nofile"
      end
      vim.fn.prompt_setprompt(win.buf, "")
      vim.bo[win.buf].modified = false
      local text = picker.opts.live and self.filter.search or self.filter.pattern
      api.nvim_buf_set_lines(win.buf, 0, -1, false, { text })
      vim.bo[win.buf].modified = false
    end,
    on_win = function()
      self:highlights()
    end,
    bo = {
      filetype = "weld_picker_prompt",
      buftype = "prompt",
    },
    wo = {
      statuscolumn = self:statuscolumn(),
      cursorline = false,
      winhighlight = H.winhl("SnacksPickerInput"),
    },
  }))

  self.win:on("BufEnter", function()
    vim.bo[self.win.buf].buftype = "prompt"
    if vim.fn.mode() == "t" then
      vim.schedule(function()
        vim.cmd("startinsert!")
      end)
    else
      vim.cmd("startinsert!")
    end
  end, { buf = true })

  self.win:on(
    { "TextChangedI", "TextChanged" },
    U.throttle(function()
      if not self.win:valid() then
        return
      end
      vim.bo[self.win.buf].modified = false
      -- only one line
      -- Can happen when someone pastes a multiline string
      if api.nvim_buf_line_count(self.win.buf) > 1 then
        local line = vim.trim(self.win:text():gsub("\n", " "))
        api.nvim_buf_set_lines(self.win.buf, 0, -1, false, { line })
        api.nvim_win_set_cursor(self.win.win, { 1, #line + 1 })
      end
      vim.bo[self.win.buf].modified = false
      local pattern = self:get()
      if self.picker.opts.live then
        self.filter.search = pattern
      else
        self.filter.pattern = pattern
      end
      vim.schedule(function()
        self.picker:find({ refresh = false })
      end)
    end, picker.opts.live and 200 or 30),
    { buf = true }
  )
  return self
end

function M:highlights()
  local m = vim.fn.matchadd
  api.nvim_win_call(self.win.win, function()
    m("@punctuation.delimiter", "\\v(^|\\s|:|\\!)\\zs['^]")
    m("@punctuation.delimiter", "\\v['$]\\ze(\\s|$)")
    m("DiagnosticWarn", "\\v(^|\\s|:)\\zs\\!")
    m("@keyword", "\\v(^|\\s)\\zs\\w+:")
    m("@operator", "\\v\\s\\zs\\|\\ze\\s")
  end)
end

function M:close()
  self.win:destroy()
end

function M:stopinsert()
  -- only stop insert mode if needed
  if not vim.fn.mode():find("^i") then
    return
  end
  local buf = api.nvim_get_current_buf()
  -- if the other buffer is a prompt, then don't stop insert mode
  if buf ~= self.win.buf and vim.bo[buf].buftype == "prompt" then
    return
  end
  vim.cmd("stopinsert")
end

function M:statuscolumn()
  local parts = {}
  local function add(str, hl)
    if str then
      parts[#parts + 1] = ("%%#%s#%s%%*"):format(hl, (str:gsub("%%", "%%%%")))
    end
  end
  local pattern = self.picker.opts.live and self.filter.pattern or self.filter.search
  if pattern ~= "" then
    if #pattern > 20 then
      pattern = U.truncate(pattern, 20)
    end
    add(pattern, "SnacksPickerInputSearch")
  end
  add(self.picker.opts.prompt or " ", "SnacksPickerPrompt")
  return table.concat(parts, " ")
end

function M:update()
  if not self.win:valid() then
    return
  end
  local sc = self:statuscolumn()
  if self.win.opts.wo.statuscolumn ~= sc then
    self.win.opts.wo.statuscolumn = sc
    U.wo(self.win.win, { statuscolumn = sc })
  end
  local line = {}
  if self.picker:is_active() then
    line[#line + 1] = { U.spinner(), "SnacksPickerSpinner" }
    line[#line + 1] = { " " }
  end
  local selected = #self.picker.list.selected
  if selected > 0 then
    line[#line + 1] = { ("(%d)"):format(selected), "SnacksPickerTotals" }
    line[#line + 1] = { " " }
  end
  line[#line + 1] = { ("%d/%d"):format(self.picker.list:count(), self.picker.view:total()), "SnacksPickerTotals" }
  line[#line + 1] = { " " }
  local totals = table.concat(vim.tbl_map(function(v)
    return v[1]
  end, line))
  if self.totals == totals then
    return
  end
  self.totals = totals
  api.nvim_buf_set_extmark(self.win.buf, ns, 0, 0, {
    id = 999,
    virt_text = line,
    virt_text_pos = "right_align",
  })
end

function M:get()
  return self.win:line()
end

function M:set(pattern, search)
  self.filter.pattern = pattern or self.filter.pattern
  self.filter.search = search or self.filter.search
  api.nvim_buf_set_lines(self.win.buf, 0, -1, false, {
    self.picker.opts.live and self.filter.search or self.filter.pattern,
  })
  vim.bo[self.win.buf].modified = false
  api.nvim_win_set_cursor(self.win.win, { 1, #self:get() + 1 })
  self.totals = ""
  self.win.opts.wo.statuscolumn = ""
  self:update()
  self.picker:update_titles()
end

return M
