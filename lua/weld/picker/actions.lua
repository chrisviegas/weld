-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/actions.lua
local api = vim.api
local U = require("weld.picker.util")

local M = {}

local edit_cmd = {
  edit = "buffer",
  split = "sbuffer",
  vsplit = "vert sbuffer",
  tab = "tab sbuffer",
}

-- Get `vim.v.count1`, but return 1 if in insert mode.
-- In insert mode, you can't really pass a count, so we default to 1
local function count1()
  return vim.fn.mode():sub(1, 1) == "i" and 1 or vim.v.count1
end

function M.jump(picker, _, action)
  -- if we're still in insert mode, stop it and schedule
  -- it to prevent issues with cursor position
  if vim.fn.mode():sub(1, 1) == "i" then
    vim.cmd.stopinsert()
    vim.schedule(function()
      M.jump(picker, _, action)
    end)
    return
  end

  local items = picker:selected({ fallback = true })

  if picker.opts.jump.close then
    picker:close()
  else
    api.nvim_set_current_win(picker.main)
  end

  if #items == 0 then
    return
  end

  local win = api.nvim_get_current_win()

  local current_buf = api.nvim_get_current_buf()
  local current_tab = api.nvim_get_current_tabpage()
  local current_empty = vim.bo[current_buf].buftype == ""
    and vim.bo[current_buf].filetype == ""
    and api.nvim_buf_line_count(current_buf) == 1
    and api.nvim_buf_get_lines(current_buf, 0, -1, false)[1] == ""
    and api.nvim_buf_get_name(current_buf) == ""
  local current_tab_windows = #vim.tbl_filter(function(w)
    return not U.is_float(w)
  end, api.nvim_tabpage_list_wins(current_tab))

  if not current_empty then
    -- save position in jump list
    if picker.opts.jump.jumplist then
      api.nvim_win_call(win, function()
        vim.cmd("normal! m'")
      end)
    end

    -- save position in tag stack
    if picker.opts.jump.tagstack then
      local from = vim.fn.getpos(".")
      from[1] = current_buf
      local tagstack = { { tagname = vim.fn.expand("<cword>"), from = from } }
      vim.fn.settagstack(vim.fn.win_getid(win), { items = tagstack }, "t")
    end
  end

  local cmd = edit_cmd[action.cmd] or edit_cmd.edit

  -- load the buffers
  local first_buf
  for _, item in ipairs(items) do
    local buf = item.buf
    if not buf then
      local path = assert(U.path(item), "Either item.buf or item.file is required")
      buf = vim.fn.bufadd(path)
    end
    vim.bo[buf].buflisted = true
    first_buf = first_buf or buf
  end

  -- find an existing window showing the first buffer in the current tab
  local function find_win()
    if first_buf == current_buf then
      return true
    end
    for _, w in ipairs(vim.fn.win_findbuf(first_buf)) do
      if
        api.nvim_win_get_config(w).relative == ""
        and api.nvim_win_get_tabpage(w) == current_tab
      then
        win = w
        api.nvim_set_current_win(win)
        return true
      end
    end
  end

  -- use an existing window if reuse_win
  if cmd == "buffer" and #items == 1 and picker.opts.jump.reuse_win then
    find_win()
  end

  -- Don't open a new tab if current buffer is empty
  if cmd == "tab sbuffer" and current_empty and current_tab_windows == 1 then
    cmd = "buffer"
  end

  -- open the first buffer
  vim.cmd(("%s %d"):format(cmd, first_buf))
  win = api.nvim_get_current_win()

  -- set the cursor
  local item = items[1]
  local pos = item.pos
  if picker.opts.jump.match then
    -- first match of the pattern on the line
    local line = api.nvim_buf_get_lines(0, pos[1] - 1, pos[1], false)[1] or ""
    local offsets = require("weld.native").load().picker_positions(picker.input.filter.pattern, line, nil, false)
    pos = offsets[1] and { pos[1], offsets[1] - 1 } or pos
  end
  if pos and pos[1] > 0 then
    api.nvim_win_set_cursor(win, { pos[1], pos[2] })
    vim.cmd("norm! zzzv")
  elseif item.search then
    vim.cmd(item.search)
    vim.cmd("noh")
  end

  -- HACK: this should fix folds
  if vim.wo.foldmethod == "expr" then
    vim.schedule(function()
      vim.opt.foldmethod = "expr"
    end)
  end

  if current_empty and api.nvim_buf_is_valid(current_buf) then
    local w = vim.fn.win_findbuf(current_buf)
    if #w == 0 then
      api.nvim_buf_delete(current_buf, { force = true })
    end
  end
end

function M.close(picker)
  picker:norm(function()
    picker:close()
  end)
end

function M.print_path(picker, item)
  local path = item and U.path(item) or picker:dir()
  print(vim.fn.fnamemodify(path, ":p:~"))
end

function M.cancel(picker)
  picker:norm(function()
    picker.main = picker:filter().current_win
    picker:close()
  end)
end

M.confirm = M.jump -- default confirm action

M.split = { action = "confirm", cmd = "split" }
M.vsplit = { action = "confirm", cmd = "vsplit" }
M.tab = { action = "confirm", cmd = "tab" }
M.edit_split = M.split
M.edit_vsplit = M.vsplit

function M.layout(picker, _, action)
  local layout = require("weld.picker.config").layout({ layout = action.layout })
  picker:set_layout(layout)
  -- Adjust some options for split layouts
  if (layout.layout.position or "float") ~= "float" then
    picker.opts.auto_close = false
    picker.opts.jump.close = false
    picker:toggle("preview", { enable = false })
    picker.list.win:focus()
  end
end

M.layout_top = { action = "layout", layout = "top" }
M.layout_bottom = { action = "layout", layout = "bottom" }
M.layout_left = { action = "layout", layout = "left" }
M.layout_right = { action = "layout", layout = "right" }

function M.toggle_maximize(picker)
  if picker.docked then
    picker:set_layout(picker.docked)
    picker.docked = nil
  elseif picker.layout.split then -- a split becomes the page, and goes back to its place
    picker.docked = picker.resolved_layout
    local hidden = vim.deepcopy(picker.docked.hidden)
    picker:set_layout(require("weld.picker.config").layout({ layout = { preset = "default", hidden = hidden } }))
    picker:focus()
  else
    picker.layout:maximize()
  end
end

function M.insert(picker, _, action)
  if action.expr then
    local value = ""
    api.nvim_buf_call(picker.input.filter.current_buf, function()
      value = action.expr == "line" and api.nvim_get_current_line() or vim.fn.expand(action.expr)
    end)
    api.nvim_win_call(picker.input.win.win, function()
      api.nvim_put({ value }, "c", true, true)
    end)
  end
end
M.insert_cword = { action = "insert", expr = "<cword>" }
M.insert_cWORD = { action = "insert", expr = "<cWORD>" }
M.insert_filename = { action = "insert", expr = "%" }
M.insert_file = { action = "insert", expr = "<cfile>" }
M.insert_line = { action = "insert", expr = "line" }
M.insert_file_full = { action = "insert", expr = "<cfile>:p" }
M.insert_alt = { action = "insert", expr = "#" }

function M.toggle_preview(picker)
  picker:toggle("preview")
end

for _, toggle in ipairs(require("weld.picker.config").toggles) do
  M["toggle_" .. toggle.name] = function(picker)
    picker.opts[toggle.name] = not picker.opts[toggle.name]
    picker:refresh()
  end
end

-- Switch between the project root and the working directory.
function M.toggle_cwd(picker)
  local root = require("weld.root").get({ buf = picker.input.filter.current_buf })
  local cwd = vim.fs.normalize(vim.uv.cwd() or ".")
  picker:set_cwd(picker:cwd() == root and cwd or root)
  picker:refresh()
end

-- Label the visible rows and move to the chosen one.
function M.flash(picker)
  require("weld.flash").jump({
    pattern = "^",
    label = { after = { 0, 0 } },
    search = {
      mode = "search",
      exclude = {
        function(win)
          return vim.bo[api.nvim_win_get_buf(win)].filetype ~= "weld_picker_results"
        end,
      },
    },
    action = function(match)
      picker.list:move(picker.list:row2idx(match.pos[1]), true, true)
    end,
  })
end

function M.tcd(_, item)
  if item then
    vim.cmd.tcd(U.dir(item))
  end
end

function M.picker(picker, item, action)
  if not item then
    return
  end
  local source = action.source or "files"
  local open = require("weld.picker.session").get(source)
  if open then
    open:close()
  end
  require("weld.picker")[source]({
    cwd = U.dir(item),
    filter = {
      cwd = source == "recent" and U.dir(item) or nil,
    },
    on_show = function()
      picker:close()
    end,
  })
end

M.picker_files = { action = "picker", source = "files" }
M.picker_recent = { action = "picker", source = "recent" }
M.picker_grep = { action = "picker", source = "grep" }

function M.picker_explorer(picker, item)
  picker:close()
  if item then
    vim.schedule(function()
      require("weld.explorer").open({ root = U.dir(item) })
    end)
  end
end

function M.pick_win(picker, item, action)
  if not picker.layout.split then
    picker.layout:hide()
  end
  local win = U.pick_win(picker.main)
  if not win then
    if not picker.layout.split then
      picker.layout:unhide()
    end
    return true
  end
  picker.main = win
  if not picker.layout.split then
    vim.defer_fn(function()
      if not picker.closed then
        picker.layout:unhide()
      end
    end, 100)
  end
end

function M.bufdelete(picker)
  picker.preview:reset()
  local non_buf_delete_requested = false
  for _, item in ipairs(picker:selected({ fallback = true })) do
    if item.buf then
      require("weld.bufs").delete(item.buf)
    else
      non_buf_delete_requested = true
    end
  end
  if non_buf_delete_requested then
    U.warn("Only open buffers can be deleted")
  end
  picker:refresh()
end

function M.mark_delete(picker)
  local selected = picker:selected({ fallback = true })
  for _, item in ipairs(selected) do
    if item.label then
      if item.buf then
        api.nvim_buf_del_mark(item.buf, item.label)
      else
        api.nvim_del_mark(item.label)
      end
    end
  end
  picker:refresh()
end

function M.git_stage(picker)
  local items = picker:selected({ fallback = true })
  local first = items[1]
  if not first or not (first.status or (first.diff and first.staged ~= nil)) then
    U.error("Can't stage/unstage this change")
    return
  end

  local done = 0
  for _, item in ipairs(items) do
    local opts = { cwd = item.cwd }
    local cmd
    if item.diff and item.staged ~= nil then
      opts.input = item.diff
      cmd = { "git", "apply", "--cached", item.staged and "--reverse" or nil }
    elseif item.status then
      cmd = item.status:sub(2) == " " and { "git", "restore", "--staged", item.file } or { "git", "add", item.file }
    else
      U.error("Can't stage/unstage this change")
      return
    end
    U.cmd(cmd, function()
      done = done + 1
      if done == #items then
        picker:refresh()
      end
    end, opts)
  end
end

function M.git_restore(picker)
  local items = picker:selected({ fallback = true })
  if #items == 0 then
    return
  end

  local first = items[1]
  if not first or not (first.status or (first.diff and first.staged ~= nil)) then
    U.warn("Can't restore this change")
    return
  end

  -- Confirm before discarding changes
  local files = vim.tbl_map(function(item)
    return U.path(item)
  end, items)
  local msg = #items == 1 and ("Discard changes to `%s`?"):format(files[1])
    or ("Discard changes to %d files?"):format(#items)

  U.confirm(msg, function()
    local done = 0
    for _, item in ipairs(items) do
      local cmd
      local opts = { cwd = item.cwd }

      if item.diff and item.staged ~= nil then
        opts.input = item.diff
        if item.staged then
          cmd = { "git", "apply", "--reverse", "--cached" }
        else
          cmd = { "git", "apply", "--reverse" }
        end
      elseif item.status then
        cmd = { "git", "restore", item.file }
      else
        U.error("Can't restore this change")
        return
      end

      U.cmd(cmd, function()
        done = done + 1
        if done == #items then
          vim.schedule(function()
            picker:refresh()
            vim.cmd.startinsert()
            vim.cmd.checktime()
          end)
        end
      end, opts)
    end
  end)
end

function M.git_stash_apply(_, item)
  if not item then
    return
  end
  local cmd = { "git", "stash", "apply", item.stash }
  U.cmd(cmd, function()
    U.info("Stash applied: `" .. item.stash .. "`")
  end, { cwd = item.cwd })
end

function M.git_checkout(picker, item)
  picker:close()
  if item then
    local what = item.branch or item.commit
    if not what then
      U.warn("No branch or commit found")
      return
    end
    local cmd = { "git", "checkout", what }
    local remote_branch = what:match("^remotes/[^/]+/(.+)$")
    if remote_branch then
      cmd = { "git", "checkout", "-b", remote_branch, what }
    end
    if item.file then
      vim.list_extend(cmd, { "--", item.file })
    end
    U.cmd(cmd, function()
      U.info("Checkout " .. what)
      vim.cmd.checktime()
    end, { cwd = item.cwd })
  end
end

local function setqflist(items)
  local qf = {}
  for _, item in ipairs(items) do
    qf[#qf + 1] = {
      filename = U.path(item),
      bufnr = item.buf,
      lnum = item.pos and item.pos[1] or 1,
      col = item.pos and item.pos[2] + 1 or 1,
      end_lnum = item.end_pos and item.end_pos[1] or nil,
      end_col = item.end_pos and item.end_pos[2] + 1 or nil,
      text = item.line or item.comment or item.label or item.name or item.detail or item.text,
      pattern = item.search,
      type = ({ "E", "W", "I", "N" })[item.severity],
      valid = true,
    }
  end
  vim.fn.setqflist(qf)
  vim.cmd("botright copen")
end

-- Send selected or all items to the quickfix list.
function M.qflist(picker)
  picker:close()
  local sel = picker:selected()
  local items = #sel > 0 and sel or picker:items()
  setqflist(items)
end

-- Same, in the trouble list; the quickfix list when that module is missing.
function M.trouble_open(picker)
  local ok, trouble = pcall(require, "weld.trouble")
  if not (ok and trouble.open_items) then
    return M.qflist(picker)
  end
  local sel = picker:selected()
  local items = vim.tbl_map(function(item)
    return {
      filename = U.path(item),
      bufnr = item.buf,
      lnum = item.pos and item.pos[1] or 1,
      col = item.pos and item.pos[2] + 1 or 1,
      text = item.line or item.comment or item.text,
      severity = item.severity,
    }
  end, #sel > 0 and sel or picker:items())
  picker:close()
  trouble.open_items(items)
end

function M.yank(picker, item, action)
  if item then
    local reg = action.reg or vim.v.register
    local value = item[action.field] or item.data or item.text
    vim.fn.setreg(reg, value)
    if action.notify ~= false then
      local buf = item.buf or api.nvim_win_get_buf(picker.main)
      local ft = vim.bo[buf].filetype
      U.info(("Yanked to register `%s`:\n```%s\n%s\n```"):format(reg, ft, value))
    end
  end
end
M.copy = M.yank

function M.paste(picker, item, action)
  picker:close()
  if item then
    local value = item[action.field] or item.data or item.text
    api.nvim_paste(value, true, -1)
    if picker.input.mode == "i" then
      vim.schedule(function()
        vim.cmd.startinsert({ bang = true })
      end)
    end
  end
end
M.put = M.paste

function M.history_back(picker)
  picker:hist()
end

function M.history_forward(picker)
  picker:hist(true)
end

-- Toggles the selection of the current item,
-- and moves the cursor to the next item.
function M.select_and_next(picker)
  picker.list:select()
  picker.list:move(count1())
end

-- Toggles the selection of the current item,
-- and moves the cursor to the prev item.
function M.select_and_prev(picker)
  picker.list:select()
  picker.list:move(-count1())
end

-- Selects all items in the list.
-- Or clears the selection if all items are selected.
function M.select_all(picker)
  picker.list:select_all()
end

function M.cmd(picker, item)
  picker:close()
  if item and item.cmd then
    vim.schedule(function()
      api.nvim_input(":")
      vim.schedule(function()
        vim.fn.setcmdline(item.cmd)
      end)
    end)
  end
end

function M.search(picker, item)
  picker:close()
  if item then
    api.nvim_input("/")
    vim.schedule(function()
      vim.fn.setcmdline(item.text)
    end)
  end
end

-- Go to a project: restore its session, or pick one of its files.
function M.load_session(picker, item)
  picker:close()
  if not item then
    return
  end
  vim.fn.chdir(item.file)
  if not require("weld.sessions").load({ cwd = item.file }) then
    require("weld.picker").files()
  end
end

function M.help(picker, item, action)
  if item then
    picker:close()
    local mods = action.cmd == "vsplit" and "vert " or action.cmd == "tab" and "tab " or ""
    vim.cmd(mods .. "help " .. item.text)
  end
end

function M.toggle_help_input(picker)
  picker.input.win:toggle_help()
end

function M.toggle_help_list(picker)
  picker.list.win:toggle_help()
end

function M.preview_scroll_down(picker)
  if picker.preview.win:valid() then
    picker.preview.win:scroll()
  end
end

function M.preview_scroll_up(picker)
  if picker.preview.win:valid() then
    picker.preview.win:scroll(true)
  end
end

function M.inspect(_, item)
  U.info("```lua\n" .. vim.inspect(item) .. "\n```")
end

function M.toggle_live(picker)
  if not picker.opts.supports_live then
    U.warn("Live search is not supported for `" .. picker.title .. "`")
    return
  end
  picker.opts.live = not picker.opts.live
  picker.input:set()
  picker.input:update()
end

function M.toggle_focus(picker)
  if api.nvim_get_current_win() == picker.input.win.win then
    picker:focus("list", { show = true })
  else
    picker:focus("input", { show = true })
  end
end

function M.cycle_win(picker)
  local wins = { picker.input.win.win, picker.preview.win.win, picker.list.win.win }
  wins = vim.tbl_filter(api.nvim_win_is_valid, vim.tbl_values(wins))
  local win = api.nvim_get_current_win()
  local idx = 1
  for i, w in ipairs(wins) do
    if w == win then
      idx = i
      break
    end
  end
  win = wins[idx % #wins + 1] -- cycle
  api.nvim_set_current_win(win)
end

function M.focus_input(picker)
  picker:focus("input", { show = true })
end

function M.item_action(picker, item, action)
  if item.action then
    picker:norm(function()
      picker:close()
      item.action(picker, item, action)
    end)
  end
end

function M.list_top(picker)
  picker.list:move(1, true)
end

function M.list_bottom(picker)
  picker.list:move(picker.list:count(), true)
end

function M.list_down(picker)
  picker.list:move(count1())
end

function M.list_up(picker)
  picker.list:move(-count1())
end

function M.list_scroll_top(picker)
  local cursor = picker.list.cursor
  picker.list:view(cursor, cursor)
end

function M.list_scroll_bottom(picker)
  local cursor = picker.list.cursor
  picker.list:view(cursor, picker.list.cursor - picker.list:height() + 1)
end

function M.list_scroll_center(picker)
  local cursor = picker.list.cursor
  picker.list:view(cursor, picker.list.cursor - math.ceil(picker.list:height() / 2) + 1)
end

function M.list_scroll_down(picker)
  picker.list:scroll(picker.list.state.scroll)
end

function M.list_scroll_up(picker)
  picker.list:scroll(-picker.list.state.scroll)
end

return M
