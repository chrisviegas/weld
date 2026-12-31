-- Faithful parity with LazyVim's native keymaps + user's personal overrides.
local M = {}

local herdr_dir = { h = "left", j = "down", k = "up", l = "right" }
local tmux_dir = { h = "-L", j = "-D", k = "-U", l = "-R", p = "-l" }
local tmux_was_last = false

-- Move between splits and hand off to herdr/tmux at the edge. "p" goes back to the previous window or tmux pane.
local function pane_nav(key)
  return function()
    local before = vim.api.nvim_get_current_win()
    if not (key == "p" and tmux_was_last) then
      vim.cmd.wincmd(key)
    end
    if vim.api.nvim_get_current_win() ~= before then
      return
    end
    if vim.env.HERDR_PANE_ID and herdr_dir[key] then
      vim.system({ "herdr", "pane", "focus", "--pane", vim.env.HERDR_PANE_ID, "--direction", herdr_dir[key] })
    elseif vim.env.TMUX then
      vim.system({ "tmux", "select-pane", "-t", vim.env.TMUX_PANE, tmux_dir[key] })
      tmux_was_last = true
    end
  end
end

local function diag_jump(next, severity)
  return function()
    vim.diagnostic.jump({
      count = (next and 1 or -1) * vim.v.count1,
      severity = severity and vim.diagnostic.severity[severity] or nil,
      float = true,
    })
  end
end

function M.setup()
  local map = vim.keymap.set

  -- Better up/down
  map({ "n", "x" }, "j", "v:count == 0 ? 'gj' : 'j'", { desc = "Down", expr = true, silent = true })
  map({ "n", "x" }, "<Down>", "v:count == 0 ? 'gj' : 'j'", { desc = "Down", expr = true, silent = true })
  map({ "n", "x" }, "k", "v:count == 0 ? 'gk' : 'k'", { desc = "Up", expr = true, silent = true })
  map({ "n", "x" }, "<Up>", "v:count == 0 ? 'gk' : 'k'", { desc = "Up", expr = true, silent = true })

  -- User overrides: H/L line start/end, centered scroll, void-register paste
  map({ "n", "v", "o" }, "H", "^", { desc = "Go to start of the line" })
  map({ "n", "v", "o" }, "L", "$", { desc = "Go to end of the line" })
  map("x", "<leader>p", '"_dp') -- paste without yanking
  map("n", "<C-d>", "<C-d>zz", { desc = "Half page down (centered)" })
  map("n", "<C-u>", "<C-u>zz", { desc = "Half page up (centered)" })

  -- Window + multiplexer navigation (herdr / tmux)
  map("n", "<C-h>", pane_nav("h"), { desc = "Go to left window/pane" })
  map("n", "<C-j>", pane_nav("j"), { desc = "Go to lower window/pane" })
  map("n", "<C-k>", pane_nav("k"), { desc = "Go to upper window/pane" })
  map("n", "<C-l>", pane_nav("l"), { desc = "Go to right window/pane" })
  map("n", "<C-\\>", pane_nav("p"), { desc = "Go to previous tmux pane" })
  for name, key in pairs({ Left = "h", Down = "j", Up = "k", Right = "l", Previous = "p" }) do
    vim.api.nvim_create_user_command("TmuxNavigate" .. name, pane_nav(key), {})
  end
  vim.api.nvim_create_autocmd("WinEnter", {
    group = vim.api.nvim_create_augroup("weld_pane_nav", { clear = true }),
    callback = function()
      tmux_was_last = false
    end,
  })

  -- Move windows
  map("n", "<C-S-h>", "<C-w>H", { desc = "Move window to the left" })
  map("n", "<C-S-l>", "<C-w>L", { desc = "Move window to the right" })
  map("n", "<C-S-j>", "<C-w>J", { desc = "Move window to the lower" })
  map("n", "<C-S-k>", "<C-w>K", { desc = "Move window to the upper" })

  -- Resize windows
  map("n", "<C-Up>", "<cmd>resize +2<cr>", { desc = "Increase Window Height" })
  map("n", "<C-Down>", "<cmd>resize -2<cr>", { desc = "Decrease Window Height" })
  map("n", "<C-Left>", "<cmd>vertical resize -2<cr>", { desc = "Decrease Window Width" })
  map("n", "<C-Right>", "<cmd>vertical resize +2<cr>", { desc = "Increase Window Width" })

  -- Move lines
  map("n", "<A-j>", "<cmd>execute 'move .+' . v:count1<cr>==", { desc = "Move Down" })
  map("n", "<A-k>", "<cmd>execute 'move .-' . (v:count1 + 1)<cr>==", { desc = "Move Up" })
  map("i", "<A-j>", "<esc><cmd>m .+1<cr>==gi", { desc = "Move Down" })
  map("i", "<A-k>", "<esc><cmd>m .-2<cr>==gi", { desc = "Move Up" })
  map("v", "<A-j>", ":<C-u>execute \"'<,'>move '>+\" . v:count1<cr>gv=gv", { desc = "Move Down" })
  map("v", "<A-k>", ":<C-u>execute \"'<,'>move '<-\" . (v:count1 + 1)<cr>gv=gv", { desc = "Move Up" })

  -- Buffers
  map("n", "[b", "<cmd>bprevious<cr>", { desc = "Prev Buffer" })
  map("n", "]b", "<cmd>bnext<cr>", { desc = "Next Buffer" })
  map("n", "<leader>bb", "<cmd>e #<cr>", { desc = "Switch to Other Buffer" })
  map("n", "<leader>`", "<cmd>e #<cr>", { desc = "Switch to Other Buffer" })

  -- Clear hlsearch + stop snippet on <Esc>
  map({ "i", "n", "s" }, "<Esc>", function()
    vim.cmd("noh")
    vim.snippet.stop()
    return "<Esc>"
  end, { expr = true, desc = "Escape and Clear hlsearch" })

  map("n", "<leader>ur", "<Cmd>nohlsearch<Bar>diffupdate<Bar>normal! <C-L><CR>", { desc = "Redraw / Clear hlsearch / Diff Update" })

  -- Saner n/N
  map("n", "n", "'Nn'[v:searchforward].'zv'", { expr = true, silent = true, desc = "Next Search Result" })
  map({ "x", "o" }, "n", "'Nn'[v:searchforward]", { expr = true, silent = true, desc = "Next Search Result" })
  map("n", "N", "'nN'[v:searchforward].'zv'", { expr = true, silent = true, desc = "Prev Search Result" })
  map({ "x", "o" }, "N", "'nN'[v:searchforward]", { expr = true, silent = true, desc = "Prev Search Result" })

  -- Undo breakpoints
  map("i", ",", ",<c-g>u")
  map("i", ".", ".<c-g>u")
  map("i", ";", ";<c-g>u")

  map("n", "<leader>K", "<cmd>norm! K<cr>", { desc = "Keywordprg" })

  -- Save & better indenting
  map({ "i", "x", "n", "s" }, "<C-s>", "<cmd>w<cr><esc>", { desc = "Save File" })
  map("x", "<", "<gv")
  map("x", ">", ">gv")

  -- Comments below/above. Goes through `gcc` so the contextual commentstring applies; "_ keeps the clipboard intact.
  map("n", "gco", 'o<esc>V"_cx<esc><cmd>normal gcc<cr>fxa<bs>', { desc = "Add Comment Below" })
  map("n", "gcO", 'O<esc>V"_cx<esc><cmd>normal gcc<cr>fxa<bs>', { desc = "Add Comment Above" })

  -- Diagnostics & quickfix/loclist
  map("n", "<leader>cd", vim.diagnostic.open_float, { desc = "Line Diagnostics" })
  map("n", "]d", diag_jump(true), { desc = "Next Diagnostic" })
  map("n", "[d", diag_jump(false), { desc = "Prev Diagnostic" })
  map("n", "]e", diag_jump(true, "ERROR"), { desc = "Next Error" })
  map("n", "[e", diag_jump(false, "ERROR"), { desc = "Prev Error" })
  map("n", "]w", diag_jump(true, "WARN"), { desc = "Next Warning" })
  map("n", "[w", diag_jump(false, "WARN"), { desc = "Prev Warning" })
  -- [q / ]q live in weld.tools (they follow the Trouble panel when it is open)
  local function toggle_list(is_open, open, close)
    return function()
      local ok, err = pcall(is_open() and close or open)
      if not ok then
        vim.notify(err, vim.log.levels.ERROR)
      end
    end
  end
  map("n", "<leader>xl", toggle_list(function()
    return vim.fn.getloclist(0, { winid = 0 }).winid ~= 0
  end, vim.cmd.lopen, vim.cmd.lclose), { desc = "Location List" })
  map("n", "<leader>xq", toggle_list(function()
    return vim.fn.getqflist({ winid = 0 }).winid ~= 0
  end, vim.cmd.copen, vim.cmd.cclose), { desc = "Quickfix List" })

  map("n", "<leader>i", function()
    vim.lsp.inlay_hint.enable(not vim.lsp.inlay_hint.is_enabled())
  end, { desc = "Toggle inlay hints" })
  map("n", "<leader>uI", function()
    vim.treesitter.inspect_tree()
    vim.api.nvim_input("I")
  end, { desc = "Inspect Tree" })
  map("n", "<leader>ui", vim.show_pos, { desc = "Inspect Pos" })

  -- Windows (which-key proxies the rest of <leader>w to <C-w>), tabs, files, quit
  map("n", "<leader>-", "<C-W>s", { desc = "Split Window Below", remap = true })
  map("n", "<leader>|", "<C-W>v", { desc = "Split Window Right", remap = true })
  map("n", "<leader>wd", "<C-W>c", { desc = "Delete Window", remap = true })
  map("n", "<leader>fn", "<cmd>enew<cr>", { desc = "New File" })
  map("n", "<leader>qq", "<cmd>qa<cr>", { desc = "Quit All" })
  map("n", "<leader><tab>l", "<cmd>tablast<cr>", { desc = "Last Tab" })
  map("n", "<leader><tab>o", "<cmd>tabonly<cr>", { desc = "Close Other Tabs" })
  map("n", "<leader><tab>f", "<cmd>tabfirst<cr>", { desc = "First Tab" })
  map("n", "<leader><tab><tab>", "<cmd>tabnew<cr>", { desc = "New Tab" })
  map("n", "<leader><tab>]", "<cmd>tabnext<cr>", { desc = "Next Tab" })
  map("n", "<leader><tab>d", "<cmd>tabclose<cr>", { desc = "Close Tab" })
  map("n", "<leader><tab>[", "<cmd>tabprevious<cr>", { desc = "Previous Tab" })
end

return M
