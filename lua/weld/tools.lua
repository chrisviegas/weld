-- Keymaps, commands and triggers of the tools. Each tool's module is loaded, and starts itself, on first use.
local M = {}

local api, fn = vim.api, vim.fn

local tools = {}

function tools.explorer()
  -- The tree replaces netrw for directories; netrw keeps remote files and `:Explore`.
  if fn.exists("#FileExplorer") == 1 then -- netrw is already there when Neovim started without a file
    vim.cmd("autocmd! FileExplorer *")
  end
  api.nvim_create_autocmd("SourcePost", {
    pattern = "*/netrwPlugin.vim",
    command = "silent! autocmd! FileExplorer *",
  })
  api.nvim_create_autocmd({ "BufEnter", "BufWinEnter" }, {
    callback = function(ev)
      if package.loaded["weld.explorer"] then
        return true
      end
      if ev.buf == api.nvim_get_current_buf() and fn.isdirectory(api.nvim_buf_get_name(ev.buf)) == 1 then
        require("weld.explorer").hijack_directory(ev.buf)
        return true
      end
    end,
  })

  api.nvim_create_user_command("Neotree", function(ctx)
    require("weld.explorer").command(ctx.fargs)
  end, {
    nargs = "*",
    complete = function(...)
      return require("weld.explorer").complete(...)
    end,
    desc = "Neo-tree compatible file explorer",
  })

  local function map(lhs, args, desc)
    vim.keymap.set("n", lhs, function()
      require("weld.explorer").execute(args())
    end, { desc = desc })
  end
  local function root()
    return { toggle = true, dir = require("weld.root").get() }
  end
  local function cwd()
    return { toggle = true, dir = vim.uv.cwd() }
  end
  map("<leader>fe", root, "Explorer NeoTree (Root Dir)")
  map("<leader>fE", cwd, "Explorer NeoTree (cwd)")
  map("<leader>e", root, "Explorer NeoTree (Root Dir)")
  map("<leader>E", cwd, "Explorer NeoTree (cwd)")
  map("<leader>ge", function()
    return { source = "git_status", toggle = true }
  end, "Git Explorer")
  map("<leader>be", function()
    return { source = "buffers", toggle = true }
  end, "Buffer Explorer")
end

function tools.replace()
  vim.keymap.set({ "n", "x" }, "<leader>sr", function()
    local ext = vim.bo.buftype == "" and fn.expand("%:e") or ""
    require("weld.replace").open({ transient = true, prefills = { filesFilter = ext ~= "" and "*." .. ext or nil } })
  end, { desc = "Search and Replace" })

  for name, within in pairs({ GrugFar = false, GrugFarWithin = true }) do
    api.nvim_create_user_command(name, function(cmd)
      require("weld.replace").open({
        prefills = {},
        within = within,
        last_selection = cmd.range > 0,
        command = cmd.mods ~= "" and cmd.mods .. " split" or nil,
      })
    end, {
      nargs = "?",
      range = true,
      complete = function()
        return { "ripgrep" }
      end,
    })
  end
end

function tools.trouble()
  api.nvim_create_user_command("Trouble", function(args)
    require("weld.trouble").execute(args.args)
  end, {
    nargs = "*",
    complete = function(...)
      return require("weld.trouble").complete(...)
    end,
    desc = "Trouble",
  })

  local function map(lhs, command, desc)
    vim.keymap.set("n", lhs, "<cmd>Trouble " .. command .. "<cr>", { desc = desc, silent = true })
  end
  map("<leader>xx", "diagnostics toggle", "Diagnostics (Trouble)")
  map("<leader>xX", "diagnostics toggle filter.buf=0", "Buffer Diagnostics (Trouble)")
  map("<leader>cs", "symbols toggle", "Symbols (Trouble)")
  map("<leader>cS", "lsp toggle", "LSP references/definitions/... (Trouble)")
  map("<leader>xL", "loclist toggle", "Location List (Trouble)")
  map("<leader>xQ", "qflist toggle", "Quickfix List (Trouble)")

  for lhs, spec in pairs({ ["[q"] = { "prev", "cprev", "Previous" }, ["]q"] = { "next", "cnext", "Next" } }) do
    vim.keymap.set("n", lhs, function()
      local trouble = package.loaded["weld.trouble"]
      if trouble and trouble.is_open() then
        return trouble[spec[1]]({ jump = true })
      end
      local ok, err = pcall(vim.cmd[spec[2]])
      if not ok then
        vim.notify(err, vim.log.levels.ERROR)
      end
    end, { desc = spec[3] .. " Trouble/Quickfix Item" })
  end

  -- The symbols in the bar at the bottom need a server that has them.
  api.nvim_create_autocmd("LspAttach", {
    callback = function(ev)
      local client = vim.lsp.get_client_by_id(ev.data.client_id)
      if client and client:supports_method("textDocument/documentSymbol") then
        vim.schedule(function()
          require("weld.trouble")
          vim.cmd.redrawstatus()
        end)
        return true
      end
    end,
  })
end

function tools.todo()
  -- Comments are marked from the first file on, after it is on screen.
  api.nvim_create_autocmd({ "BufReadPost", "BufNewFile", "BufWritePre" }, {
    once = true,
    callback = vim.schedule_wrap(function()
      require("weld.todo")
    end),
  })

  local function map(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { desc = desc, silent = true })
  end
  map("]t", function()
    require("weld.todo").jump(1)
  end, "Next Todo Comment")
  map("[t", function()
    require("weld.todo").jump(-1)
  end, "Previous Todo Comment")
  map("<leader>xt", "<cmd>Trouble todo toggle<cr>", "Todo (Trouble)")
  map("<leader>xT", "<cmd>Trouble todo toggle filter = {tag = {TODO,FIX,FIXME}}<cr>", "Todo/Fix/Fixme (Trouble)")
  map("<leader>st", function()
    require("weld.picker").todo_comments()
  end, "Todo")
  map("<leader>sT", function()
    require("weld.picker").todo_comments({ keywords = { "TODO", "FIX", "FIXME" } })
  end, "Todo/Fix/Fixme")
  for _, name in ipairs({ "TodoTrouble", "TodoQuickFix", "TodoLocList", "TodoTelescope", "TodoFzfLua" }) do
    api.nvim_create_user_command(name, function(cmd)
      require("weld.todo").commands[name](cmd.args)
    end, { nargs = "*" })
  end
end

function tools.liveserver()
  local function add(name, key, run)
    api.nvim_create_user_command("LiveServer" .. name, function(cmd)
      run(require("weld.liveserver"), cmd.args)
    end, { nargs = "?", complete = "dir" })
    vim.keymap.set("n", key, function()
      run(require("weld.liveserver"), "")
    end, { desc = name .. " Live Server" })
  end
  add("Start", "<leader>ls", function(server, dir)
    server.start({ dir = dir })
  end)
  add("Stop", "<leader>lx", function(server, dir)
    server.stop(dir)
  end)
  add("Toggle", "<leader>lt", function(server, dir)
    server.toggle(dir)
  end)
end

function tools.mdpreview()
  api.nvim_create_autocmd("FileType", {
    pattern = "markdown",
    callback = function(ev)
      for name, action in pairs({ [""] = "start", Stop = "stop", Toggle = "toggle" }) do
        api.nvim_buf_create_user_command(ev.buf, "MarkdownPreview" .. name, function()
          require("weld.mdpreview")[action]()
        end, {})
      end
      vim.keymap.set("n", "<leader>cp", function()
        require("weld.mdpreview").toggle()
      end, { buffer = ev.buf, desc = "Markdown Preview" })
    end,
  })
end

--- `opts` are weld's: `false` for a tool's name leaves it out.
function M.setup(opts)
  for name, setup in pairs(tools) do
    if opts[name] ~= false then
      setup()
    end
  end
end

return M
