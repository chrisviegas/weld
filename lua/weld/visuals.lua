-- Live hex + Tailwind color swatches (mini.hipatterns parity) + clean Markdown extmark polish (render-markdown.nvim parity).
local M = {}

local api = vim.api
local fn = vim.fn

local NS_HEX = api.nvim_create_namespace("weld_visuals_hex")
local NS_MD = api.nvim_create_namespace("weld_visuals_md")
local AUGROUP = api.nvim_create_augroup("WeldVisuals", { clear = true })

local MAX_LINE_LEN = 1000
local DEBOUNCE_MS = 80

local HEADING_ICONS = { "󰉫 ", "󰉬 ", "󰉭 ", "󰉮 ", "󰉯 ", "󰉰 " }

local EXCLUDED_FILETYPES = {
  weld_dashboard = true,
  weld_explorer = true,
  weld_trouble = true,
  weld_harpoon = true,
  help = true,
  qf = true,
  terminal = true,
}

local enabled = true
local setup_done = false
local hex_hl_cache = {}
local pending_bufs = {}
local debounce_timer = nil

local function hex_to_rgb(hex)
  local r, g, b = hex:match("^#(%x%x)(%x%x)(%x%x)$")
  if not r then
    return 0, 0, 0
  end
  return tonumber(r, 16), tonumber(g, 16), tonumber(b, 16)
end

local function rgb_to_hex(r, g, b)
  local function clamp(v)
    return math.max(0, math.min(255, math.floor(v + 0.5)))
  end
  return string.format("#%02x%02x%02x", clamp(r), clamp(g), clamp(b))
end

local function blend(fg, bg, alpha)
  local fr, fg_c, fb = hex_to_rgb(fg)
  local br, bg_c, bb = hex_to_rgb(bg)
  return rgb_to_hex(
    alpha * fr + (1 - alpha) * br,
    alpha * fg_c + (1 - alpha) * bg_c,
    alpha * fb + (1 - alpha) * bb
  )
end

local function get_palette()
  local ok, theme = pcall(require, "weld.theme")
  if ok and type(theme.palette) == "function" then
    return theme.palette()
  end
  return {
    accent = "#6e94b2",
    foreground = "#cdcdcd",
    background = "#141415",
    color1 = "#d8647e",
    color2 = "#7fa563",
    color3 = "#f3be7c",
    color4 = "#6e94b2",
    color5 = "#bb9dbd",
    color6 = "#aeaed1",
    color8 = "#606079",
  }
end

local function refresh_highlights()
  hex_hl_cache = {}
  local p = get_palette()
  local bg = p.background or "#141415"
  local fg = p.foreground or "#cdcdcd"
  local is_light = vim.o.background == "light"
  local alpha = is_light and 0.12 or 0.16

  local heading_colors = {
    p.accent or p.color4 or "#6e94b2",
    p.color2 or "#7fa563",
    p.color3 or "#f3be7c",
    p.color5 or "#bb9dbd",
    p.color6 or "#aeaed1",
    p.color1 or "#d8647e",
  }

  for level, color in ipairs(heading_colors) do
    api.nvim_set_hl(0, "WeldMdH" .. level, {
      fg = color,
      bg = blend(color, bg, alpha),
      bold = true,
    })
    api.nvim_set_hl(0, "WeldMdH" .. level .. "Icon", {
      fg = color,
      bg = blend(color, bg, alpha),
      bold = true,
    })
  end

  api.nvim_set_hl(0, "WeldMdCodeBg", {
    bg = blend(fg, bg, is_light and 0.05 or 0.07),
  })
  api.nvim_set_hl(0, "WeldMdCodeFence", {
    fg = p.color8 or "#606079",
    bg = blend(fg, bg, is_light and 0.05 or 0.07),
  })
end

local function hl_for_hex(hex)
  if type(hex) ~= "string" then
    return nil
  end
  local digits = hex:match("^#?(%x%x%x%x%x%x)$")
  if not digits then
    return nil
  end
  local hex_lower = digits:lower()
  local hl = hex_hl_cache[hex_lower]
  if hl then
    return hl
  end
  hl = "WeldHex_" .. hex_lower
  api.nvim_set_hl(0, hl, { fg = "#" .. hex_lower })
  hex_hl_cache[hex_lower] = hl
  return hl
end

local function is_valid_normal_buf(buf)
  if not buf or not api.nvim_buf_is_valid(buf) or not api.nvim_buf_is_loaded(buf) then
    return false
  end
  if vim.bo[buf].buftype ~= "" then
    return false
  end
  local ft = vim.bo[buf].filetype
  if EXCLUDED_FILETYPES[ft] or vim.startswith(ft, "weld_picker_") or vim.startswith(ft, "weld_replace_") then
    return false
  end
  return true
end

local function get_visible_range(buf)
  local line_count = api.nvim_buf_line_count(buf)
  if line_count == 0 then
    return 1, 0
  end

  local min_row, max_row = nil, nil
  for _, win in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_is_valid(win) and api.nvim_win_get_buf(win) == buf then
      local top = fn.line("w0", win)
      local bot = fn.line("w$", win)
      if top > 0 and bot >= top then
        min_row = min_row and math.min(min_row, top) or top
        max_row = max_row and math.max(max_row, bot) or bot
      end
    end
  end

  if not min_row then
    return 1, math.min(line_count, 200)
  end
  return math.max(1, min_row), math.min(line_count, max_row)
end

local function render_colors(buf, start_lnum, end_lnum)
  api.nvim_buf_clear_namespace(buf, NS_HEX, 0, -1)
  if not enabled or end_lnum < start_lnum then
    return
  end

  local lines = api.nvim_buf_get_lines(buf, start_lnum - 1, end_lnum, false)
  if #lines == 0 then
    return
  end

  local scan_lines = {}
  for idx, line in ipairs(lines) do
    scan_lines[idx] = (#line <= MAX_LINE_LEN) and line or ""
  end

  local ok_bridge, bridge = pcall(require, "weld.bridge")
  if ok_bridge and type(bridge.scan_colors) == "function" then
    local ok_scan, spans = pcall(bridge.scan_colors, scan_lines)
    if ok_scan and type(spans) == "table" then
      for _, span in ipairs(spans) do
        local rel_line = span.line
        local col = span.col
        local hl = hl_for_hex(span.hex)
        if type(rel_line) == "number" and type(col) == "number" and hl then
          local line_str = lines[rel_line + 1]
          if line_str and col >= 0 and col <= #line_str then
            local row = start_lnum - 1 + rel_line
            pcall(api.nvim_buf_set_extmark, buf, NS_HEX, row, col, {
              virt_text = { { "■ ", hl } },
              virt_text_pos = "inline",
              hl_mode = "combine",
            })
          end
        end
      end
      return
    end
  end

  -- Fallback Lua hex scanner when native bridge.scan_colors is not yet available
  for idx, line in ipairs(lines) do
    if #line <= MAX_LINE_LEN and line:find("#", 1, true) then
      local row = start_lnum + idx - 2
      local pos = 1
      while true do
        local s, e, hex = line:find("#(%x%x%x%x%x%x)", pos)
        if not s then
          break
        end
        local prev_ch = s > 1 and line:sub(s - 1, s - 1) or ""
        local next_ch = e < #line and line:sub(e + 1, e + 1) or ""
        if not prev_ch:match("[%w]") and not next_ch:match("%x") then
          local hl = hl_for_hex(hex)
          if hl then
            api.nvim_buf_set_extmark(buf, NS_HEX, row, s - 1, {
              virt_text = { { "■ ", hl } },
              virt_text_pos = "inline",
              hl_mode = "combine",
            })
          end
        end
        pos = e + 1
      end
    end
  end
end

local function render_markdown(buf, start_lnum, end_lnum, explicit_cursor_row)
  api.nvim_buf_clear_namespace(buf, NS_MD, 0, -1)
  if not enabled or vim.bo[buf].filetype ~= "markdown" or end_lnum < start_lnum then
    return
  end

  local win = fn.bufwinid(buf)
  local has_win = win ~= -1 and api.nvim_win_is_valid(win)
  local can_conceal = has_win and (vim.wo[win].conceallevel > 0)
  local rule_width = 60
  if has_win then
    local win_w = api.nvim_win_get_width(win)
    local info = fn.getwininfo(win)[1]
    local textoff = (info and info.textoff) or 0
    rule_width = math.max(10, win_w - textoff)
  end

  local cursor_row = explicit_cursor_row
  if cursor_row == nil and api.nvim_get_current_buf() == buf then
    cursor_row = api.nvim_win_get_cursor(0)[1] - 1
  end

  -- Scan from line 1 to end_lnum to track fenced code block state accurately
  local all_lines = api.nvim_buf_get_lines(buf, 0, end_lnum, false)
  local in_fence = false
  local fence_char = nil

  for lnum = 1, #all_lines do
    local line = all_lines[lnum]
    local row = lnum - 1
    local visible = lnum >= start_lnum

    local fence = line:match("^%s*(```+)") or line:match("^%s*(~~~+)")
    if fence then
      local ch = fence:sub(1, 1)
      if not in_fence then
        in_fence = true
        fence_char = ch
      elseif ch == fence_char then
        in_fence = false
        fence_char = nil
      end
      if visible then
        api.nvim_buf_set_extmark(buf, NS_MD, row, 0, {
          line_hl_group = "WeldMdCodeFence",
        })
      end
    elseif in_fence then
      if visible then
        api.nvim_buf_set_extmark(buf, NS_MD, row, 0, {
          line_hl_group = "WeldMdCodeBg",
        })
      end
    elseif visible and #line <= MAX_LINE_LEN then
      -- Headings (# .. ######)
      local hashes, spaces = line:match("^(#+)(%s+)")
      if hashes and #hashes <= 6 then
        local level = #hashes
        if can_conceal and row ~= cursor_row then
          api.nvim_buf_set_extmark(buf, NS_MD, row, 0, {
            end_row = row,
            end_col = #hashes + #spaces,
            conceal = "",
            virt_text = { { HEADING_ICONS[level], "WeldMdH" .. level .. "Icon" } },
            virt_text_pos = "inline",
            line_hl_group = "WeldMdH" .. level,
          })
        else
          api.nvim_buf_set_extmark(buf, NS_MD, row, 0, {
            line_hl_group = "WeldMdH" .. level,
          })
        end
      elseif can_conceal and row ~= cursor_row then
        -- Horizontal rule (--- / *** / ___)
        if line:match("^%s*%-%-%-+%s*$") or line:match("^%s*%*%*%*+%s*$") or line:match("^%s*___+%s*$") then
          api.nvim_buf_set_extmark(buf, NS_MD, row, 0, {
            end_row = row,
            end_col = #line,
            conceal = "",
            virt_text = { { string.rep("─", rule_width), "WinSeparator" } },
            virt_text_pos = "overlay",
          })
        else
          -- Task checkboxes: - [ ] / - [x] / - [X]
          local indent, _, state_char = line:match("^(%s*)([-*+])%s+%[([ xX])%]")
          if indent and state_char then
            local col_start = #indent
            local col_end = line:find("%]", col_start + 1)
            local checked = state_char ~= " "
            api.nvim_buf_set_extmark(buf, NS_MD, row, col_start, {
              end_row = row,
              end_col = col_end,
              conceal = "",
              virt_text = {
                { checked and "󰱒" or "󰄱", checked and "@diff.plus" or "Comment" },
              },
              virt_text_pos = "inline",
            })
          else
            -- Unordered list bullets: - item / * item
            local b_indent, _ = line:match("^(%s*)([-*])%s+")
            if b_indent then
              local col_start = #b_indent
              api.nvim_buf_set_extmark(buf, NS_MD, row, col_start, {
                end_row = row,
                end_col = col_start + 1,
                conceal = "",
                virt_text = { { "•", "WeldPickerPrompt" } },
                virt_text_pos = "inline",
              })
            end
          end
        end
      end
    end
  end
end

function M.refresh(buf, cursor_row)
  buf = buf or api.nvim_get_current_buf()
  if not is_valid_normal_buf(buf) then
    if buf and api.nvim_buf_is_valid(buf) then
      api.nvim_buf_clear_namespace(buf, NS_HEX, 0, -1)
      api.nvim_buf_clear_namespace(buf, NS_MD, 0, -1)
    end
    return
  end

  if not enabled then
    api.nvim_buf_clear_namespace(buf, NS_HEX, 0, -1)
    api.nvim_buf_clear_namespace(buf, NS_MD, 0, -1)
    return
  end

  local start_lnum, end_lnum = get_visible_range(buf)
  render_colors(buf, start_lnum, end_lnum)
  if vim.bo[buf].filetype == "markdown" then
    render_markdown(buf, start_lnum, end_lnum, cursor_row)
  else
    api.nvim_buf_clear_namespace(buf, NS_MD, 0, -1)
  end
end

local function schedule_refresh(buf)
  buf = buf or api.nvim_get_current_buf()
  pending_bufs[buf] = true
  if not debounce_timer then
    debounce_timer = vim.uv.new_timer()
  end
  if debounce_timer:is_closing() then
    return
  end
  debounce_timer:stop()
  debounce_timer:start(DEBOUNCE_MS, 0, function()
    vim.schedule(function()
      local batch = pending_bufs
      pending_bufs = {}
      for b in pairs(batch) do
        if api.nvim_buf_is_valid(b) then
          M.refresh(b)
        end
      end
    end)
  end)
end

local function refresh_all_visible()
  local seen = {}
  for _, win in ipairs(api.nvim_list_wins()) do
    if api.nvim_win_is_valid(win) then
      local buf = api.nvim_win_get_buf(win)
      if not seen[buf] then
        seen[buf] = true
        M.refresh(buf)
      end
    end
  end
end

function M.toggle()
  enabled = not enabled
  refresh_all_visible()
  vim.notify(
    "Visuals " .. (enabled and "enabled" or "disabled"),
    vim.log.levels.INFO,
    { title = "weld.visuals" }
  )
  return enabled
end

function M.setup()
  refresh_highlights()
  if setup_done then
    refresh_all_visible()
    return M
  end
  setup_done = true

  api.nvim_create_autocmd("ColorScheme", {
    group = AUGROUP,
    callback = function()
      refresh_highlights()
      refresh_all_visible()
    end,
  })

  api.nvim_create_autocmd({ "BufEnter", "FileType" }, {
    group = AUGROUP,
    callback = function(ev)
      M.refresh(ev.buf)
    end,
  })

  api.nvim_create_autocmd({ "WinScrolled", "TextChanged", "InsertLeave" }, {
    group = AUGROUP,
    callback = function(ev)
      schedule_refresh(ev.buf)
    end,
  })

  api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI", "InsertEnter" }, {
    group = AUGROUP,
    callback = function(ev)
      if vim.bo[ev.buf].filetype == "markdown" then
        local crow = api.nvim_get_current_buf() == ev.buf and (api.nvim_win_get_cursor(0)[1] - 1) or nil
        M.refresh(ev.buf, crow)
      end
    end,
  })

  api.nvim_create_autocmd("OptionSet", {
    group = AUGROUP,
    pattern = "conceallevel",
    callback = function()
      local buf = api.nvim_get_current_buf()
      if vim.bo[buf].filetype == "markdown" then
        M.refresh(buf)
      end
    end,
  })

  api.nvim_create_autocmd("BufWipeout", {
    group = AUGROUP,
    callback = function(ev)
      pending_bufs[ev.buf] = nil
    end,
  })

  api.nvim_create_autocmd("VimLeavePre", {
    group = AUGROUP,
    callback = function()
      if debounce_timer and not debounce_timer:is_closing() then
        debounce_timer:stop()
        debounce_timer:close()
      end
      debounce_timer = nil
    end,
  })

  api.nvim_create_user_command("WeldVisualsToggle", function()
    M.toggle()
  end, { desc = "Toggle hex color swatches and markdown visual polish" })

  refresh_all_visible()

  return M
end

return M
