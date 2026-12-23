-- Faithful parity with LazyVim's native options + user's personal overrides.
local M = {}

local function proc_lines(pid, file)
  local ok, lines = pcall(vim.fn.readfile, "/proc/" .. pid .. "/" .. file)
  return ok and lines or {}
end

local function ancestor_named(name)
  local pid = vim.fn.getpid()
  for _ = 1, 16 do
    local ppid
    for _, line in ipairs(proc_lines(pid, "status")) do
      ppid = line:match("^PPid:%s+(%d+)")
      if ppid then
        ppid = tonumber(ppid)
        break
      end
    end
    if not ppid or ppid <= 1 then
      return false
    end
    local comm = proc_lines(ppid, "comm")[1] or ""
    if comm:find(name, 1, true) then
      return true
    end
    pid = ppid
  end
  return false
end

local function setup_remote_clipboard()
  local in_tmux = vim.env.TMUX ~= nil
  local in_ssh = vim.env.SSH_TTY ~= nil or vim.env.SSH_CONNECTION ~= nil
  local in_herdr = vim.env.HERDR_PANE_ID ~= nil or ancestor_named("herdr")
  if not (in_tmux or in_ssh or in_herdr) then
    return
  end

  local osc52 = require("vim.ui.clipboard.osc52")
  local has_wayland = vim.env.WAYLAND_DISPLAY ~= nil
    and vim.fn.executable("wl-copy") == 1
    and vim.fn.executable("wl-paste") == 1

  local function copy(register)
    local emit = osc52.copy(register)
    return function(lines)
      if has_wayland then
        local cmd = { "wl-copy", "--sensitive", "--type", "text/plain" }
        if register == "*" then
          cmd[#cmd + 1] = "--primary"
        end
        vim.fn.system(cmd, lines)
      end
      if vim.g.omarchy_remote_clipboard_osc52 ~= false then
        emit(lines)
      end
    end
  end

  local function paste(register)
    if not has_wayland then
      return osc52.paste(register)
    end
    return function()
      local cmd = { "wl-paste", "--no-newline" }
      if register == "*" then
        cmd[#cmd + 1] = "--primary"
      end
      local lines = vim.fn.systemlist(cmd, "", 1)
      return vim.v.shell_error == 0 and lines or {}
    end
  end

  vim.g.clipboard = {
    name = "WeldRemoteClipboard",
    copy = { ["+"] = copy("+"), ["*"] = copy("*") },
    paste = { ["+"] = paste("+"), ["*"] = paste("*") },
    cache_enabled = 0,
  }
end

function M.setup()
  vim.g.mapleader = " "
  vim.g.maplocalleader = "\\"
  vim.g.autoformat = true
  vim.g.markdown_recommended_style = 0

  setup_remote_clipboard()

  local opt = vim.opt
  opt.autowrite = true
  opt.clipboard = vim.env.SSH_CONNECTION and "" or "unnamedplus"
  opt.colorcolumn = "80"
  opt.completeopt = "menu,menuone,noselect"
  opt.conceallevel = 2
  opt.confirm = true
  opt.cursorline = true
  opt.expandtab = true
  opt.fillchars = {
    foldopen = "",
    foldclose = "",
    fold = " ",
    foldsep = " ",
    diff = "╱",
    eob = " ",
  }
  opt.foldlevel = 99
  opt.foldmethod = "indent"
  opt.foldtext = ""
  opt.formatoptions = "jcroqlnt"
  opt.grepformat = "%f:%l:%c:%m"
  opt.grepprg = "rg --vimgrep"
  opt.guicursor:append("c:ver25") -- the command line is a field to type in, like the others
  opt.ignorecase = true
  opt.inccommand = "nosplit"
  opt.jumpoptions = "view"
  opt.linebreak = true
  opt.list = true
  opt.mouse = "a"
  opt.number = true
  opt.pumblend = 10
  opt.pumheight = 10
  opt.relativenumber = true
  opt.ruler = false
  opt.scrolloff = 4
  opt.sessionoptions = { "buffers", "curdir", "tabpages", "winsize", "help", "globals", "skiprtp", "folds" }
  opt.shiftround = true
  opt.shiftwidth = 2
  opt.shortmess:append({ W = true, I = true, c = true, C = true })
  opt.showmode = false
  opt.sidescrolloff = 8
  opt.signcolumn = "yes"
  opt.smartcase = true
  opt.smartindent = true
  opt.smoothscroll = true
  opt.spelllang = { "en" }
  opt.splitbelow = true
  opt.splitkeep = "screen"
  opt.splitright = true
  opt.tabstop = 2
  opt.termguicolors = true
  opt.timeoutlen = 300
  opt.undofile = true
  opt.undolevels = 10000
  opt.updatetime = 200
  opt.virtualedit = "block"
  opt.wildmode = "longest:full,full"
  opt.winborder = ""
  opt.winminwidth = 5
  opt.wrap = false
end

return M
