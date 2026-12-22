-- Derived from render-markdown.nvim (MIT, Vlad): `:RenderMarkdown debug` and `:RenderMarkdown config`.
local M = {}

local function text_of(text)
  local chars = vim.fn.split(text, "\\zs")
  local same = #chars > 9 and text == chars[1]:rep(#chars)
  return same and ("rep(%s, %d)"):format(chars[1], #chars) or text
end

local function highlight(hl)
  return ((type(hl) == "table" and table.concat(hl, "+") or hl):gsub("RenderMarkdown", "Rm"))
end

local function line_of(line)
  return "[" .. table.concat(vim.tbl_map(function(chunk)
    return ("(%s, %s)"):format(text_of(chunk[1]), highlight(chunk[2]))
  end, line), ", ") .. "]"
end

local function lines_of(lines)
  return "{" .. table.concat(vim.tbl_map(line_of, lines), ", ") .. "}"
end

local FIELDS = {
  { "conceal", vim.inspect },
  { "conceal_lines", vim.inspect },
  { "virt_text", line_of },
  { "virt_text_pos", tostring },
  { "virt_text_win_col", vim.inspect },
  { "virt_text_repeat_linebreak", vim.inspect },
  { "virt_lines", lines_of },
  { "virt_lines_above", vim.inspect },
  { "hl_group", highlight },
  { "hl_eol", vim.inspect },
  { "hl_mode", tostring },
  { "priority", tostring },
}

local function range(from, to)
  return to and ("%d -> %d"):format(from, to) or tostring(from)
end

local function describe(mark)
  local opts = mark.opts
  -- lines that stand in for hidden rows are made after the other marks: they have no element of their own
  local lines = {
    ("="):rep(vim.o.columns - 1),
    "modes: " .. (mark.element == nil and "nil" or "false"),
    "conceal: " .. vim.inspect(mark.element == nil or mark.element),
    "row: " .. range(mark.row, opts.end_row),
    "column: " .. range(mark.col, opts.end_col),
    "replace: " .. lines_of(mark.replace or {}),
  }
  for _, field in ipairs(FIELDS) do
    local value = opts[field[1]]
    if value ~= nil then
      lines[#lines + 1] = ("  %s: %s"):format(field[1], field[2](value))
    end
  end
  return table.concat(lines, "\n")
end

local function order(mark)
  local opts = mark.opts
  local virtual = opts.virt_lines and (opts.virt_lines_above and -0.5 or 0.5) or 0
  local col = opts.virt_text_win_col or 0
  return {
    mark.row + virtual,
    (opts.end_row or mark.row) + virtual,
    math.max(mark.col, col),
    math.max(opts.end_col or mark.col, col),
  }
end

--- Print the marks on the cursor line.
function M.show(marks)
  local row = vim.api.nvim_win_get_cursor(0)[1] - 1
  local here = vim.tbl_filter(function(mark)
    return mark.row <= row and (mark.last or mark.row) >= row
  end, marks)
  table.sort(here, function(a, b)
    a, b = order(a), order(b)
    for i = 1, #a do
      if a[i] ~= b[i] then
        return a[i] < b[i]
      end
    end
    return false
  end)
  vim.print((#here == 0 and "no marks on row: %d" or "marks on row: %d"):format(row))
  for _, mark in ipairs(here) do
    vim.print(describe(mark))
  end
end

--- What differs from render-markdown.nvim's defaults.
function M.config()
  vim.print({
    checkbox = { enabled = false },
    code = { right_pad = 1, sign = false, width = "block" },
    file_types = { [2] = "norg", [3] = "rmd", [4] = "org", [5] = "codecompanion" },
    heading = { icons = { vim.NIL, vim.NIL, vim.NIL, vim.NIL, vim.NIL, vim.NIL }, sign = false },
  })
end

return M
