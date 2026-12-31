-- Derived from snacks.nvim (Apache-2.0, Folke Lemaitre): picker/util/diff.lua and picker/source/diff.lua
local api = vim.api
local U = require("weld.picker.util")
local H = require("weld.picker.highlight")
local F = require("weld.picker.format")

local M = {}

local C = {}
C.__index = C

function C:extend(ctx)
  return setmetatable(ctx, { __index = self })
end

local function diff_linenr(group)
  return function()
    local fg = U.color({ group, "NormalFloat", "Normal" })
    local bg = U.color({ group, "NormalFloat", "Normal" }, "bg")
    bg = bg or vim.o.background == "dark" and "#1e1e1e" or "#f5f5f5"
    fg = fg or vim.o.background == "dark" and "#f5f5f5" or "#1e1e1e"
    return { fg = fg, bg = U.blend(fg, bg, 0.1) }
  end
end

local CONFLICT_MARKERS = { "<<<<<<<", "=======", ">>>>>>>", "|||||||" }

require("weld.hl").set("Snacks", {
  DiffHeader = "DiagnosticVirtualTextInfo",
  DiffAdd = "DiffAdd",
  DiffDelete = "DiffDelete",
  HunkHeader = "Normal",
  DiffContext = "DiffChange",
  DiffConflict = "DiagnosticVirtualTextWarn",
  DiffAddLineNr = diff_linenr("DiffAdd"),
  DiffLabel = "@property",
  DiffDeleteLineNr = diff_linenr("DiffDelete"),
  DiffContextLineNr = diff_linenr("DiffChange"),
  DiffConflictLineNr = diff_linenr("DiagnosticVirtualTextWarn"),
})

function M.get_diff(diff)
  if type(diff) == "string" then
    diff = vim.split(diff, "\n", { plain = true })
  end
  if type(diff[1]) == "string" then
    diff = M.parse(diff)
  end
  return diff
end

function M.render(buf, ns, diff, opts)
  diff = M.get_diff(diff)
  local ret = M.format(diff, opts)
  return H.render(buf, ns, ret)
end

function M.format(diff, opts)
  local ctx = C:extend({
    diff = M.get_diff(diff),
    opts = opts or {},
  })
  local ret = {}
  vim.list_extend(ret, M.format_header(ctx))
  for _, block in ipairs(ctx.diff.blocks) do
    vim.list_extend(ret, M.format_block(ctx:extend({ block = block })))
  end
  return ret
end

function M.format_header(ctx)
  if #(ctx.diff.header or {}) == 0 then
    return {}
  end
  local ret = {}
  local msg = {}
  for _, line in ipairs(ctx.diff.header or {}) do
    local hash = line:match("^commit%s+(%S+)$")
    if hash then
      ret[#ret + 1] = {
        { "Commit", "SnacksDiffLabel" },
        { ": ", "SnacksPickerDelim" },
        { require("weld.picker.config").icons.git.commit, "SnacksPickerGitCommit" },
        { hash:sub(1, 8), "SnacksPickerGitCommit" },
      }
    else
      local label, value = line:match("^(%S+):%s*(.-)%s*$")
      if label and value then
        ret[#ret + 1] = {
          { label, "SnacksDiffLabel" },
          { ": ", "SnacksPickerDelim" },
          { value, "SnacksPickerGit" .. label },
        }
      elseif line:match("^    ") then
        msg[#msg + 1] = line:match("^    (.-)%s*$")
      else
        ret[#ret + 1] = { { line } }
      end
    end
  end
  local subject = table.remove(msg, 1) or ""
  if subject then
    ret[#ret + 1] = {}
    ret[#ret + 1] = F.commit_message({ msg = subject }, {})
  end
  if #msg > 0 then
    ret[#ret + 1] = H.rule()
    local virt_lines = H.get_virtual_lines(table.concat(msg, "\n"), { ft = "markdown" })
    for _, vl in ipairs(virt_lines) do
      ret[#ret + 1] = vl
    end
  end
  ret[#ret + 1] = H.rule()
  return ret
end

function M.format_block(ctx)
  local ret = {}
  vim.list_extend(ret, M.format_block_header(ctx))
  for _, hunk in ipairs(ctx.block.hunks) do
    local hunk_lines = M.format_hunk(ctx:extend({ hunk = hunk }))
    if ctx.opts and ctx.opts.max_hunk_lines and #hunk_lines > ctx.opts.max_hunk_lines then
      hunk_lines = vim.list_slice(hunk_lines, #hunk_lines - ctx.opts.max_hunk_lines + 1)
    end
    vim.list_extend(ret, hunk_lines)
  end
  return ret
end

function M.format_block_header(ctx)
  local block = assert(ctx.block)
  local ret = {}
  ret[#ret + 1] = H.add_eol({}, "SnacksDiffHeader")

  local icon, icon_hl = U.icon(block.file)
  local file = {}
  file[#file + 1] = { "  " }
  -- needed to play nice with markview / markdown-renderer
  file[#file + 1] = { col = 0, virt_text = { { "  ", "SnacksDiffHeader" } }, virt_text_pos = "overlay" }
  file[#file + 1] = { icon, icon_hl, inline = true }
  file[#file + 1] = { "  " }

  if block.rename then
    file[#file + 1] = { block.rename.from }
    file[#file + 1] = { " -> ", "SnacksPickerDelim" }
    file[#file + 1] = { block.rename.to }
  else
    file[#file + 1] = { block.file }
  end
  H.insert_hl(file, "SnacksDiffHeader")
  H.add_eol(file, "SnacksDiffHeader")
  ret[#ret + 1] = file

  ret[#ret + 1] = H.add_eol({}, "SnacksDiffHeader")
  return ret
end

function M.parse_hunk(ctx)
  local block = assert(ctx.block)
  local hunk = assert(ctx.hunk)
  local diff = vim.deepcopy(hunk.diff)
  local versions = {}
  local unmerged = #versions > 2
  local lines, prefixes, conflict_markers = {}, {}, {}

  -- build versions
  versions[#versions + 1] = hunk.left
  vim.list_extend(versions, hunk.parents or {})
  versions[#versions + 1] = hunk.right
  while #versions < 2 do -- normally should not happen, but just in case
    versions[#versions + 1] = { line = hunk.line, count = 0 }
  end

  -- setup diff lines
  table.remove(diff, 1) -- remove hunk header line
  while #diff > 0 and diff[#diff]:match("^%s*$") do
    table.remove(diff) -- remove trailing empty lines
  end

  -- parse diff lines
  for l, line in ipairs(diff) do
    prefixes[#prefixes + 1] = line:sub(1, #versions - 1)
    local code_line = line:sub(#versions)
    if unmerged and vim.tbl_contains(CONFLICT_MARKERS, code_line:match("^%s*(%S+)")) then
      conflict_markers[l] = code_line
      code_line = ""
    end
    lines[#lines + 1] = code_line
  end

  -- generate virt lines
  table.insert(lines, 1, hunk.context or "") -- add hunk context for syntax highlighting
  local ft = vim.filetype.match({ filename = block.file, contents = lines }) or ""
  local text = H.get_virtual_lines(table.concat(lines, "\n"), { ft = ft })
  local context = table.remove(text, 1) -- remove hunk context virt lines
  table.remove(lines, 1) -- remove hunk context code line

  local ret = {
    len = #diff, -- number of lines in hunk
    versions = versions, -- positions of each version
    lines = lines, -- code lines of hunk
    text = text, -- virt lines of hunk
    prefixes = prefixes, -- diff prefixes of hunk
    conflict_markers = conflict_markers, -- conflict markers lines of hunk
    context = context, -- virt lines of hunk context
    unmerged = unmerged, -- whether hunk is unmerged
  }
  return ret
end

-- Build hunk line index for each version
function M.build_hunk_index(parse)
  local versions = parse.versions
  local index = {}
  local idx = {}
  for p, pos in ipairs(versions) do
    idx[p] = idx[p] or ((pos.line or 1) - 1)
  end
  local max = 0
  for l = 1, parse.len do
    local prefix = parse.prefixes[l]
    index[l] = {}

    if not parse.conflict_markers[l] then
      -- Increment parent versions
      for i = 1, #versions - 1 do
        local char = prefix:sub(i, i)
        if char == " " or char == "-" then
          idx[i] = idx[i] + 1
          index[l][i] = idx[i]
          max = math.max(max, #tostring(idx[i]))
        end
      end
    end

    -- Increment working (right)
    -- Working increments if any char is ' ' or '+' (i.e., NOT all are '-')
    local has_working = false
    for i = 1, #prefix do
      if prefix:sub(i, i) ~= "-" then
        has_working = true
        break
      end
    end
    if has_working then
      idx[#idx] = idx[#idx] + 1
      index[l][#idx] = idx[#idx]
      max = math.max(max, #tostring(idx[#idx]))
    end
  end
  index.max = max
  return index
end

function M.format_hunk_header(parse)
  local ret = {}
  local header = {}
  header[#header + 1] = { "  " }
  header[#header + 1] = { " ", "Special" }
  header[#header + 1] = { " " }
  H.extend(header, parse.context)
  local context_width = H.offset(parse.context)
  ret[#ret + 1] = {
    { string.rep("─", context_width + 7) .. "┐", "FloatBorder" },
  }
  header[#header + 1] = { "  │", "FloatBorder" }
  ret[#ret + 1] = header
  ret[#ret + 1] = {
    { string.rep("─", context_width + 7) .. "┘", "FloatBorder" },
  }
  return ret
end

function M.format_hunk(ctx)
  local block = assert(ctx.block)
  local ret = {}

  local parse = M.parse_hunk(ctx)

  local annotations = {}
  for _, annotation in ipairs(ctx.opts.annotations or {}) do
    if annotation.file == block.file then
      annotations[("%s:%d"):format(annotation.side, annotation.line)] = annotation.text
    end
  end

  local index = M.build_hunk_index(parse)

  if ctx.opts.hunk_header ~= false then
    vim.list_extend(ret, M.format_hunk_header(parse))
  end

  local in_conflict = false
  for l = 1, parse.len do
    local have_left, have_right = index[l][1] ~= nil, index[l][#parse.versions] ~= nil
    local hl = (parse.conflict_markers[l] and "SnacksDiffConflict")
      or (have_right and not have_left and "SnacksDiffAdd")
      or (have_left and not have_right and "SnacksDiffDelete")
      or "SnacksDiffContext"

    local prefix = parse.prefixes[l]
    if parse.unmerged then
      local p = "  "
      local marker = parse.conflict_markers[l] or ""
      marker = marker:match("^%s*(%S+)") or ""
      if marker == "<<<<<<<" then
        in_conflict = true
        p = "┌╴"
      elseif marker == ">>>>>>>" then
        in_conflict = false
        p = "└╴"
      elseif marker == "=======" or marker == "|||||||" then
        p = "├╴"
      elseif in_conflict then
        p = "│ "
      end
      prefix = U.align(p, 2) .. prefix
    end

    local line = {}

    local line_nr = {}
    for i = 1, #parse.versions do
      line_nr[i] =
        U.align(tostring(index[l][i] or ""), index.max, { align = i == #parse.versions and "right" or "left" })
    end
    local line_col = " " .. table.concat(line_nr, "  ") .. " "
    local prefix_col = " " .. prefix .. " "

    -- empty linenr overlay that will be used for wrapped lines
    line[#line + 1] = {
      col = 0,
      virt_text = { { string.rep(" ", #line_col), hl .. "LineNr" } },
      virt_text_pos = "overlay",
      hl_mode = "replace",
      virt_text_repeat_linebreak = true,
    }

    -- linenr overlay
    line[#line + 1] = {
      col = 0,
      virt_text = { { line_col, hl .. "LineNr" } },
      virt_text_pos = "overlay",
      hl_mode = "replace",
    }

    -- empty prefix overlay that will be used for wrapped lines
    local ws = (parse.conflict_markers[l] or parse.lines[l]):match("^(%s*)") -- add ws for breakindent
    line[#line + 1] = {
      col = #line_col,
      virt_text = { { U.align(prefix_col:gsub("[%-%+]", " "), #ws + #prefix_col), hl } },
      virt_text_pos = "overlay",
      hl_mode = "replace",
      virt_text_repeat_linebreak = true,
    }

    -- prefix overlay
    line[#line + 1] = {
      col = #line_col,
      virt_text = { { prefix_col, hl } },
      virt_text_pos = "overlay",
      hl_mode = "replace",
    }

    if have_left or have_right then
      line[#line + 1] = {
        "",
        meta = {
          diff = {
            side = have_right and "right" or "left",
            file = block.file,
            line = have_right and index[l][#parse.versions] or index[l][1],
            code = parse.lines[l],
          },
        },
      }
    end

    ret[#ret + 1] = line

    local annot_left = "left:" .. (index[l][1] or "")
    local annot_right = "right:" .. (index[l][#parse.versions] or "")
    local ann = annotations[annot_left] or annotations[annot_right]
    if ann then
      vim.list_extend(
        ret,
        M.format_annotation(ann, {
          indent = { line[1] },
          indent_width = #line_col,
          hl = hl,
        })
      )
    end

    local vl = H.indent({}, #line_col + #prefix_col)
    if parse.conflict_markers[l] then
      vl[#vl + 1] = { parse.conflict_markers[l], hl }
    else
      vim.list_extend(vl, parse.text[l] or {})
    end
    H.insert_hl(vl, hl)
    H.extend(line, vl)
    H.add_eol(line, hl)
  end
  return ret
end

function M.format_annotation(annotation, ctx)
  local ret = {}
  local box, width = M.format_box(annotation)

  local empty = vim.deepcopy(ctx.indent)
  vim.list_extend(empty, H.indent({}, ctx.indent_width + 2, ctx.hl))
  H.add_eol(empty, ctx.hl)

  ret[#ret + 1] = vim.deepcopy(empty)
  for _, line in ipairs(box) do
    for _, chunk in ipairs(line) do
      if chunk.virt_text_win_col then
        chunk.virt_text_win_col = chunk.virt_text_win_col + ctx.indent_width + 2
      end
    end
    local al = vim.deepcopy(ctx.indent)
    local vl = H.indent({}, ctx.indent_width + 2, ctx.hl)
    vl[#vl + 1] = { -- repeat indent for the space before box
      col = ctx.indent_width,
      virt_text = { { "  ", ctx.hl } },
      virt_text_pos = "overlay",
      hl_mode = "replace",
      virt_text_repeat_linebreak = true,
    }
    H.extend(al, vl)
    H.extend(al, vim.deepcopy(line))
    H.add_eol(al, ctx.hl, width + ctx.indent_width + 6)
    ret[#ret + 1] = al
  end
  ret[#ret + 1] = vim.deepcopy(empty)
  return ret
end

function M.format_box(lines, border_hl)
  border_hl = border_hl or "FloatBorder"
  local ret = {}
  local width = 0
  for _, line in ipairs(lines) do
    width = math.max(width, H.offset(line, { char_idx = true }))
  end
  width = math.max(width, 50)

  local function vt(text, col)
    return {
      col = 0,
      virt_text_pos = "overlay",
      virt_text_win_col = col,
      virt_text = text,
      virt_text_repeat_linebreak = true,
    }
  end

  ret[#ret + 1] = {
    vt({
      { "┌", border_hl },
      { string.rep("─", width + 2), border_hl },
      { "┐", border_hl },
    }),
  }
  for _, line in ipairs(lines) do
    ret[#ret + 1] = {
      vt({
        { "│", border_hl },
        { " " },
      }),
      { "  " },
    }
    H.extend(ret[#ret], vim.deepcopy(line))
    table.insert(ret[#ret], vt({ { "│", border_hl } }, width + 3))
  end
  ret[#ret + 1] = {
    vt({
      { "└", border_hl },
      { string.rep("─", width + 2), border_hl },
      { "┘", border_hl },
    }),
  }
  return ret, width
end

function M.parse(lines)
  local hunk
  local block
  local ret = {}
  local header = {}

  local function norm(file, strip_prefix)
    if file then
      file = file:gsub("\t.*$", "") -- remove tab and after
      file = file:gsub('^"(.-)"$', "%1") -- remove quotes
      if file == "/dev/null" then -- no file
        return
      end
      if strip_prefix == false then
        return file
      end
      local prefix = { "a", "b", "i", "w", "c", "o", "old", "new" }
      for _, s in ipairs(prefix) do -- remove prefixes
        if file:sub(1, #s + 1) == s .. "/" then
          return file:sub(#s + 2)
        end
      end
      return file
    end
  end

  local function emit()
    if block and hunk then
      hunk = nil
    elseif not block then
      return
    end
    for _, line in ipairs(block.header) do
      if line:find("^%-%-%- ") then
        block.left = norm(line:sub(5))
      elseif line:find("^%+%+%+ ") then
        block.right = norm(line:sub(5))
      elseif line:find("^rename from") then
        block.rename = block.rename or {}
        block.left = norm(line:match("^rename from (.*)"), false)
        block.rename.from = block.left
      elseif line:find("^rename to") then
        block.rename = block.rename or {}
        block.right = norm(line:match("^rename to (.*)"), false)
        block.rename.to = block.right
      elseif line:find("^copy from") then
        block.copy = block.copy or {}
        block.left = norm(line:match("^copy from (.*)"), false)
        block.copy.from = block.left
      elseif line:find("^copy to") then
        block.copy = block.copy or {}
        block.right = norm(line:match("^copy to (.*)"), false)
        block.copy.to = block.right
      elseif line:find("^new file mode") then
        block.new = line:match("^new file mode (.*)")
      elseif line:find("^deleted file mode") then
        block.delete = line:match("^deleted file mode (.*)")
      elseif line:find("^old mode") then
        block.mode = block.mode or {}
        block.mode.from = line:match("^old mode (.*)")
      elseif line:find("^new mode") then
        block.mode = block.mode or {}
        block.mode.to = line:match("^new mode (.*)")
      elseif line:find("^similarity index") then
        local sim = line:match("^similarity index (%d+)%%")
        block.similarity = tonumber(sim) or 0
      elseif line:find("^dissimilarity index") then
        local dis = line:match("^dissimilarity index (%d+)%%")
        block.dissimilarity = tonumber(dis) or 0
      elseif line:find("^index ") then
        local from, to, mode = line:match("^index (%S+)%.%.(%S+)%s*(%d*)$")
        block.index = { from = from, to = to, mode = mode ~= "" and mode or nil }
      end
    end
    local first = block.header[1] or ""
    if not block.right and not block.left and first:find("^diff") then
      -- no left/right so for sure no rename.
      -- this means the diff header is for the same file
      if first:find("^diff %-%-cc") then
        block.left = norm(first:match("^diff %-%-cc (.+)$"))
        block.right = block.left
      else
        first = first:gsub("^diff ", ""):gsub("^%s*%-%S+%s*", "")
        local idx = 1
        while idx <= #first do
          local s = first:find(" ", idx, true)
          if not s then
            break
          end
          idx = s + 1
          local l = norm(first:sub(1, s - 1))
          local r = norm(first:sub(s + 1))
          if l == r then
            block.left = l
            block.right = r
            break
          end
        end
      end
    end
    block.file = block.right or block.left or block.file
    table.sort(block.hunks, function(a, b)
      return a.line < b.line
    end)
    ret[#ret + 1] = block
    block = nil
  end

  local with_diff_header = false

  for _, text in ipairs(lines) do
    if not block and text:find("^%s*$") then
      -- Ignore empty lines before a diff block
    elseif text:find("^diff") or (not with_diff_header and text:find("^%-%-%- ") and (not block or hunk)) then
      with_diff_header = with_diff_header or text:find("^diff") == 1
      emit()
      block = {
        file = "", --file or "unknown",
        header = { text },
        hunks = {},
      }
    elseif text:find("@@", 1, true) == 1 and block then
      -- Hunk header
      hunk = M.parse_hunk_header(text)
      if hunk then
        block.unmerged = block.unmerged or (hunk.parents ~= nil) or nil
        block.hunks[#block.hunks + 1] = hunk
      else
        U.error("Invalid hunk header: " .. text, { title = "Picker Diff" })
      end
    elseif hunk then
      -- Hunk body
      hunk.diff[#hunk.diff + 1] = text
    elseif block then
      block.header[#block.header + 1] = text
    elseif #ret == 0 then
      header[#header + 1] = text
    else
      U.error("Unexpected line: " .. text, { title = "Picker Diff" })
    end
  end
  emit()
  return { blocks = ret, header = header }
end

function M.parse_hunk_header(line)
  local count_start, inner, count_end, context = line:match("^(@+)%s*(.-)%s*(@+)%s*(.*)$")
  if not count_start or not count_end or count_start ~= count_end or #count_start < 2 then
    return
  end
  local ret = {}
  for _, part in ipairs(vim.split(inner, "%s+")) do
    local l, c = part:match("^[%-+](%d+),?(%d*)$")
    if not l then
      return
    end
    ret[#ret + 1] = { line = tonumber(l) or 1, count = tonumber(c) or 1 }
  end
  if #ret ~= #count_start then
    return
  end
  local right = table.remove(ret)
  return {
    diff = { line },
    line = right and right.line or 1,
    left = table.remove(ret, 1),
    right = right,
    parents = #ret > 0 and ret or nil,
    context = context ~= "" and context or nil,
  }
end

-- One item per hunk, or per file with `opts.group`.
function M.items(lines, opts, cb)
  for _, block in ipairs(M.parse(lines).blocks) do
    local function add(line, diff)
      cb({
        text = block.file .. ":" .. line,
        diff = table.concat(vim.list_extend(vim.deepcopy(block.header), diff), "\n"),
        file = block.file,
        cwd = opts.cwd,
        rename = block.rename and block.rename.from or nil,
        block = block,
        pos = { line, 0 },
      })
    end
    if opts.group or #block.hunks == 0 then
      local all = {}
      for _, hunk in ipairs(block.hunks) do
        vim.list_extend(all, hunk.diff)
      end
      add(block.hunks[1] and block.hunks[1].line or 1, all)
    else
      for _, hunk in ipairs(block.hunks) do
        add(hunk.line, hunk.diff)
      end
    end
  end
end

return M
