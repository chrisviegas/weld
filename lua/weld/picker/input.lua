-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/core/input.lua
local api = vim.api
local U = require("weld.picker.util")
local Win = require("weld.picker.win")
local Filter = require("weld.picker.filter")

local M = {}
M.__index = M

local ns = api.nvim_create_namespace("weld.picker.input")

function M.new(picker)
  local self = setmetatable({}, M)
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
      winhighlight = "NormalFloat:Normal",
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

  self.win:on({ "TextChangedI", "TextChanged" }, function()
    self:update()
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

-- The dot, which turns while a search is running, and the other half of the filter: the text of a live search, or the
-- pattern its results are filtered with.
function M:statuscolumn()
  local other = self.picker.opts.live and self.filter.pattern or self.filter.search
  other = other ~= "" and self.picker.opts.show_search ~= false and U.truncate(other, 20):gsub("%%", "%%%%") .. "  " or ""
  return ("%%#WeldAccent#%s%%* %%#WeldMuted#%s%%*"):format(self.picker.waiting and U.spinner() or "●", other)
end

-- Follow the tone behind the prompt.
function M:style()
  self.win.opts.wo.winhighlight = "NormalFloat:" .. self.picker.layout:tone("input")
  if self.win:valid() then
    U.wo(self.win.win, { winhighlight = self.win.opts.wo.winhighlight })
  end
end

-- What to say at the right, most important last: what differs from a plain search, the selection, how many were found.
function M:status()
  local picker, ret = self.picker, {}
  local source = require("weld.picker.sources")[picker.opts.source] or {}
  if picker.opts.live and not source.live then
    ret[#ret + 1] = "live"
  end
  for _, toggle in ipairs(require("weld.picker.config").toggles) do
    if picker.opts[toggle.name] == toggle.value and source[toggle.name] ~= toggle.value then
      ret[#ret + 1] = toggle.label
    end
  end
  local selected = #picker.list.selected
  if selected > 0 then
    ret[#ret + 1] = selected .. " selected"
  end
  local count, total = picker.list:count(), picker.view:total()
  if count ~= total then
    ret[#ret + 1] = ("%d of %d"):format(count, total)
  elseif total > 0 and not picker.layout.panel then -- a menu is all there to see
    ret[#ret + 1] = tostring(total)
  elseif total == 0 and self:get() ~= "" and not picker:is_active() then
    ret[#ret + 1] = "nothing found"
  end
  return ret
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
  local text = self:get()
  local hint = text == "" and vim.trim(self.picker.title) or ""
  local width = api.nvim_win_get_width(self.win.win)
  local room = width - vim.fn.getwininfo(self.win.win)[1].textoff - api.nvim_strwidth(text .. hint) - 3
  local status = self:status()
  while #status > 0 and api.nvim_strwidth(table.concat(status, "  ")) > room do
    table.remove(status, 1)
  end
  local shown = hint .. "\n" .. table.concat(status, "  ")
  if self.shown == shown then
    return
  end
  self.shown = shown
  api.nvim_buf_clear_namespace(self.win.buf, ns, 0, -1)
  api.nvim_buf_set_extmark(self.win.buf, ns, 0, 0, { virt_text = { { hint, "WeldMuted" } }, virt_text_pos = "overlay" })
  api.nvim_buf_set_extmark(self.win.buf, ns, 0, 0, {
    virt_text = { { table.concat(status, "  "), "WeldMuted" } },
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
  self.shown = nil
  self.win.opts.wo.statuscolumn = ""
  self:update()
end

return M
