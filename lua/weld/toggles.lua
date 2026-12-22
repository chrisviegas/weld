-- LazyVim <leader>u* muscle-memory option and feature toggles.
local M = {}

function M.toggle(lhs, opts)
  assert(type(lhs) == "string" and lhs ~= "", "weld.toggles.toggle requires lhs keymap")
  assert(type(opts) == "table" and opts.name and opts.get and opts.set, "weld.toggles.toggle requires name, get, set")

  local desc = opts.desc or ("Toggle " .. opts.name)

  local function run()
    local next_state = not opts.get()
    opts.set(next_state)
    local actual = opts.get()
    local label = actual and "Enabled" or "Disabled"
    vim.notify(string.format("%s %s", label, opts.name), vim.log.levels.INFO, { title = "weld" })
    return actual
  end

  vim.keymap.set("n", lhs, run, { desc = desc })
  return run
end

function M.setup()
  M.toggle("<leader>uf", {
    name = "Auto Format (Global)",
    get = function()
      return vim.g.autoformat ~= false
    end,
    set = function(state)
      vim.g.autoformat = state
    end,
  })

  M.toggle("<leader>uF", {
    name = "Auto Format (Buffer)",
    get = function()
      if vim.b.autoformat == nil then
        return vim.g.autoformat ~= false
      end
      return vim.b.autoformat
    end,
    set = function(state)
      vim.b.autoformat = state
    end,
  })

  M.toggle("<leader>us", {
    name = "Spelling",
    get = function()
      return vim.wo.spell
    end,
    set = function(state)
      vim.wo.spell = state
    end,
  })

  M.toggle("<leader>uw", {
    name = "Wrap",
    get = function()
      return vim.wo.wrap
    end,
    set = function(state)
      vim.wo.wrap = state
    end,
  })

  M.toggle("<leader>ul", {
    name = "Line Numbers",
    get = function()
      return vim.wo.number
    end,
    set = function(state)
      vim.wo.number = state
    end,
  })

  M.toggle("<leader>uL", {
    name = "Relative Number",
    get = function()
      return vim.wo.relativenumber
    end,
    set = function(state)
      vim.wo.relativenumber = state
    end,
  })

  M.toggle("<leader>ud", {
    name = "Diagnostics",
    get = function()
      return vim.diagnostic.is_enabled()
    end,
    set = function(state)
      vim.diagnostic.enable(state)
    end,
  })

  M.toggle("<leader>uc", {
    name = "Conceal",
    get = function()
      return vim.wo.conceallevel > 0
    end,
    set = function(state)
      vim.wo.conceallevel = state and 2 or 0
    end,
  })

  M.toggle("<leader>uh", {
    name = "Inlay Hints",
    get = function()
      return vim.lsp.inlay_hint.is_enabled()
    end,
    set = function(state)
      vim.lsp.inlay_hint.enable(state)
    end,
  })

  M.toggle("<leader>uT", {
    name = "Treesitter Highlight",
    get = function()
      local buf = vim.api.nvim_get_current_buf()
      return vim.treesitter.highlighter.active[buf] ~= nil
    end,
    set = function(state)
      local buf = vim.api.nvim_get_current_buf()
      if state then
        pcall(vim.treesitter.start, buf)
      else
        pcall(vim.treesitter.stop, buf)
      end
    end,
  })

  M.toggle("<leader>ub", {
    name = "Dark Background",
    desc = "Toggle Dark/Light Background",
    get = function()
      return vim.o.background == "dark"
    end,
    set = function(state)
      vim.o.background = state and "dark" or "light"
      local ok, autocmds = pcall(require, "weld.config.autocmds")
      if ok and type(autocmds.apply_visual_overrides) == "function" then
        autocmds.apply_visual_overrides()
      end
    end,
  })

  M.toggle("<leader>ug", {
    name = "Indentation Guides / List Chars",
    get = function()
      return vim.wo.list
    end,
    set = function(state)
      vim.wo.list = state
    end,
  })

  return M
end

return M
