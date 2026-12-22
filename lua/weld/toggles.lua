-- LazyVim <leader>u* toggles, with Snacks.toggle semantics.
local M = {}

M.toggles = {}

local Toggle = {}
Toggle.__index = Toggle

function Toggle:toggle()
  local state = not self.get()
  self.set(state)
  vim.notify(
    (state and "Enabled " or "Disabled ") .. self.name,
    state and vim.log.levels.INFO or vim.log.levels.WARN,
    { title = self.name }
  )
end

function Toggle:map(lhs)
  vim.keymap.set("n", lhs, function()
    self:toggle()
  end, { desc = "Toggle " .. self.name })
  M.by_lhs[lhs] = self
  return self
end

-- lhs -> toggle, so which-key can show the live state ("Enable X" / "Disable X").
M.by_lhs = {}

function M.new(opts)
  local self = setmetatable(opts, Toggle)
  self.id = opts.id or opts.name:lower():gsub("%W+", "_"):gsub("_+$", "")
  M.toggles[self.id] = self
  return self
end

local function option(name, opts)
  local on = opts.on == nil and true or opts.on
  local off = opts.off ~= nil and opts.off or false
  return M.new({
    name = opts.name,
    get = function()
      return vim.api.nvim_get_option_value(name, { scope = "local" }) == on
    end,
    set = function(state)
      vim.api.nvim_set_option_value(name, state and on or off, { scope = "local" })
    end,
  })
end

local function module(name, id, mod)
  return M.new({
    id = id,
    name = name,
    get = function()
      return require(mod).is_enabled()
    end,
    set = function(state)
      require(mod).set_enabled(state)
    end,
  })
end

function M.setup()
  M.new({
    id = "auto_format_global",
    name = "Auto Format (Global)",
    get = function()
      return vim.g.autoformat ~= false
    end,
    set = function(state)
      vim.g.autoformat = state
      vim.b.autoformat = nil
    end,
  }):map("<leader>uf")

  M.new({
    id = "auto_format_buffer",
    name = "Auto Format (Buffer)",
    get = function()
      if vim.b.autoformat ~= nil then
        return vim.b.autoformat
      end
      return vim.g.autoformat ~= false
    end,
    set = function(state)
      vim.b.autoformat = state
    end,
  }):map("<leader>uF")

  option("spell", { name = "Spelling" }):map("<leader>us")
  option("wrap", { name = "Wrap" }):map("<leader>uw")
  option("relativenumber", { name = "Relative Number" }):map("<leader>uL")
  option("conceallevel", { off = 0, on = vim.o.conceallevel > 0 and vim.o.conceallevel or 2, name = "Conceal Level" })
    :map("<leader>uc")
  option("showtabline", { off = 0, on = vim.o.showtabline > 0 and vim.o.showtabline or 2, name = "Tabline" })
    :map("<leader>uA")

  M.new({
    name = "Diagnostics",
    get = function()
      return vim.diagnostic.is_enabled()
    end,
    set = function(state)
      vim.diagnostic.enable(state)
    end,
  }):map("<leader>ud")

  local number, relativenumber = true, true
  M.new({
    id = "line_number",
    name = "Line Numbers",
    get = function()
      return vim.wo.number or vim.wo.relativenumber
    end,
    set = function(state)
      if state then
        vim.opt_local.number, vim.opt_local.relativenumber = number, relativenumber
      else
        number, relativenumber = vim.wo.number, vim.wo.relativenumber
        vim.opt_local.number, vim.opt_local.relativenumber = false, false
      end
    end,
  }):map("<leader>ul")

  M.new({
    id = "treesitter",
    name = "Treesitter Highlight",
    get = function()
      return vim.treesitter.highlighter.active[vim.api.nvim_get_current_buf()] ~= nil
    end,
    set = function(state)
      vim.b.weld_ts_disabled = not state
      pcall(vim.treesitter[state and "start" or "stop"])
    end,
  }):map("<leader>uT")

  M.new({
    id = "background",
    name = "Dark Background",
    get = function()
      return vim.o.background == "dark"
    end,
    set = function(state)
      require("weld.theme").apply({ background = state and "dark" or "light" })
    end,
  }):map("<leader>ub")

  M.new({
    name = "Inlay Hints",
    get = function()
      return vim.lsp.inlay_hint.is_enabled({ bufnr = 0 })
    end,
    set = function(state)
      vim.lsp.inlay_hint.enable(state, { bufnr = 0 })
    end,
  }):map("<leader>uh")

  M.new({
    id = "git_signs",
    name = "Git Signs",
    get = function()
      return require("weld.git").signs_enabled()
    end,
    set = function(state)
      require("weld.git").toggle_signs(state)
    end,
  }):map("<leader>uG")

  M.new({
    id = "animate",
    name = "Animations",
    get = function()
      return vim.g.snacks_animate ~= false
    end,
    set = function(state)
      vim.g.snacks_animate = state
    end,
  }):map("<leader>ua")

  module("Indent Guides", "indent", "weld.indent"):map("<leader>ug")
  module("Dimming", "dim", "weld.dim"):map("<leader>uD")
  module("Smooth Scroll", "scroll", "weld.scroll"):map("<leader>uS")
  module("Profiler", "profiler", "weld.profiler"):map("<leader>dpp")

  M.new({
    id = "profiler_highlights",
    name = "Profiler Highlights",
    get = function()
      return require("weld.profiler").highlights_enabled()
    end,
    set = function(state)
      require("weld.profiler").set_highlights(state)
    end,
  }):map("<leader>dph")

  local function zen(id, name, open)
    return M.new({
      id = id,
      name = name,
      get = function()
        return require("weld.zen").is_open()
      end,
      set = function(state)
        require("weld.zen")[state and open or "close"]()
      end,
    })
  end
  zen("zoom", "Zoom Mode", "zoom"):map("<leader>wm"):map("<leader>uZ")
  zen("zen", "Zen Mode", "zen"):map("<leader>uz")

  vim.keymap.set("n", "<leader>dps", function()
    require("weld.profiler").scratch()
  end, { desc = "Profiler Scratch Buffer" })
end

return M
