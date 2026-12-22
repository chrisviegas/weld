-- LazyVim <leader>u* muscle-memory option and feature toggles.
local M = {}

local zoom_state = {}

local function non_floating_wins(tab)
  local wins = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
    local cfg = vim.api.nvim_win_get_config(win)
    if cfg.relative == "" then
      wins[#wins + 1] = win
    end
  end
  return wins
end

function M.toggle_zoom()
  local tab = vim.api.nvim_get_current_tabpage()
  local saved = zoom_state[tab]
  if saved then
    zoom_state[tab] = nil
    if #non_floating_wins(tab) > 1 and saved.restore_cmd and saved.restore_cmd ~= "" then
      pcall(vim.cmd, saved.restore_cmd)
    end
    vim.notify("Restored Window Layout", vim.log.levels.INFO, { title = "weld" })
    return false
  end

  local wins = non_floating_wins(tab)
  if #wins <= 1 then
    vim.notify("Only one window in tab", vim.log.levels.INFO, { title = "weld" })
    return false
  end

  zoom_state[tab] = {
    restore_cmd = vim.fn.winrestcmd(),
    win = vim.api.nvim_get_current_win(),
  }
  vim.cmd("wincmd _ | wincmd |")
  vim.notify("Zoomed Window", vim.log.levels.INFO, { title = "weld" })
  return true
end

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
      vim.b[buf].weld_ts_disabled = not state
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
      require("weld.theme").apply({ background = state and "dark" or "light" })
    end,
  })

  local function get_indent_mod()
    local ok, mod = pcall(require, "weld.indent")
    return ok and mod or nil
  end

  M.toggle("<leader>ug", {
    name = "Indent Guides",
    desc = "Toggle Indent Guides",
    get = function()
      local indent = get_indent_mod()
      if indent then
        if type(indent.is_enabled) == "function" then
          return indent.is_enabled()
        elseif type(indent.enabled) == "function" then
          return indent.enabled()
        elseif type(indent.enabled) == "boolean" then
          return indent.enabled
        end
      end
      return vim.wo.list
    end,
    set = function(state)
      local indent = get_indent_mod()
      if indent then
        if type(indent.set_enabled) == "function" then
          indent.set_enabled(state)
          return
        elseif type(indent.set) == "function" then
          indent.set(state)
          return
        elseif type(indent.enable) == "function" and type(indent.disable) == "function" then
          if state then
            indent.enable()
          else
            indent.disable()
          end
          return
        elseif type(indent.enable) == "function" then
          indent.enable(state)
          return
        elseif type(indent.toggle) == "function" then
          indent.toggle()
          return
        end
      end
      vim.wo.list = state
    end,
  })

  M.toggle("<leader>uG", {
    name = "Git Signs",
    desc = "Toggle Git Signs",
    get = function()
      return require("weld.git").signs_enabled()
    end,
    set = function(state)
      require("weld.git").toggle_signs(state)
    end,
  })

  vim.keymap.set("n", "<leader>wm", M.toggle_zoom, { desc = "Toggle Window Zoom" })
  vim.keymap.set("n", "<leader>uZ", M.toggle_zoom, { desc = "Toggle Window Zoom" })
  vim.keymap.set("n", "<leader>ui", vim.show_pos, { desc = "Inspect Pos" })

  vim.api.nvim_create_autocmd("TabClosed", {
    group = vim.api.nvim_create_augroup("WeldToggles", { clear = true }),
    callback = function()
      local valid_tabs = {}
      for _, t in ipairs(vim.api.nvim_list_tabpages()) do
        valid_tabs[t] = true
      end
      for t in pairs(zoom_state) do
        if not valid_tabs[t] then
          zoom_state[t] = nil
        end
      end
    end,
  })

  return M
end

return M
