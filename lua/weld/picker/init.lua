local ui = require("weld.picker.ui")
local sources = require("weld.picker.sources")

local M = {}

local function open_source(name, opts)
  local builder = sources[name]
  if type(builder) ~= "function" then
    vim.notify("weld picker: unknown source '" .. tostring(name) .. "'", vim.log.levels.ERROR)
    return nil
  end
  local spec = builder(opts)
  return ui.open(spec, { name = name, opts = vim.deepcopy(opts or {}) })
end

function M.files(opts)
  return open_source("files", opts)
end

function M.grep(opts)
  return open_source("grep", opts)
end

local function get_visual_selection()
  local mode = vim.fn.mode()
  if mode ~= "v" and mode ~= "V" and mode ~= "\22" then
    return nil
  end
  local ok, lines = pcall(vim.fn.getregion, vim.fn.getpos("v"), vim.fn.getpos("."), { type = mode })
  if ok and type(lines) == "table" and #lines > 0 then
    local text = table.concat(lines, " "):gsub("^%s+", ""):gsub("%s+$", "")
    if text ~= "" then
      return text
    end
  end
  return nil
end

function M.grep_word(opts)
  opts = vim.tbl_extend("force", {}, opts or {})
  local search = get_visual_selection()
  if not search then
    search = vim.fn.expand("<cword>")
  else
    -- Exit visual mode cleanly before opening floats
    local esc = vim.api.nvim_replace_termcodes("<Esc>", true, false, true)
    vim.api.nvim_feedkeys(esc, "nx", false)
  end
  opts.search = search or ""
  return M.grep(opts)
end

function M.buffers(opts)
  return open_source("buffers", opts)
end

function M.recent(opts)
  return open_source("recent", opts)
end

function M.diagnostics(opts)
  return open_source("diagnostics", opts)
end

function M.lsp_symbols(opts)
  return open_source("lsp_symbols", opts)
end

function M.keymaps(opts)
  return open_source("keymaps", opts)
end

function M.help(opts)
  return open_source("help", opts)
end

function M.commands(opts)
  return open_source("commands", opts)
end

function M.command_history(opts)
  return open_source("command_history", opts)
end

function M.marks(opts)
  return open_source("marks", opts)
end

function M.jumps(opts)
  return open_source("jumps", opts)
end

function M.highlights(opts)
  return open_source("highlights", opts)
end

function M.autocmds(opts)
  return open_source("autocmds", opts)
end

function M.icons(opts)
  return open_source("icons", opts)
end

function M.undo(opts)
  return open_source("undo", opts)
end

function M.resume()
  local last = ui.get_last_state()
  if not last or (not last.name and type(last.resume_fn) ~= "function") then
    vim.notify("weld picker: nothing to resume", vim.log.levels.INFO, { title = "weld" })
    return nil
  end
  local opts = vim.deepcopy(last.opts or {})
  if type(last.resume_fn) == "function" then
    opts.query = last.query or ""
    return last.resume_fn(opts)
  end
  if last.name == "grep" then
    opts.search = last.query or ""
  else
    opts.query = last.query or ""
  end
  return open_source(last.name, opts)
end

function M.setup()
  ui.setup_highlights()

  local map = vim.keymap.set
  local function cwd()
    return vim.uv.cwd() or vim.fn.getcwd()
  end

  -- Files & Buffers
  map("n", "<leader><space>", function() M.files() end, { desc = "Find Files (Root Dir)" })
  map("n", "<leader>ff", function() M.files() end, { desc = "Find Files (Root Dir)" })
  map("n", "<leader>fF", function() M.files({ cwd = cwd(), title = "Files (cwd)" }) end, { desc = "Find Files (cwd)" })
  map("n", "<leader>fg", function() M.files({ git = true }) end, { desc = "Find Files (Git Root)" })
  map("n", "<leader>fr", function() M.recent() end, { desc = "Recent Files" })
  map("n", "<leader>fR", function() M.recent({ cwd_only = true }) end, { desc = "Recent Files (cwd)" })
  map("n", "<leader>,", function() M.buffers() end, { desc = "Buffers" })
  map("n", "<leader>fb", function() M.buffers() end, { desc = "Buffers" })

  -- Search & Grep
  map("n", "<leader>/", function() M.grep() end, { desc = "Live Grep (Root Dir)" })
  map("n", "<leader>sg", function() M.grep() end, { desc = "Live Grep (Root Dir)" })
  map("n", "<leader>sG", function() M.grep({ cwd = cwd(), title = "Live Grep (cwd)" }) end, { desc = "Live Grep (cwd)" })
  map({ "n", "x" }, "<leader>sw", function() M.grep_word() end, { desc = "Grep Word / Selection (Root Dir)" })
  map({ "n", "x" }, "<leader>sW", function() M.grep_word({ cwd = cwd(), title = "Live Grep (cwd)" }) end, { desc = "Grep Word / Selection (cwd)" })

  -- Diagnostics & LSP Symbols
  map("n", "<leader>sd", function() M.diagnostics() end, { desc = "Workspace Diagnostics" })
  map("n", "<leader>sD", function() M.diagnostics({ bufnr = 0 }) end, { desc = "Buffer Diagnostics" })
  map("n", "<leader>ss", function() M.lsp_symbols() end, { desc = "Document Symbols (LSP)" })
  map("n", "<leader>sS", function() M.lsp_symbols({ workspace = true }) end, { desc = "Workspace Symbols (LSP)" })

  -- Neovim introspection & resume
  map("n", "<leader>sh", function() M.help() end, { desc = "Help Pages" })
  map("n", "<leader>sk", function() M.keymaps() end, { desc = "Keymaps" })
  map("n", "<leader>sC", function() M.commands() end, { desc = "Commands" })
  map("n", "<leader>:", function() M.command_history() end, { desc = "Command History" })
  map("n", "<leader>sm", function() M.marks() end, { desc = "Marks" })
  map("n", "<leader>sj", function() M.jumps() end, { desc = "Jumplist" })
  map("n", "<leader>sH", function() M.highlights() end, { desc = "Highlights" })
  map("n", "<leader>sa", function() M.autocmds() end, { desc = "Autocmds" })
  map("n", "<leader>si", function() M.icons() end, { desc = "Icons" })
  map("n", "<leader>su", function() M.undo() end, { desc = "Undo History" })
  map("n", "<leader>sR", function() M.resume() end, { desc = "Resume Last Picker" })

  local subcommands = {
    "files",
    "grep",
    "buffers",
    "recent",
    "diagnostics",
    "lsp_symbols",
    "keymaps",
    "help",
    "commands",
    "command_history",
    "marks",
    "jumps",
    "highlights",
    "autocmds",
    "icons",
    "undo",
    "resume",
  }

  vim.api.nvim_create_user_command("WeldPicker", function(cmd_opts)
    local arg = vim.trim(cmd_opts.args or "")
    if arg == "" then
      M.files()
      return
    end
    local fn = M[arg]
    if type(fn) == "function" then
      fn()
    else
      vim.notify("WeldPicker: unknown subcommand '" .. arg .. "'", vim.log.levels.ERROR)
    end
  end, {
    nargs = "?",
    desc = "Open weld picker",
    complete = function(lead)
      return vim.tbl_filter(function(item)
        return vim.startswith(item, lead)
      end, subcommands)
    end,
  })

  return M
end

return M
