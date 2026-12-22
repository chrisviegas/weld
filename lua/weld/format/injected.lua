-- Derived from conform.nvim (MIT, Steven Arcangeli)
-- Formats the code embedded in a buffer (markdown fences, SQL strings, …) with the formatters of its language.
local M = {}

local lang_to_ft = { bash = "sh" }
local lang_to_ext = {
  bash = "sh", c_sharp = "cs", elixir = "exs", javascript = "js", julia = "jl", latex = "tex", markdown = "md",
  python = "py", ruby = "rb", rust = "rs", teal = "tl", typescript = "ts",
}

-- Shared leading whitespace, including the quote marker of a fence inside a markdown blockquote.
local function get_indent(lines, pattern)
  local indent
  for _, line in ipairs(lines) do
    if line ~= "" then
      local prefix = line:match(pattern)
      if prefix == "" then
        return
      elseif not indent or #prefix < #indent then
        indent = prefix
      end
    end
  end
  return indent
end

local function find_regions(parser, formatters_by_ft)
  local root, regions = parser:lang(), {}
  for lang, tree in pairs(parser:children()) do
    -- html inside markdown is prose, not a document (conform.nvim#485)
    if lang ~= root and not (root == "markdown" and lang == "html") and formatters_by_ft[lang_to_ft[lang] or lang] then
      for _, ranges in ipairs(tree:included_regions()) do
        for _, r in ipairs(ranges) do
          local region = { lang = lang, first = r[1] + 1, first_col = r[2], last = r[4] + 1, last_col = r[5] }
          local prev = regions[#regions]
          if prev and prev.lang == lang and prev.last == region.first and prev.last_col == region.first_col then
            prev.last, prev.last_col = region.last, region.last_col
          else
            table.insert(regions, region)
          end
        end
      end
    end
  end
  return regions
end

-- A block whose lines all share a prefix arrives as one region per line: join them again.
local function merge(regions, lines, pattern)
  local ret, group = {}, {}
  local function flush()
    if #group == 0 then
      return
    end
    local first, last = group[1], group[#group]
    if get_indent(vim.list_slice(lines, first.first, last.last), pattern) then
      table.insert(ret, vim.tbl_extend("force", first, { last = last.last, last_col = last.last_col }))
    else
      vim.list_extend(ret, group)
    end
    group = {}
  end
  for _, region in ipairs(regions) do
    local prev = group[#group]
    if prev and (prev.lang ~= region.lang or prev.last ~= region.first) then
      flush()
    end
    table.insert(group, region)
  end
  flush()
  return ret
end

---@param ctx weld.format.Ctx
function M.format(ctx, lines, job, done)
  local format = require("weld.format")
  local buf_lang = vim.treesitter.language.get_lang(ctx.ft)
  local pattern = buf_lang == "markdown" and "^>?%s*" or "^%s*"
  -- Without the final newline a fence closing on the last line is taken as part of its code.
  local parser = vim.treesitter.get_string_parser(table.concat(lines, "\n") .. "\n", buf_lang)
  parser:parse(true)

  local regions = vim.tbl_filter(function(r)
    return not ctx.range or (r.first <= ctx.range["end"][1] and ctx.range.start[1] <= r.last)
  end, merge(find_regions(parser, format.formatters_by_ft), lines, pattern))
  table.sort(regions, function(a, b)
    return a.first > b.first
  end)

  local replacements, pending = {}, 1
  local function finish()
    pending = pending - 1
    if pending > 0 then
      return
    end
    local ret = vim.list_slice(lines)
    -- Bottom up, so the line numbers of the remaining regions stay right.
    for i = 1, #regions do
      local r, new = regions[i], replacements[i]
      if new then
        new[1] = ret[r.first]:sub(1, r.first_col) .. new[1]
        new[#new] = new[#new] .. ret[r.last]:sub(r.last_col + 1)
        ret = vim.iter({ vim.list_slice(ret, 1, r.first - 1), new, vim.list_slice(ret, r.last + 1) }):flatten():totable()
      end
    end
    done(nil, ret)
  end

  local above = #lines + 1
  for i, r in ipairs(regions) do
    -- Skip regions containing one already taken.
    if r.last < above then
      above = r.first
      local input = vim.list_slice(lines, r.first, r.last)
      input[#input] = input[#input]:sub(1, r.last_col)
      if r.first_col > 0 then
        local prefix = input[1]:sub(1, r.first_col)
        if prefix:match(pattern) == prefix then
          r.first_col = 0
        else
          input[1] = input[1]:sub(r.first_col + 1)
        end
      end

      local postfix = input[#input]:match("^%s*$") and table.remove(input) or nil
      local indent = get_indent(input, pattern)
      local function map_lines(list, fn)
        return vim.tbl_map(function(line)
          return line ~= "" and fn(line) or line
        end, list)
      end
      local body = indent and map_lines(input, function(line)
        return line:sub(#indent + 1)
      end) or input

      local ft = lang_to_ft[r.lang] or r.lang
      local sub = {
        buf = ctx.buf,
        ft = ft,
        filename = ("%s.%d.%s"):format(ctx.filename, i, lang_to_ext[r.lang] or r.lang),
        dirname = ctx.dirname,
        shiftwidth = vim.go.shiftwidth > 0 and vim.go.shiftwidth or vim.go.tabstop,
        expandtab = vim.go.expandtab,
        eol = true,
      }
      local names = format.available(format.formatters_by_ft[ft], sub)
      if #body > 0 and #names > 0 then
        pending = pending + 1
        -- A child job shares the processes and temp files to clean up, and sees the cancellation.
        format.run(names, sub, body, setmetatable({}, { __index = job }), function(err, output)
          if not err then
            output = vim.list_slice(output)
            if indent then
              output = map_lines(output, function(line)
                return indent .. line
              end)
            end
            if body[1] == "" and output[1] ~= "" then
              table.insert(output, 1, "")
            end
            if postfix then
              table.insert(output, postfix)
            end
            replacements[i] = output
          end
          finish()
        end)
      end
    end
  end
  finish()
end

return M
