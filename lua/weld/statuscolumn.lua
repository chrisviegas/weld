-- Derived from snacks.nvim (Apache-2.0, folke): statuscolumn
-- Marks and signs on the left, the line number, closed folds and git signs on the right.
local M = {}

local api = vim.api

-- Neovim has no public way to ask for the fold that starts at a line of another window.
local ffi = require("ffi")
-- pcall: redefining the types fails when the module is loaded again.
pcall(ffi.cdef, [[
  typedef struct {} Error;
  typedef struct {} win_T;
  typedef struct {
    int start;
    int level;
    int llevel;
    int lines;
  } foldinfo_T;
  foldinfo_T fold_info(win_T* wp, int lnum);
  win_T *find_window_by_handle(int Window, Error *err);
]])

local sign_cache = {} -- by window, for one redraw

--- Signs {type, text, hl, priority} by line, of the lines from `top` to `bottom` (zero-based).
local function find_signs(buf, top, bottom)
  local signs = {}
  local function add(lnum, sign)
    signs[lnum] = signs[lnum] or {}
    local current = signs[lnum][sign.type]
    if not current or sign.priority > current.priority then
      signs[lnum][sign.type] = sign
    end
  end
  for _, mark in ipairs(api.nvim_buf_get_extmarks(buf, -1, { top, 0 }, { bottom, -1 }, { details = true, type = "sign" })) do
    local d = mark[4]
    local name = d.sign_hl_group or ""
    if not d.invalid then
      add(mark[2] + 1, {
        type = (name:find("GitSign") or name:find("MiniDiffSign")) and "git" or "sign",
        text = d.sign_text,
        hl = d.sign_hl_group,
        priority = d.priority,
      })
    end
  end
  for _, mark in ipairs(vim.list_extend(vim.fn.getmarklist(buf), vim.fn.getmarklist())) do
    if mark.pos[1] == buf and mark.mark:match("[a-zA-Z]") then
      add(mark.pos[2], { type = "mark", text = mark.mark:sub(2), hl = "SnacksStatusColumnMark", priority = 0 })
    end
  end
  return signs
end

local function closed_fold(win, lnum)
  local wp = ffi.C.find_window_by_handle(win, ffi.new("Error"))
  if wp ~= nil and ffi.C.fold_info(wp, lnum).lines > 0 then
    return { text = vim.opt.fillchars:get().foldclose or "", hl = "Folded" }
  end
end

local function icon(sign)
  if not sign then
    return "  "
  end
  local text = vim.fn.strcharpart(sign.text or "", 0, 2)
  text = (text .. (" "):rep(2 - vim.fn.strchars(text))):gsub("%%", "%%%%")
  return sign.hl and ("%#" .. sign.hl .. "#" .. text .. "%*") or text
end

function M.render()
  local win = vim.g.statusline_winid
  local wo, lnum, virtnum = vim.wo[win], vim.v.lnum, vim.v.virtnum
  local nu, rnu = wo.number, wo.relativenumber
  local show_signs = virtnum == 0 and wo.signcolumn ~= "no"
  local show_folds = virtnum == 0 and wo.foldcolumn ~= "0"
  if not (show_signs or nu or rnu) then
    return ""
  end
  local left, middle, right = "", "", ""
  if (nu or rnu) and virtnum == 0 then
    middle = "%=" .. ((rnu and not (nu and vim.v.relnum == 0)) and vim.v.relnum or lnum) .. " "
  end
  if show_signs or show_folds then
    sign_cache[win] = sign_cache[win] or find_signs(api.nvim_win_get_buf(win), 0, -1)
    local signs = sign_cache[win][lnum] or {}
    left = icon(signs.mark or (show_signs and signs.sign))
    right = icon(closed_fold(win, lnum) or signs.git)
  end
  return "%@v:lua.require'weld.statuscolumn'.click_fold@" .. left .. middle .. right .. "%T"
end

function M.click_fold()
  local pos = vim.fn.getmousepos()
  api.nvim_win_set_cursor(pos.winid, { pos.line, 1 })
  api.nvim_win_call(pos.winid, function()
    if vim.fn.foldlevel(pos.line) > 0 then
      vim.cmd("normal! za")
    end
  end)
end

function M.setup()
  local function highlight()
    api.nvim_set_hl(0, "SnacksStatusColumnMark", { link = "DiagnosticHint", default = true })
  end
  highlight()
  api.nvim_create_autocmd("ColorScheme", {
    group = api.nvim_create_augroup("WeldStatuscolumn", { clear = true }),
    callback = highlight,
  })
  api.nvim_set_decoration_provider(api.nvim_create_namespace("weld_statuscolumn"), {
    on_start = function()
      sign_cache = {}
    end,
    on_win = function(_, win, buf, top, bottom)
      sign_cache[win] = find_signs(buf, top, bottom + 1)
      return false
    end,
  })
  vim.o.statuscolumn = "%!v:lua.require('weld.statuscolumn').render()"
end

return M
