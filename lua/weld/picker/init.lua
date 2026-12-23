-- `require("weld.picker").<source>(opts)` opens any source of weld.picker.sources.
local M = {}

local function root()
  return require("weld.root").get()
end

-- Files and grep start at the project root, or at the working directory with `root = false`.
local rooted = { files = true, grep = true, grep_word = true }

function M.open(source, opts)
  opts = vim.tbl_extend("force", {}, opts or {}, { source = source })
  if rooted[source] and opts.root ~= false and not opts.cwd then
    opts.cwd = root()
  end
  return require("weld.picker.ui").wrap(require("weld.picker.session").open(opts))
end

setmetatable(M, {
  __index = function(_, source)
    if type(source) == "string" and require("weld.picker.sources")[source] then
      return function(opts)
        return M.open(source, opts)
      end
    end
  end,
})

function M.resume(source)
  return require("weld.picker.ui").wrap(require("weld.picker.session").resume(source))
end

function M.lsp_calls(direction)
  return M.open("lsp_" .. direction .. "_calls")
end

-- items: { time, level, title, msg }, in either order
function M.notifications(items)
  return M.open("notifications", { notifications = items })
end

-- A `vim.ui.select` with fuzzy matching. The list is as high as it needs to be. `opts.picker`: more picker options.
function M.select(items, opts, on_choice)
  opts = opts or {}
  local done = false
  local function finish(item, idx)
    if not done then
      done = true
      vim.schedule(function()
        on_choice(item, idx)
      end)
    end
  end
  local title = (opts.prompt or "Select"):gsub("^%s*", ""):gsub("[%s:]*$", "")
  local width = vim.api.nvim_strwidth(title)
  local rows = vim.tbl_map(function(idx)
    local text = idx .. " " .. (opts.format_item or tostring)(items[idx])
    width = math.max(width, vim.api.nvim_strwidth(text))
    return { text = text, item = items[idx] }
  end, vim.fn.range(1, #items))
  local config = {
    title = title,
    items = rows,
    format = require("weld.picker.format").ui_select(opts),
    layout = { layout = { width = width + 14, height = math.max(math.min(#items, math.floor(vim.o.lines * 0.8 - 10)), 1) } },
    confirm = function(picker, item)
      finish(item and item.item, item and item.idx)
      picker:close()
    end,
    on_close = function()
      finish()
    end,
  }
  return M.open("select", vim.tbl_deep_extend("force", config, opts.picker or {}))
end

local maps = {
  { "<leader>,", "buffers", "Buffers" },
  { "<leader>/", "grep", "Grep (Root Dir)" },
  { "<leader>:", "command_history", "Command History" },
  { "<leader><space>", "files", "Find Files (Root Dir)" },
  -- find
  { "<leader>fb", "buffers", "Buffers" },
  { "<leader>fB", "buffers", "Buffers (all)", { hidden = true, nofile = true } },
  { "<leader>fc", "files", "Find Config File", { cwd = vim.fn.stdpath("config") } },
  { "<leader>ff", "files", "Find Files (Root Dir)" },
  { "<leader>fF", "files", "Find Files (cwd)", { root = false } },
  { "<leader>fg", "git_files", "Find Files (git-files)" },
  { "<leader>fr", "recent", "Recent" },
  { "<leader>fR", "recent", "Recent (cwd)", { filter = { cwd = true } } },
  { "<leader>fp", "projects", "Projects" },
  -- git
  { "<leader>gd", "git_diff", "Git Diff (hunks)" },
  { "<leader>gD", "git_diff", "Git Diff (origin)", { base = "origin", group = true } },
  { "<leader>gs", "git_status", "Git Status" },
  { "<leader>gS", "git_stash", "Git Stash" },
  { "<leader>gi", "gh_issue", "GitHub Issues (open)" },
  { "<leader>gI", "gh_issue", "GitHub Issues (all)", { state = "all" } },
  { "<leader>gp", "gh_pr", "GitHub Pull Requests (open)" },
  { "<leader>gP", "gh_pr", "GitHub Pull Requests (all)", { state = "all" } },
  { "<leader>gL", "git_log", "Git Log (cwd)" },
  { "<leader>gb", "git_log_line", "Git Blame Line" },
  { "<leader>gf", "git_log_file", "Git Current File History" },
  -- grep
  { "<leader>sb", "lines", "Buffer Lines" },
  { "<leader>sB", "grep_buffers", "Grep Open Buffers" },
  { "<leader>sg", "grep", "Grep (Root Dir)" },
  { "<leader>sG", "grep", "Grep (cwd)", { root = false } },
  { "<leader>sw", "grep_word", "Visual selection or word (Root Dir)", nil, { "n", "x" } },
  { "<leader>sW", "grep_word", "Visual selection or word (cwd)", { root = false }, { "n", "x" } },
  -- search
  { '<leader>s"', "registers", "Registers" },
  { "<leader>s/", "search_history", "Search History" },
  { "<leader>sa", "autocmds", "Autocmds" },
  { "<leader>sc", "command_history", "Command History" },
  { "<leader>sC", "commands", "Commands" },
  { "<leader>sd", "diagnostics", "Diagnostics" },
  { "<leader>sD", "diagnostics_buffer", "Buffer Diagnostics" },
  { "<leader>sh", "help", "Help Pages" },
  { "<leader>sH", "highlights", "Highlights" },
  { "<leader>si", "icons", "Icons" },
  { "<leader>sj", "jumps", "Jumps" },
  { "<leader>sk", "keymaps", "Keymaps" },
  { "<leader>sl", "loclist", "Location List" },
  { "<leader>sM", "man", "Man Pages" },
  { "<leader>sm", "marks", "Marks" },
  { "<leader>sq", "qflist", "Quickfix List" },
  { "<leader>su", "undo", "Undotree" },
  { "<leader>uC", "colorschemes", "Colorschemes" },
  { "<leader>ss", "lsp_symbols", "LSP Symbols" },
  { "<leader>sS", "lsp_workspace_symbols", "LSP Workspace Symbols" },
}

function M.setup()
  local map = vim.keymap.set
  for _, m in ipairs(maps) do
    map(m[5] or "n", m[1], function()
      M.open(m[2], m[4])
    end, { desc = m[3] })
  end
  map("n", "<leader>gl", function()
    M.open("git_log", { cwd = require("weld.root").git() })
  end, { desc = "Git Log" })
  map("n", "<leader>sp", function()
    -- the specs of weld are its modules
    M.open("files", {
      title = "Search",
      cwd = vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, "S").source:sub(2))),
    })
  end, { desc = "Search for Plugin Spec" })
  map("n", "<leader>sR", function()
    M.resume()
  end, { desc = "Resume" })

  vim.api.nvim_create_user_command("WeldPicker", function(cmd)
    local source = cmd.args == "" and "files" or cmd.args
    local open = M[source]
    if type(open) ~= "function" then
      return vim.notify("WeldPicker: unknown source '" .. source .. "'", vim.log.levels.ERROR)
    end
    open()
  end, {
    nargs = "?",
    desc = "Open weld picker",
    complete = function(lead)
      local names = vim.tbl_keys(require("weld.picker.sources"))
      names[#names + 1] = "resume"
      table.sort(names)
      return vim.tbl_filter(function(name)
        return vim.startswith(name, lead)
      end, names)
    end,
  })
  return M
end

return M
