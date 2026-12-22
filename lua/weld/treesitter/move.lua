-- Derived from nvim-treesitter-textobjects (Apache-2.0)
local M = {}
local api, ts = vim.api, vim.treesitter

-- Range6 lists per buffer state and capture
local cache = setmetatable({}, { __mode = "v" })

local function query_ranges(buf, root, lang, capture)
  local key = ("%d-%d-%s"):format(buf, api.nvim_buf_get_changedtick(buf), capture)
  if cache[key] then
    return cache[key]
  end
  local ranges = {}
  local query = ts.query.get(lang, "textobjects")
  local start_row, _, end_row = root:range()
  -- The end row is exclusive so we need to add 1 to it.
  for _, match, metadata in query:iter_matches(root, buf, start_row, end_row + 1) do
    for id, nodes in pairs(match) do
      if query.captures[id] == capture then
        local first = ts.get_range(nodes[1], buf, metadata[id])
        local last = ts.get_range(nodes[#nodes], buf, metadata[id])
        ranges[#ranges + 1] = { first[1], first[2], first[3], last[4], last[5], last[6] }
      end
    end
  end
  cache[key] = ranges
  return ranges
end

local function goto_range(range, goto_end)
  vim.cmd("normal! m'")
  local start_row, start_col, _, end_row, end_col = unpack(range)

  -- Without visual mode the operator would miss the last character.
  if api.nvim_get_mode().mode == "no" then
    vim.cmd("normal! v")
  end

  -- end positions with `col=0` mean "up to the end of the previous line, including the newline character"
  if end_col == 0 then
    end_row = end_row - 1
    end_col = #api.nvim_buf_get_lines(0, end_row, end_row + 1, true)[1]
  else
    end_col = end_col - 1
  end

  if goto_end then
    api.nvim_win_set_cursor(0, { end_row + 1, end_col })
  else
    api.nvim_win_set_cursor(0, { start_row + 1, start_col })
  end
end

---@param capture string e.g. "function.outer"
---@param forward boolean
---@param goto_end boolean
function M.move(capture, forward, goto_end)
  local buf = api.nvim_get_current_buf()
  local parser = ts.get_parser(buf)
  if not parser then
    return
  end

  local function wanted(range)
    local cursor = api.nvim_win_get_cursor(0)
    local row, col = cursor[1] - 1, cursor[2]
    local r, c = range[1], range[2]
    if goto_end then
      r, c = range[4], range[5] - 1
      if range[5] == 0 then
        r, c = range[4] - 1, 0
      end
    end
    if forward then
      return r > row or (r == row and c > col)
    end
    return r < row or (r == row and c < col)
  end

  for _ = 1, vim.v.count1 do
    parser:parse(true)
    local root = parser:trees()[1]:root()
    local best
    local byte = goto_end and 6 or 3
    for _, range in ipairs(query_ranges(buf, root, parser:lang(), capture)) do
      if wanted(range) and (not best or (forward and range[byte] < best[byte]) or (not forward and range[byte] > best[byte])) then
        best = range
      end
    end
    if not best then
      return
    end
    goto_range(best, goto_end)
  end
end

return M
