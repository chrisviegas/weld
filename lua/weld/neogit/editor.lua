-- Derived from neogit (MIT, NeogitOrg)
-- Commit messages and rebase todos, edited here while git waits.
local M = {}

local api = vim.api
local ask = require("weld.neogit.ask")
local console = require("weld.neogit.console")
local git = require("weld.neogit.git")
local ui = require("weld.neogit.ui")
local async = require("weld.git.repo").async

--- The environment that makes git call back into this Neovim.
function M.env(show_diff)
  local client = debug.getinfo(1, "S").source:sub(2):gsub("editor%.lua$", "client.lua")
  local cmd = ("%s --headless -u NONE -i NONE -n -l %s %d"):format(
    vim.fn.shellescape(vim.v.progpath),
    vim.fn.shellescape(vim.fn.fnamemodify(client, ":p")),
    show_diff and 1 or 0
  )
  return { GIT_EDITOR = cmd, GIT_SEQUENCE_EDITOR = cmd }
end

--- Run a git command that may open the editor. opts: event, success, fail, interactive, show_diff
function M.run(args, opts)
  local message
  local r = git.run(args, {
    env = M.env(opts.show_diff),
    pty = opts.interactive,
    -- git rewrites the message file on every try: put back what the user wrote before a wrong passphrase.
    on_retry = opts.interactive and function(env)
      local file = git.state.gitdir .. "/COMMIT_EDITMSG"
      if not message and vim.uv.fs_stat(file) then
        message = vim.fn.tempname()
        vim.uv.fs_copyfile(file, message)
      end
      if message then
        env.GIT_EDITOR = "cp " .. vim.fn.shellescape(message)
        env.GIT_SEQUENCE_EDITOR = env.GIT_EDITOR
      end
    end,
  })
  if r.ok then
    if opts.success then
      git.info(opts.success)
    end
    git.event(opts.event)
  elseif opts.fail then
    git.warn(opts.fail)
  end
  return r.ok, r
end

local function staged_diff()
  local stats, diffs = {}, {}
  git.parallel({
    function()
      stats = git.query({ "diff", "--no-ext-diff", "--cached", "--stat" })
    end,
    function()
      diffs = git.parse_diff((git.query({ "diff", "--no-ext-diff", "--cached" })))
    end,
  })
  if #stats == 0 then
    return
  end
  local files, summary = git.parse_stat(stats)
  return git.merge(
    { ui.line({ { "Staged changes", "NeogitSectionHeader" }, { "  " .. vim.trim(summary), "NeogitSubtleText" } }) },
    ui.overview(files),
    { ui.blank() },
    vim.tbl_map(ui.diff_node, diffs)
  )
end

local function create(file, kind, ft)
  local buf = vim.fn.bufadd(file)
  vim.bo[buf].buflisted, vim.bo[buf].swapfile = false, false
  vim.fn.bufload(buf)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable, vim.bo[buf].readonly = true, false
  local win = ui.window(buf, kind, { title = vim.fs.basename(file) == "TAG_EDITMSG" and "Tag message" or "Description" })
  vim.bo[buf].filetype = ft
  return buf, win
end

local function write(buf)
  api.nvim_buf_call(buf, function()
    vim.cmd("silent noautocmd write!")
  end)
end

local function insert_help(buf, row, comment, padding, help)
  local lines = {}
  for i, l in ipairs(help) do
    lines[i] = l == "" and comment
      or type(l) == "string" and comment .. " " .. l
      or ("%s   %-" .. padding .. "s %s"):format(comment, l[1], l[2])
  end
  api.nvim_buf_set_lines(buf, row, row, false, lines)
end

local function maps(buf, modes)
  for mode, list in pairs(modes) do
    for lhs, fn in pairs(list) do
      vim.keymap.set(mode, lhs, fn, { buffer = buf, silent = true, nowait = true })
    end
  end
end

--- Open what git wants edited; done(code) lets git go on.
local function open(file, done, show_diff)
  local comment = git.config("core.commentChar") or "#"
  local rebase = file:match("git%-rebase%-todo$")
  local kind = file:match("COMMIT_EDITMSG$") and "tab"
    or (file:match("TAG_EDITMSG$") or file:match("EDIT_DESCRIPTION$")) and "popup"
    or "auto"
  local diff = show_diff and #git.state.staged < 10 and staged_diff()
  local upstream = git.state.upstream and git.state.upstream.ref

  console.hold()
  local buf, win = create(file, kind, rebase and "gitrebase" or "gitcommit")
  local aborted, header, view = false, nil, nil
  local function restore_header()
    if header then
      api.nvim_buf_set_lines(buf, 0, 0, false, header)
      header = nil
    end
  end
  local function finish(abort)
    vim.cmd.stopinsert()
    aborted = abort
    if not abort then
      restore_header()
    end
    write(buf)
    ui.close_window(win, buf)
  end
  local function submit()
    finish(false)
  end
  local function abort()
    finish(true)
  end
  local function close()
    finish(vim.bo[buf].modified and not ask.confirm("Save changes?"))
  end
  api.nvim_create_autocmd("QuitPre", {
    buffer = buf,
    callback = function()
      if header and not aborted then
        restore_header()
        write(buf)
      end
    end,
  })
  api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    once = true,
    callback = function()
      console.release()
      done(aborted and 1 or 0)
      if view then
        vim.schedule(function()
          view:close()
        end)
      end
      vim.schedule(function()
        git.event("EditorClosed")
      end)
    end,
  })
  maps(buf, {
    i = { ["<c-c><c-c>"] = submit, ["<c-c><c-k>"] = abort },
    n = { ["<c-c><c-c>"] = submit, ["<c-c><c-k>"] = abort, ZZ = submit, ZQ = abort, q = close },
  })
  if rebase then
    M.rebase(buf, comment)
    return
  end

  vim.wo[win][0].spell = true
  local at = vim.fn.search("^" .. vim.fn.escape(comment, "\\/.*$^~[]") .. "$", "w") - 1
  if at >= 0 then
    insert_help(buf, at, comment, 10, {
      "", "Commands:",
      { "q", "Close" }, { "<c-c><c-c>", "Submit" }, { "<c-c><c-k>", "Abort" }, { "<m-p>", "Previous Message" },
      { "<m-n>", "Next Message" }, { "<m-r>", "Reset Message" },
    })
  end
  write(buf)
  api.nvim_win_set_cursor(win, { 1, 0 })
  local first = api.nvim_buf_get_lines(buf, 0, 2, false)
  if (first[1] or ""):match("^amend! %x+$") then
    header = first
    api.nvim_buf_set_lines(buf, 0, 2, false, {})
  end

  -- Earlier commit messages, with what was typed kept at index 1.
  local footer = api.nvim_buf_line_count(buf) - 1
  local index, typed = 1, { { "" } }
  local function logged(skip, resume)
    async(function()
      local lines = skip >= 0 and git.query({ "log", "--format=%B", "--max-count=1", "--no-merges", "--skip=" .. skip }, { visible = true }) or {}
      if api.nvim_buf_is_valid(buf) then
        resume(lines)
      end
    end)
  end
  local function message()
    local n = api.nvim_buf_line_count(buf)
    return api.nvim_buf_get_lines(buf, 0, math.max(1, n - footer), false)
  end
  local function replace(lines)
    api.nvim_buf_set_lines(buf, 0, #message(), false, #lines > 0 and lines or { "" })
    api.nvim_win_set_cursor(win, { 1, 0 })
  end
  local function step(by)
    typed[index] = message()
    index = math.max(1, index + by)
    if typed[index] then
      replace(typed[index])
    else
      logged(index - 2, replace)
    end
  end
  maps(buf, {
    n = {
      ["<m-p>"] = function()
        step(1)
      end,
      ["<m-n>"] = function()
        step(-1)
      end,
      ["<m-r>"] = function()
        logged(index - 2, replace)
      end,
    },
  })
  if git.state.branch then
    vim.fn.matchadd("NeogitBranch", git.state.branch, 100, -1, { window = win })
  end
  if upstream then
    vim.fn.matchadd("NeogitRemote", upstream, 100, -1, { window = win })
  end
  if diff then
    local V = ui.View
    view = ui.open({
      name = "NeogitDiffView",
      kind = "split",
      context = true,
      maps = { n = { ["{"] = V.previous_header, ["}"] = V.next_header, ["<tab>"] = V.toggle, za = V.toggle, q = V.close } },
      render = function()
        return diff
      end,
    })
    api.nvim_set_current_win(win)
  end
  if vim.fn.prevnonblank(".") ~= vim.fn.line(".") then
    vim.cmd.startinsert()
  end
end

function M.open(file, chan, show_diff)
  async(function()
    open(file, function(code)
      pcall(vim.rpcnotify, chan, "nvim_set_var", "weld_neogit_exit", code)
    end, show_diff)
  end)
end

--- Keys and help of the rebase todo.
function M.rebase(buf, comment)
  local function action(name)
    return function()
      for _ = 0, vim.v.count do
        local words = vim.split(api.nvim_get_current_line(), " ")
        if words[1] == comment then
          table.remove(words, 1)
        end
        if not (words[2] and words[2]:match("%x%x%x%x%x%x%x") and words[1] ~= "Rebase") then
          break
        end
        words[1] = #words[1] == 1 and name:sub(1, 1) or name
        api.nvim_set_current_line(table.concat(words, " "))
        vim.cmd("normal! j")
      end
      write(buf)
    end
  end
  local function insert(line)
    vim.fn.append(vim.fn.line(".") - 1, line)
  end
  local function commit(fn)
    return function()
      local oid = api.nvim_get_current_line():match("%f[%x]%x%x%x%x%x%x%x+")
      if oid then
        fn(oid)
      end
    end
  end
  local views = require("weld.neogit.views")
  maps(buf, {
    n = {
      p = action("pick"), r = action("reword"), e = action("edit"), s = action("squash"), f = action("fixup"),
      x = function()
        async(function()
          local cmd = ask.input("Execute")
          if cmd then
            insert("exec " .. cmd)
          end
        end)
      end,
      d = function()
        local line = api.nvim_get_current_line()
        if not vim.startswith(line, comment .. " ") then
          api.nvim_set_current_line(comment .. " " .. line)
          vim.cmd("normal! j")
        end
      end,
      b = function()
        insert("break")
      end,
      gk = function()
        vim.cmd("silent! move -2")
      end,
      gj = function()
        vim.cmd("silent! move +1")
      end,
      ["<cr>"] = commit(function(oid)
        views.commit(oid, "tab")
      end),
      ["[c"] = commit(function(oid)
        views.scroll_commit(oid, -1)
      end),
      ["]c"] = commit(function(oid)
        views.scroll_commit(oid, 1)
      end),
    },
  })
  local at = vim.fn.search("\\V" .. vim.fn.escape(comment, "\\") .. " Commands:", "w") - 1
  if at >= 0 then
    api.nvim_buf_set_lines(buf, at, -1, true, {})
  end
  insert_help(buf, -1, comment, 10, {
    "Commands:",
    { "p", "pick   = use commit" },
    { "r", "reword = use commit, but edit the commit message" },
    { "e", "edit   = use commit, but stop for amending" },
    { "s", "squash = use commit, but meld into previous commit" },
    { "f", 'fixup  = like "squash", but discard this commit\'s log message' },
    { "x", "exec   = run command (the rest of the line) using shell" },
    { "d", "drop   = remove commit" },
    { "u", "undo last change" },
    { "<c-c><c-c>", "tell Git to make it happen" },
    { "<c-c><c-k>", "tell Git that you changed your mind, i.e. abort" },
    { "gk", "move the commit up" },
    { "gj", "move the commit down" },
    { "<cr>", "show the commit in another buffer" },
    "",
    "These lines can be re-ordered; they are executed from top to bottom.",
    "",
    "If you remove a line here THAT COMMIT WILL BE LOST.",
    "",
    "However, if you remove everything, the rebase will be aborted.",
    "",
  })
  write(buf)
  api.nvim_win_set_cursor(0, { 1, 0 })
end

return M
