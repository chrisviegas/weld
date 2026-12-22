-- Derived from mini.ai (MIT, Evgeni Chasnovski), fixed to LazyVim's configuration
local M = {}
local H = {}

local N_LINES = 500
local input_ns = vim.api.nvim_create_namespace('weld_ai_input')

-- Report failures (no parser, no query) in one line instead of a stack trace
local function try(fn, ...)
  local ok, res = pcall(fn, ...)
  if not ok then vim.notify(res, vim.log.levels.ERROR) end
  return ok, res
end

M.find_textobject = function(ai_type, id, opts)
  opts = opts or {}
  opts.n_times = opts.n_times or 1
  opts.reference_region = opts.reference_region
    or (H.is_visual_mode() and H.get_visual_region() or { from = { line = vim.fn.line('.'), col = vim.fn.col('.') } })
  opts.search_method = opts.search_method or 'cover_or_next'

  -- Get textobject specification
  local spec = H.get_textobject_spec(id)
  if vim.is_callable(spec) then spec = spec(ai_type, id, opts) end
  if spec == nil or H.is_region(spec) then return spec end
  if not (H.is_composed_pattern(spec) or H.is_region_array(spec)) then return nil end
  -- - Wrap callable tables to be actual functions. Otherwise they might be
  --   confused with list of patterns.
  if H.is_composed_pattern(spec) then spec = vim.tbl_map(H.wrap_callable_table, spec) end

  -- Find region
  local res = H.find_textobject_region(spec, ai_type, opts)

  if res == nil then
    local msg = string.format(
      [[No textobject %s found covering region%s within %d lines and `search_method = '%s'`.]],
      vim.inspect(ai_type .. id),
      opts.n_times == 1 and '' or (' %s times'):format(opts.n_times),
      N_LINES,
      opts.search_method
    )
    H.message(msg)
  end

  return res
end

M.move_cursor = function(side, ai_type, id, opts)
  opts = opts or {}
  local init_pos = vim.api.nvim_win_get_cursor(0)

  -- Compute single textobject first to find out if it would move the cursor.
  -- If not, then eventual `n_times` should be bigger by 1 to imitate `n_times`
  -- *actual* jumps. This implements consecutive jumps and has logic of "If
  -- cursor is strictly inside region, move to its side first".
  local new_opts = vim.tbl_deep_extend('force', opts, { n_times = 1 })
  local ok, tobj_single = try(M.find_textobject, ai_type, id, new_opts)
  if not ok or tobj_single == nil then return end
  local tobj_side = side == 'left' and 'from' or 'to'

  -- Allow empty region
  tobj_single.to = tobj_single.to or tobj_single.from

  new_opts.n_times = opts.n_times or 1
  if (init_pos[1] == tobj_single[tobj_side].line) and (init_pos[2] == tobj_single[tobj_side].col - 1) then
    new_opts.n_times = new_opts.n_times + 1
  end

  -- Compute actually needed textobject while avoiding unnecessary computation
  -- in a most common usage (`v:count1 == 1`)
  local pos = tobj_single[tobj_side]
  if new_opts.n_times > 1 then
    local tobj = M.find_textobject(ai_type, id, new_opts)
    if tobj == nil then return end
    tobj.to = tobj.to or tobj.from
    pos = tobj[tobj_side]
  end

  -- Move cursor and open enough folds
  vim.cmd("normal! m'")
  vim.api.nvim_win_set_cursor(0, { pos.line, pos.col - 1 })
  vim.cmd('normal! zv')
end

local function argument_spec()
  local brackets, separator = { '%b()', '%b[]', '%b{}' }, ','
  -- Separators inside balanced quotes or brackets are ignored
  local exclude_regions = { '%b""', "%b''", '%b()', '%b[]', '%b{}' }

  local res = {}
  -- Match brackets
  res[1] = brackets

  -- Match argument with both left and right separators/brackets
  res[2] = function(s, init)
    -- Cache string separators per spec as they are used multiple times.
    -- Storing per spec allows coexistence of several argument specifications.
    H.cache.argument_sep_spans = H.cache.argument_sep_spans or {}
    H.cache.argument_sep_spans[res] = H.cache.argument_sep_spans[res] or {}
    local sep_spans = H.cache.argument_sep_spans[res][s] or H.arg_get_separator_spans(s, separator, exclude_regions)
    H.cache.argument_sep_spans[res][s] = sep_spans

    -- Return span fully on right of `init`, `nil` otherwise
    -- For first argument returns left bracket; for last - right one.
    for i = 1, #sep_spans - 1 do
      if init <= sep_spans[i][1] then return sep_spans[i][1], sep_spans[i + 1][2] end
    end

    return nil
  end

  -- Make extraction part
  --
  -- Extraction of `a` type depends on argument number, `i` - as `a` but
  -- without separators and inner whitespace. The reason for this complex
  -- solution are the following requirements:
  -- - Don't match argument region when cursor is on the outer bracket.
  --   Example: `f(xxx)` should select argument only when cursor is on 'x'.
  -- - Don't select edge whitespace for first and last argument BUT MATCH WHEN
  --   CURSOR IS ON THEM which needs to match edge whitespace right until the
  --   extraction part. This is useful when working with padded brackets.
  --   Example for `f(  xx  ,  yy  )`:
  --     - `a` object should select 'xx  ,' when cursor is on all '  xx  ';
  --       should select ',  yy' when cursor is on all '  yy  '.
  --     - `i` object should select 'xx' when cursor is on all '  xx  ';
  --       should select 'yy' when cursor is on all '  yy  '.
  --
  -- At this stage whether argument is first, middle, last, or single is
  -- determined by presence of matching separator at either left or right edge.
  -- If edge matches separator pattern - it has separator. If not - a bracket.
  local left_edge_separator = '^' .. separator
  local find_after_left_separator = function(s)
    local _, sep_end = s:find(left_edge_separator)
    if sep_end == nil then return nil end
    return sep_end + 1
  end
  local find_after_left_bracket = function(s)
    local left_sep = find_after_left_separator(s)
    if left_sep ~= nil then return nil end
    return 2
  end

  local right_edge_sep = separator .. '$'
  local find_before_right_separator = function(s)
    local sep_start, _ = s:find(right_edge_sep)
    if sep_start == nil then return nil end
    return sep_start - 1
  end
  local find_before_right_bracket = function(s)
    local right_sep = find_before_right_separator(s)
    if right_sep ~= nil then return nil end
    return s:len() - 1
  end

  local match_and_include = function(left_type, left_include, right_type, right_include)
    local find_after_left = left_type == 'bracket' and find_after_left_bracket or find_after_left_separator
    local find_before_right = right_type == 'bracket' and find_before_right_bracket or find_before_right_separator

    return function(s, init)
      -- Match only once
      if init > 1 then return nil end

      -- Make sure that string matches left and right targets
      local left_after, right_before = find_after_left(s), find_before_right(s)
      if left_after == nil or right_before == nil then return nil end

      -- Possibly include matched edge targets
      local left = left_include and 1 or left_after
      local right = right_include and s:len() or right_before

      return left, right
    end
  end

  local extract_first_arg = '^%s*()().-()%s*' .. separator .. '()$'
  local extract_nonfirst_arg = '^()' .. separator .. '%s*().-()()%s*$'
  local extract_single_arg = '^%s*().-()%s*$'

  res[3] = {
    -- First argument. Include right separator, exclude left whitespace.
    { match_and_include('bracket', false, 'separator', true), extract_first_arg },

    -- Middle argument. Include only left separator.
    { match_and_include('separator', true, 'separator', false), extract_nonfirst_arg },

    -- Last argument. Include left separator, exclude right whitespace.
    -- NOTE: it misbehaves for whitespace argument. It's OK because it's rare.
    { match_and_include('separator', true, 'bracket', false), extract_nonfirst_arg },

    -- Single argument. Include both whitespace (makes `aa` and `ia` differ).
    { match_and_include('bracket', false, 'bracket', false), extract_single_arg },
  }

  return res
end

local function function_call_spec(name_pattern)
  -- Use frontier pattern to select widest possible name
  return { '%f' .. name_pattern .. name_pattern .. '+%b()', '^.-%(().*()%)$' }
end

local function treesitter_spec(ai_captures)
  -- Tree-sitter ranges are 0-based, end-exclusive, and usually
  -- `row1-col1-byte1-row2-col2-byte2` (i.e. "range six") format.
  local ts_range_to_region = function(r)
    local res = { from = { line = r[1] + 1, col = r[2] + 1 }, to = { line = r[4] + 1, col = r[5] } }

    -- NOTE: Adjust "row-exclusive, col-0" range that means "all previous row
    -- including the newline character"
    if res.to.col == 0 then
      res.to.line = res.to.line - 1
      res.to.col = vim.fn.col({ res.to.line, '$' })
    end

    return res
  end

  return function(ai_type)
    return vim.tbl_map(ts_range_to_region, H.get_matched_ranges(ai_captures[ai_type]))
  end
end

-- Asks for the left and right edges as raw strings
local function user_prompt_spec()
  return function()
    -- Using cache allows for a dot-repeat without another user input
    if H.cache.prompted_textobject ~= nil then return H.cache.prompted_textobject end

    local left = H.user_input('Left edge')
    if left == nil or left == '' then return end
    local right = H.user_input('Right edge')
    if right == nil or right == '' then return end

    local left_esc, right_esc = vim.pesc(left), vim.pesc(right)
    local res = { string.format('%s().-()%s', left_esc, right_esc) }
    H.cache.prompted_textobject = res
    return res
  end
end

M.select_textobject = function(ai_type, id, opts)
  opts = opts or {}

  local ok, tobj = try(M.find_textobject, ai_type, id, opts)
  if not ok then return opts.operator_pending and H.ensure_normal_mode() end
  -- NOTE: don't stay in current mode for bad id (seems to be more convenient)
  if tobj == nil then return H.ensure_normal_mode() end

  -- Allow empty regions
  local tobj_is_empty = tobj.to == nil
  tobj.to = tobj.to or tobj.from

  -- Compute selection type preferring the one coming from textobject
  local vis_mode = tobj.vis_mode
  if vis_mode == nil or not H.is_visual_mode(vis_mode) then
    local prev_vis_mode = vim.fn.visualmode()
    prev_vis_mode = prev_vis_mode == '' and 'v' or prev_vis_mode
    vis_mode = opts.vis_mode and vim.api.nvim_replace_termcodes(opts.vis_mode, true, true, true) or prev_vis_mode
  end

  local cache_eventignore = vim.o.eventignore
  -- Allow going past end of line in order to collapse multiline regions
  local cache_virtualedit, cache_whichwrap = vim.o.virtualedit, vim.o.whichwrap

  -- Cache window horizontal view data to possibly counter unwanted side scroll
  local leftcol = vim.fn.winsaveview().leftcol

  pcall(function()
    -- Do nothing in Operator-pending mode for empty region (except `c`, `d`,
    -- or selected "replace" operators). These are hand picked because they
    -- completely remove selected text, which is necessary for currently only
    -- possible empty region selection implementation.
    local is_empty_opending = tobj_is_empty and opts.operator_pending
    if is_empty_opending then
      local is_allowed_empty_opending = vim.v.operator == 'c' or vim.v.operator == 'd'
      if not is_allowed_empty_opending then return H.message('Textobject region is empty. Nothing is done.') end
    end

    -- Allow setting cursor past line end (allows collapsing multiline region)
    -- NOTE: This doesn't work for 'virtualedit=all' and 'selection=inclusive'
    -- (default). The reason is that later option restoring is done immediately
    -- leading to a selection obey 'virtualedit=all' rules and thus won't treat
    -- end-of-line as '\n' and collapse multiline region. The solution is to
    -- `vim.schedule()` option restore, but it feels too much for a niche case.
    vim.o.virtualedit = 'onemore'

    -- Select region:
    -- - Ensure target visual mode if needed. Preserve active Visual mode.
    -- - Go from start to end to stay at range end in Visual mode (as does
    --   built-in visual selection).
    -- - Open just enough folds to have both ends visible.
    -- - Respect exclusive selection (including when selecting end of line)
    local is_vis, cur_mode = H.is_visual_mode()
    if not is_vis then H.ensure_normal_mode() end
    if cur_mode ~= vis_mode and (not is_vis or tobj.vis_mode ~= nil) then vim.cmd('normal! ' .. vis_mode) end

    vim.api.nvim_win_set_cursor(0, { tobj.from.line, tobj.from.col - 1 })
    vim.cmd('normal! zv')
    vim.cmd('normal! o')
    vim.api.nvim_win_set_cursor(0, { tobj.to.line, tobj.to.col - 1 })
    if vim.o.selection == 'exclusive' and not tobj_is_empty then vim.cmd('set whichwrap=l | normal! l') end
    vim.cmd('normal! zv')

    -- Restore horizontal view which was possibly affected by moving cursor
    -- NOTE: It seems to not affect cursor if it is outside of restored view
    vim.fn.winrestview({ leftcol = leftcol })

    if is_empty_opending then
      -- Add single space (without triggering events) and visually select it.
      -- Seems like the only way to make `ci)` and `di)` move inside empty
      -- brackets. Original idea is from 'wellle/targets.vim'.
      vim.o.eventignore = 'all'

      -- First escape from previously started Visual mode
      vim.cmd([[silent! execute "normal! \<Esc>i \<Esc>v"]])
    end
  end)

  -- Restore options
  vim.o.eventignore = cache_eventignore
  vim.o.virtualedit, vim.o.whichwrap = cache_virtualedit, cache_whichwrap
end

-- Taken from MiniExtra.gen_ai_spec.buffer
local function buffer_spec(ai_type)
  local first, last = 1, vim.fn.line('$')
  if ai_type == 'i' then
    -- Skip first and last blank lines for `i` textobject
    first, last = vim.fn.nextnonblank(first), vim.fn.prevnonblank(last)
    if first == 0 or last == 0 then return { from = { line = 1, col = 1 } } end
  end
  return { from = { line = first, col = 1 }, to = { line = last, col = math.max(vim.fn.getline(last):len(), 1) } }
end

-- Cache for various operations
H.cache = {}

-- mini.ai builtins overridden by LazyVim's `custom_textobjects`
H.textobjects = {
  -- Use balanced pair for brackets. Use opening ones to possibly remove edge
  -- whitespace from `i` textobject.
  ['('] = { '%b()', '^.%s*().-()%s*.$' },
  [')'] = { '%b()', '^.().*().$' },
  ['['] = { '%b[]', '^.%s*().-()%s*.$' },
  [']'] = { '%b[]', '^.().*().$' },
  ['{'] = { '%b{}', '^.%s*().-()%s*.$' },
  ['}'] = { '%b{}', '^.().*().$' },
  ['<'] = { '%b<>', '^.%s*().-()%s*.$' },
  ['>'] = { '%b<>', '^.().*().$' },
  -- Use special "same balanced" pattern to select quotes in pairs
  ["'"] = { "%b''", '^.().*().$' },
  ['"'] = { '%b""', '^.().*().$' },
  ['`'] = { '%b``', '^.().*().$' },
  -- Derived from user prompt
  ['?'] = user_prompt_spec(),
  -- Argument
  ['a'] = argument_spec(),
  -- Brackets
  ['b'] = { { '%b()', '%b[]', '%b{}' }, '^.().*().$' },
  -- Quotes
  ['q'] = { { "%b''", '%b""', '%b``' }, '^.().*().$' },
  -- Code block
  ['o'] = treesitter_spec({
    a = { '@block.outer', '@conditional.outer', '@loop.outer' },
    i = { '@block.inner', '@conditional.inner', '@loop.inner' },
  }),
  ['f'] = treesitter_spec({ a = { '@function.outer' }, i = { '@function.inner' } }),
  ['c'] = treesitter_spec({ a = { '@class.outer' }, i = { '@class.inner' } }),
  -- Tag
  ['t'] = { '<([%p%w]-)%f[^<%w][^<>]->.-</%1>', '^<.->().*()</[^/]->$' },
  -- Digits
  ['d'] = { '%f[%d]%d+' },
  -- Word with case
  ['e'] = {
    { '%u[%l%d]+%f[^%l%d]', '%f[%S][%l%d]+%f[^%l%d]', '%f[%P][%l%d]+%f[^%l%d]', '^[%l%d]+%f[^%l%d]' },
    '^().*()$',
  },
  ['g'] = buffer_spec,
  -- Function call ("usage"), with and without dot in the function name
  ['u'] = function_call_spec('[%w_%.]'),
  ['U'] = function_call_spec('[%w_]'),
}

-- Mappings -------------------------------------------------------------------
H.expr_textobject = function(mode, ai_type, search_method)
  local tobj_id = H.user_textobject_id(ai_type)

  if tobj_id == nil then return mode == 'o' and '<Esc>' or '' end

  -- Possibly fall back to builtin `a`/`i` textobjects
  if H.get_textobject_spec(tobj_id) == nil then
    local res = ai_type .. tobj_id
    -- If fallback is an existing user mapping, prepend it with '<Ignore>'.
    -- This deals with `:h recursive_mapping`. Shouldn't prepend if it is a
    -- builtin textobject. Also see https://github.com/vim/vim/issues/10907 .
    if vim.fn.maparg(res, mode) ~= '' then res = '<Ignore>' .. res end
    return res
  end

  -- Clear cache
  H.cache = {}

  -- Construct call options based on mode
  -- NOTE: Do not precompute reference region to recompute it with multicursor
  local operator_pending_field, vis_mode_field = 'nil', 'nil'

  if mode == 'o' then
    -- Supply `operator_pending` flag in Operator-pending mode
    operator_pending_field = 'true'

    -- Take into account forced Operator-pending modes ('nov', 'noV', 'no<C-V>')
    vis_mode_field = vim.fn.mode(1):gsub('^no', '')
    vis_mode_field = vim.inspect(vis_mode_field == '' and 'v' or vis_mode_field)
  end

  -- Make expression
  return '<Cmd>lua '
    .. string.format(
      'require("weld.textobjects").select_textobject("%s", %s, { search_method = %s, n_times = %d, operator_pending = %s, vis_mode = %s })',
      ai_type,
      vim.inspect(tobj_id),
      vim.inspect(search_method),
      vim.v.count1,
      operator_pending_field,
      vis_mode_field
    )
    .. '<CR>'
end

H.expr_motion = function(side)
  -- Get user input
  local tobj_id = H.user_textobject_id('a')
  if tobj_id == nil then return end

  -- Clear cache
  H.cache = {}

  -- Make expression for moving cursor
  return '<Cmd>lua '
    .. string.format([[require('weld.textobjects').move_cursor('%s', 'a', %s, { n_times = %d })]], side, vim.inspect(tobj_id), vim.v.count1)
    .. '<CR>'
end

-- Work with textobject info --------------------------------------------------
H.get_textobject_spec = function(id)
  return vim.deepcopy(H.textobjects[id] or H.get_default_textobject(id))
end

H.get_default_textobject = function(id)
  -- Use default textobject pattern for anything excluding Latin characters, as
  -- they are needed to fall back to Neovim's built-in textobjects (like `aw`)
  if string.find(id, '^%a$') ~= nil then return end
  local id_esc = vim.pesc(id)
  -- Use `%f[]` to ensure maximum stretch in both directions. Include only
  -- right edge in `a` textobject.
  -- Example output: '_()()[^_]-()_+%f[^_]()'
  return { string.format('%s()()[^%s]-()%s+%%f[^%s]()', id_esc, id_esc, id_esc, id_esc) }
end

H.is_region = function(x)
  if type(x) ~= 'table' then return false end
  local from_is_valid = type(x.from) == 'table' and type(x.from.line) == 'number' and type(x.from.col) == 'number'
  -- Allow `to` to be `nil` to describe empty regions
  local to_is_valid = true
  if x.to ~= nil then
    to_is_valid = type(x.to) == 'table' and type(x.to.line) == 'number' and type(x.to.col) == 'number'
  end
  return from_is_valid and to_is_valid
end

H.is_region_array = function(x)
  if not vim.islist(x) then return false end
  for _, v in ipairs(x) do
    if not H.is_region(v) then return false end
  end
  return true
end

H.is_composed_pattern = function(x)
  if not (vim.islist(x) and #x > 0) then return false end
  for _, val in ipairs(x) do
    local val_type = type(val)
    if not (val_type == 'table' or val_type == 'string' or vim.is_callable(val)) then return false end
  end
  return true
end

-- Work with finding textobjects ----------------------------------------------
H.find_textobject_region = function(tobj_spec, ai_type, opts)
  local reference_region, n_times, n_lines = opts.reference_region, opts.n_times, N_LINES

  if n_times == 0 then return end

  -- Find `n_times` matching spans evolving from reference region span
  -- First try to find inside 0-neighborhood
  local neigh = H.get_neighborhood(reference_region, 0)
  local reference_span = neigh.region_to_span(reference_region)

  local find_next = function(cur_reference_span)
    local res = H.find_best_match(neigh, tobj_spec, cur_reference_span, opts)

    -- If didn't find in 0-neighborhood, possibly try extend one
    if res.span == nil then
      -- Stop if no need to extend neighborhood
      if neigh.n_neighbors > 0 then return {} end

      -- Update data with respect to new neighborhood
      local cur_reference_region = neigh.span_to_region(cur_reference_span)
      neigh = H.get_neighborhood(reference_region, n_lines)
      reference_span = neigh.region_to_span(reference_region)
      cur_reference_span = neigh.region_to_span(cur_reference_region)

      -- Recompute based on new neighborhood
      res = H.find_best_match(neigh, tobj_spec, cur_reference_span, opts)
    end

    return res
  end

  local find_res = { span = reference_span }
  for _ = 1, n_times do
    find_res = find_next(find_res.span)
    if find_res.span == nil then return end
  end

  -- Extract final span
  local extract = function(span, extract_pattern)
    -- Use `nil` extract pattern to allow array of regions as textobject spec
    if extract_pattern == nil then return span end

    -- First extract local (with respect to best matched span) span
    local s = neigh['1d']:sub(span.from, span.to - 1)
    local local_span = H.extract_span(s, extract_pattern, ai_type)

    -- Convert local span to global
    local offset = span.from - 1
    return { from = local_span.from + offset, to = local_span.to + offset }
  end

  local final_span = extract(find_res.span, find_res.extract_pattern)

  -- Ensure that output region is different from reference. This is needed if
  -- final span was shrunk during extraction and resulted into equal to input
  -- reference. This powers consecutive application of most `i` textobjects.
  if H.is_span_covering(reference_span, final_span) then
    find_res = find_next(find_res.span)
    if find_res.span == nil then return end
    final_span = extract(find_res.span, find_res.extract_pattern)
    if H.is_span_covering(reference_span, final_span) then return end
  end

  -- Convert to region
  return neigh.span_to_region(final_span, find_res.vis_mode)
end

-- Work with argument textobject ----------------------------------------------
H.arg_get_separator_spans = function(s, sep_pattern, exclude_regions)
  if s:len() <= 2 then return {} end

  -- Pre-compute edge separator spans (assumes edge characters are brackets)
  local left_bracket_span = { 1, 1 }
  local right_bracket_span = { s:len(), s:len() }

  -- Get all separator spans (meaning separator is allowed to match more than
  -- a single character)
  local sep_spans = {}
  s:gsub('()' .. sep_pattern .. '()', function(l, r) table.insert(sep_spans, { l, r - 1 }) end)
  if #sep_spans == 0 then return { left_bracket_span, right_bracket_span } end

  -- Remove separators that are in "excluded regions": by default, inside
  -- brackets or quotes
  local inner_s, forbidden = s:sub(2, -2), {}
  local add_to_forbidden = function(l, r) table.insert(forbidden, { l + 1, r }) end

  for _, pat in ipairs(exclude_regions) do
    local capture_pat = string.format('()%s()', pat)
    inner_s:gsub(capture_pat, add_to_forbidden)
  end

  local res = vim.tbl_filter(function(x) return not H.is_span_inside_spans(x, forbidden) end, sep_spans)

  -- Append edge separators (assumes first and last characters are from
  -- brackets). This allows single argument and ensures at least 2 elements.
  table.insert(res, 1, left_bracket_span)
  table.insert(res, right_bracket_span)
  return res
end

-- Work with treesitter textobject --------------------------------------------
H.get_matched_ranges = function(captures)
  -- Get buffer's parser (LanguageTree)
  local buf_id = vim.api.nvim_get_current_buf()
  local has_parser, parser = pcall(vim.treesitter.get_parser, buf_id, nil, { error = false })
  if not has_parser or parser == nil then H.error_treesitter('parser') end
  -- Trees are stale (or absent) when no redraw happened since the last edit
  parser:parse(true)

  -- Get parser (LanguageTree) at cursor (important for injected languages)
  local pos = vim.api.nvim_win_get_cursor(0)
  local lang_tree = parser:language_for_range({ pos[1] - 1, pos[2], pos[1] - 1, pos[2] })
  local init_lang_tree = lang_tree

  local missing_query_langs = {}
  local res = {}
  -- Go up parent trees to work with injected languages
  while vim.tbl_isempty(res) and lang_tree ~= nil do
    H.append_lang_ranges(res, missing_query_langs, buf_id, captures, lang_tree)
    lang_tree = lang_tree:parent()
  end

  -- Fall back to children trees for injected languages
  if vim.tbl_isempty(res) then
    local check_children
    check_children = function(l_tree)
      for _, child in pairs(l_tree:children()) do
        H.append_lang_ranges(res, missing_query_langs, buf_id, captures, child)
        check_children(child)
      end
    end
    check_children(init_lang_tree)
  end

  if vim.tbl_isempty(res) and not vim.tbl_isempty(missing_query_langs) then
    H.error_treesitter('query', vim.tbl_keys(missing_query_langs))
  end

  return res
end

H.append_lang_ranges = function(res, missing_query_langs, buf_id, captures, lang_tree)
  local lang = lang_tree:lang()
  local query = vim.treesitter.query.get(lang, 'textobjects')

  if query ~= nil then H.append_ranges(res, buf_id, query, captures, lang_tree) end
  if query == nil then missing_query_langs[lang] = true end
end

H.append_ranges = function(res, buf_id, query, captures, lang_tree)
  -- Compute ranges of matched captures
  local capture_is_requested = vim.tbl_map(function(c) return vim.tbl_contains(captures, '@' .. c) end, query.captures)

  for _, tree in ipairs(lang_tree:trees()) do
    for _, match, metadata in query:iter_matches(tree:root(), buf_id) do
      for capture_id, nodes in pairs(match) do
        local mt = metadata[capture_id]
        if capture_is_requested[capture_id] then table.insert(res, H.get_nodes_range(nodes, buf_id, mt)) end
      end
    end
  end
end

H.get_nodes_range = function(nodes, buf_id, metadata)
  -- Get matched range as spanning from left most node start to right most node
  -- end. This accounts for several matched nodes that are intentionally there
  -- to cover complex cases. Approach is named "quantified captures".
  local left, right
  for _, node in ipairs(nodes) do
    local range = vim.treesitter.get_range(node, buf_id, metadata)
    if left == nil or range[3] < left[3] then left = range end
    if right == nil or range[6] > right[6] then right = range end
  end
  return { left[1], left[2], left[3], right[4], right[5], right[6] }
end

H.error_treesitter = function(failed_get, langs)
  local buf_id, ft = vim.api.nvim_get_current_buf(), vim.bo.filetype
  if langs == nil then
    langs = { vim.treesitter.language.get_lang(ft) or ft }
  end
  table.sort(langs)
  local langs_str = table.concat(vim.tbl_map(vim.inspect, langs), ', ')
  local langs_noun = #langs == 1 and 'language' or 'languages'
  local msg = string.format('Can not get %s for buffer %d and %s %s.', failed_get, buf_id, langs_noun, langs_str)
  H.error(msg)
end

-- Work with matching spans ---------------------------------------------------
H.find_best_match = function(neighborhood, tobj_spec, reference_span, opts)
  local best_span, best_nested_pattern, best_vis_mode, current_nested_pattern
  local f = function(span, vis_mode)
    if H.is_better_span(span, best_span, reference_span, opts) then
      best_span, best_nested_pattern, best_vis_mode = span, current_nested_pattern, vis_mode
    end
  end

  if H.is_region_array(tobj_spec) then
    -- Iterate over all spans representing regions in array
    for _, region in ipairs(tobj_spec) do
      -- Consider region only if it is completely within neighborhood
      if neighborhood.is_region_inside(region) then f(neighborhood.region_to_span(region), region.vis_mode) end
    end
  else
    -- Iterate over all matched spans
    for _, nested_pattern in ipairs(H.cartesian_product(tobj_spec)) do
      current_nested_pattern = nested_pattern
      H.iterate_matched_spans(neighborhood['1d'], nested_pattern, f)
    end
  end

  local extract_pattern
  if best_nested_pattern ~= nil then extract_pattern = best_nested_pattern[#best_nested_pattern] end
  return { span = best_span, vis_mode = best_vis_mode, extract_pattern = extract_pattern }
end

H.iterate_matched_spans = function(line, nested_pattern, f)
  local max_level = #nested_pattern
  -- Keep track of visited spans to ensure only one call of `f`.
  -- Example: `((a) (b))`, `{'%b()', '%b()'}`
  local visited = {}

  local process
  process = function(level, level_line, level_offset)
    local pattern = nested_pattern[level]
    local next_span = function(s, init) return H.string_find(s, pattern, init) end
    if vim.is_callable(pattern) then next_span = pattern end

    local is_same_balanced = type(pattern) == 'string' and pattern:match('^%%b(.)%1$') ~= nil
    local init = 1
    while init <= level_line:len() do
      local from, to = next_span(level_line, init)
      if from == nil then break end

      if level == max_level then
        local found_match = H.new_span(from + level_offset, to + level_offset)
        local found_match_id = string.format('%s_%s', found_match.from, found_match.to)
        if not visited[found_match_id] then
          f(found_match)
          visited[found_match_id] = true
        end
      else
        local next_level_line = level_line:sub(from, to)
        local next_level_offset = level_offset + from - 1
        process(level + 1, next_level_line, next_level_offset)
      end

      -- Start searching from right end to implement "balanced" pair.
      -- This doesn't work with regular balanced pattern because it doesn't
      -- capture nested brackets.
      init = (is_same_balanced and to or from) + 1
    end
  end

  process(1, line, 0)
end

-- NOTE: spans are end-exclusive to allow empty spans via `from == to`
H.new_span = function(from, to) return { from = from, to = to == nil and from or (to + 1) } end

H.is_better_span = function(candidate, current, reference, opts)
  -- Candidate should be never equal or nested inside reference
  if H.is_span_covering(reference, candidate) or H.is_span_equal(candidate, reference) then return false end

  return H.span_compare_methods[opts.search_method](candidate, current, reference)
end

H.span_compare_methods = {
  cover_or_next = function(candidate, current, reference)
    local res = H.is_better_covering_span(candidate, current, reference)
    if res ~= nil then return res end

    -- If not covering, `candidate` must be "next" and closer to reference
    if not H.is_span_on_left(reference, candidate) then return false end
    if current == nil then return true end

    local dist = H.span_distance.next
    return dist(candidate, reference) < dist(current, reference)
  end,

  next = function(candidate, current, reference)
    if H.is_span_covering(candidate, reference) then return false end

    -- `candidate` must be "next" and closer to reference
    if not H.is_span_on_left(reference, candidate) then return false end
    if current == nil then return true end

    local dist = H.span_distance.next
    return dist(candidate, reference) < dist(current, reference)
  end,

  prev = function(candidate, current, reference)
    if H.is_span_covering(candidate, reference) then return false end

    -- `candidate` must be "previous" and closer to reference
    if not H.is_span_on_left(candidate, reference) then return false end
    if current == nil then return true end

    local dist = H.span_distance.prev
    return dist(candidate, reference) < dist(current, reference)
  end,

}

H.span_distance = {
  -- Other possible choices of distance between [a1, a2] and [b1, b2]:
  -- - Hausdorff distance: max(|a1 - b1|, |a2 - b2|).
  --   Source:
  --   https://math.stackexchange.com/questions/41269/distance-between-two-ranges
  -- - Minimum distance: min(|a1 - b1|, |a2 - b2|).

  -- Distance is chosen so that "next span" in certain direction is the closest
  next = function(span_1, span_2) return math.abs(span_1.from - span_2.from) end,
  prev = function(span_1, span_2) return math.abs(span_1.to - span_2.to) end,
}

H.is_better_covering_span = function(candidate, current, reference)
  local candidate_is_covering = H.is_span_covering(candidate, reference)
  local current_is_covering = H.is_span_covering(current, reference)

  if candidate_is_covering and current_is_covering then
    -- Covering candidate is better than covering current if it is narrower
    return (candidate.to - candidate.from) < (current.to - current.from)
  end
  if candidate_is_covering and not current_is_covering then return true end
  if not candidate_is_covering and current_is_covering then return false end

  -- Return `nil` if neither span is covering
  return nil
end

--stylua: ignore
H.is_span_covering = function(span, span_to_cover)
  -- NOTE: Empty region can cover nothing, even other empty region. This is
  -- more useful in practice for operations on empty region when cursor is at
  -- its right end (like `cin)` on `()x()` line and cursor on first `)`).
  if span == nil or span_to_cover == nil or span.from == span.to then return false end
  if span_to_cover.from == span_to_cover.to then
    return (span.from <= span_to_cover.from) and (span_to_cover.to < span.to)
  end
  return (span.from <= span_to_cover.from) and (span_to_cover.to <= span.to)
end

H.is_span_equal = function(span_1, span_2)
  if span_1 == nil or span_2 == nil then return false end
  return (span_1.from == span_2.from) and (span_1.to == span_2.to)
end

H.is_span_on_left = function(span_1, span_2)
  if span_1 == nil or span_2 == nil then return false end
  return (span_1.from <= span_2.from) and (span_1.to <= span_2.to)
end

H.is_span_inside_spans = function(ref_span, spans)
  for _, span in ipairs(spans) do
    if span[1] <= ref_span[1] and ref_span[2] <= span[2] then return true end
  end
  return false
end

-- Work with Lua patterns -----------------------------------------------------
H.extract_span = function(s, extract_pattern, ai_type)
  local positions = { s:match(extract_pattern) }

  if #positions == 1 and type(positions[1]) == 'string' then
    if s:len() == 0 then return H.new_span(0, 0) end
    return H.new_span(1, s:len())
  end

  local is_all_numbers = true
  for _, pos in ipairs(positions) do
    if type(pos) ~= 'number' then is_all_numbers = false end
  end

  local is_valid_positions = is_all_numbers and (#positions == 2 or #positions == 4)
  if not is_valid_positions then
    local msg = 'Could not extract proper positions (two or four empty captures) from '
      .. string.format([[string '%s' with extraction pattern '%s'.]], s, extract_pattern)
    H.error(msg)
  end

  local ai_spans
  if #positions == 2 then
    ai_spans = { a = H.new_span(1, s:len()), i = H.new_span(positions[1], positions[2] - 1) }
  else
    ai_spans = { a = H.new_span(positions[1], positions[4] - 1), i = H.new_span(positions[2], positions[3] - 1) }
  end

  return ai_spans[ai_type]
end

-- Work with cursor neighborhood ----------------------------------------------
H.get_neighborhood = function(reference_region, n_neighbors)
  -- Compute '2d neighborhood' of (possibly empty) region
  local from_line, to_line = reference_region.from.line, (reference_region.to or reference_region.from).line
  local line_start = math.max(1, from_line - n_neighbors)
  local line_end = math.min(vim.api.nvim_buf_line_count(0), to_line + n_neighbors)
  local neigh2d = vim.api.nvim_buf_get_lines(0, line_start - 1, line_end, false)
  -- Append 'newline' character to distinguish between lines in 1d case
  for k, v in pairs(neigh2d) do
    neigh2d[k] = v .. '\n'
  end

  -- '1d neighborhood': position is determined by offset from start
  local neigh1d = table.concat(neigh2d, '')

  -- Convert 2d buffer position to 1d offset
  local pos_to_offset = function(pos)
    if pos == nil then return nil end
    local line_num = line_start
    local offset = 0
    while line_num < pos.line do
      offset = offset + neigh2d[line_num - line_start + 1]:len()
      line_num = line_num + 1
    end

    return offset + pos.col
  end

  -- Convert 1d offset to 2d buffer position
  local offset_to_pos = function(offset)
    if offset == nil then return nil end
    local line_num = 1
    local line_offset = 0
    while line_num <= #neigh2d and line_offset + neigh2d[line_num]:len() < offset do
      line_offset = line_offset + neigh2d[line_num]:len()
      line_num = line_num + 1
    end

    return { line = line_start + line_num - 1, col = offset - line_offset }
  end

  -- Convert 2d region to 1d span
  local region_to_span = function(region)
    if region == nil then return nil end
    local is_empty = region.to == nil
    local to = region.to or region.from
    return { from = pos_to_offset(region.from), to = pos_to_offset(to) + (is_empty and 0 or 1) }
  end

  -- Convert 1d span to 2d region
  local span_to_region = function(span, vis_mode)
    if span == nil then return nil end
    -- NOTE: this might lead to outside of line positions due to added `\n` at
    -- the end of lines in 1d-neighborhood. However, this is crucial for
    -- allowing `i` textobjects to collapse multiline selections.
    local res = { from = offset_to_pos(span.from), vis_mode = vis_mode }

    -- Convert empty span to empty region
    if span.from < span.to then res.to = offset_to_pos(span.to - 1) end
    return res
  end

  local is_region_inside = function(region)
    local res = line_start <= region.from.line
    if region.to ~= nil then res = res and (region.to.line <= line_end) end
    return res
  end

  return {
    n_neighbors = n_neighbors,
    region = reference_region,
    ['1d'] = neigh1d,
    ['2d'] = neigh2d,
    pos_to_offset = pos_to_offset,
    offset_to_pos = offset_to_pos,
    region_to_span = region_to_span,
    span_to_region = span_to_region,
    is_region_inside = is_region_inside,
  }
end

-- Work with user input -------------------------------------------------------
H.user_textobject_id = function(ai_type)
  -- Get from user single character textobject identifier
  local needs_reminder = true
  vim.defer_fn(function()
    if not needs_reminder then return end

    local msg = string.format('Reminder to press `%s` textobject id ', ai_type)
    H.echo(msg)
    H.cache.msg_shown = true
  end, 1000)
  local ok, char = pcall(vim.fn.getcharstr)
  needs_reminder = false
  if H.cache.msg_shown then vim.cmd('mode') end

  -- Terminate if couldn't get input (like with <C-c>) or on `<Esc>`
  if not ok or char == '' or char == '\3' or char == '\27' then return nil end
  return char
end

H.user_input = function(prompt)
  -- Use `on_key` to distinguish cancel with `<Esc>` and immediate `<CR>`
  local was_cancelled = false
  vim.on_key(function(key) was_cancelled = was_cancelled or key == '\27' end, input_ns)

  -- Ask for input. Use `pcall` to allow `<C-c>` to cancel user input
  vim.cmd('echohl Question')
  local ok, res = pcall(vim.fn.input, { prompt = '(weld.ai) ' .. prompt .. ': ' })
  vim.cmd('echohl None | echo "" | redraw')

  vim.on_key(nil, input_ns)
  vim.cmd('echo "" | redraw')

  return (ok and not was_cancelled) and res or nil
end

-- Work with Visual mode ------------------------------------------------------
H.is_visual_mode = function(mode)
  mode = mode or vim.fn.mode()
  -- '\22' is an escaped `<C-v>`
  return mode == 'v' or mode == 'V' or mode == '\22', mode
end

H.ensure_normal_mode = function()
  -- '\28\14' is an escaped version of `<C-\><C-n>`. Don't use in command-line
  -- window as they close it.
  if vim.fn.getcmdwintype() == '' then return vim.cmd('normal! \28\14') end
  local is_vis, cur_mode = H.is_visual_mode()
  if is_vis then vim.cmd('normal! ' .. cur_mode) end
end

H.get_visual_region = function()
  local is_vis, _ = H.is_visual_mode()
  if not is_vis then return end
  local res = {
    from = { line = vim.fn.line('v'), col = vim.fn.col('v') },
    to = { line = vim.fn.line('.'), col = vim.fn.col('.') },
  }
  if res.from.line > res.to.line or (res.from.line == res.to.line and res.from.col > res.to.col) then
    res = { from = res.to, to = res.from }
  end
  return res
end

-- Utilities ------------------------------------------------------------------
H.error = function(msg) error('(weld.ai) ' .. msg, 0) end

H.echo = function(msg, is_important)
  -- Construct message chunks
  msg = type(msg) == 'string' and { { msg } } or msg
  table.insert(msg, 1, { '(weld.ai) ', 'WarningMsg' })

  -- Avoid hit-enter-prompt
  local max_width = vim.o.columns * math.max(vim.o.cmdheight - 1, 0) + vim.v.echospace
  local chunks, tot_width = {}, 0
  for _, ch in ipairs(msg) do
    local new_ch = { vim.fn.strcharpart(ch[1], 0, max_width - tot_width), ch[2] }
    table.insert(chunks, new_ch)
    tot_width = tot_width + vim.fn.strdisplaywidth(new_ch[1])
    if tot_width >= max_width then break end
  end

  -- Echo. Force redraw to ensure that it is effective (`:h echo-redraw`)
  vim.cmd([[echo '' | redraw]])
  vim.api.nvim_echo(chunks, is_important, {})
end

H.message = function(msg) H.echo(msg, true) end

H.string_find = function(s, pattern, init)
  init = init or 1

  -- Match only start of full string if pattern says so.
  -- This is needed because `string.find()` doesn't do this.
  -- Example: `string.find('(aaa)', '^.*$', 4)` returns `4, 5`
  if pattern:sub(1, 1) == '^' then
    if init > 1 then return nil end
    return string.find(s, pattern)
  end

  -- Handle patterns `x.-y` differently: make match as small as possible. This
  -- doesn't allow `x` be present inside `.-` match, just as with `yyy`. Which
  -- also leads to a behavior similar to punctuation id (like with `va_`): no
  -- covering is possible, only next, previous, or nearest.
  local check_left, _, prev = string.find(pattern, '(.)%.%-')
  local is_pattern_special = check_left ~= nil and prev ~= '%'
  if not is_pattern_special then return string.find(s, pattern, init) end

  -- Make match as small as possible
  local from, to = string.find(s, pattern, init)
  if from == nil then return end

  local cur_from, cur_to = from, to
  while cur_to == to do
    from, to = cur_from, cur_to
    cur_from, cur_to = string.find(s, pattern, cur_from + 1)
  end

  return from, to
end

H.cartesian_product = function(arr)
  if not (type(arr) == 'table' and #arr > 0) then return {} end
  arr = vim.tbl_map(function(x) return vim.islist(x) and x or { x } end, arr)

  local res, cur_item = {}, {}
  local process
  process = function(level)
    for i = 1, #arr[level] do
      table.insert(cur_item, arr[level][i])
      if level == #arr then
        -- Flatten array to allow tables as elements of step tables
        table.insert(res, H.tbl_flatten(cur_item))
      else
        process(level + 1)
      end
      table.remove(cur_item, #cur_item)
    end
  end

  process(1)
  return res
end

H.wrap_callable_table = function(x)
  if vim.is_callable(x) and type(x) == 'table' then
    return function(...) return x(...) end
  end
  return x
end

H.tbl_flatten = function(x) return vim.iter(x):flatten(math.huge):totable() end

-- LazyVim's which-key descriptions (lazyvim.util.mini.ai_whichkey)
function M.wk_spec()
  local objects = {
    [' '] = 'whitespace', ['"'] = '" string', ["'"] = "' string", ['('] = '() block', [')'] = '() block with ws',
    ['<'] = '<> block', ['>'] = '<> block with ws', ['?'] = 'user prompt', U = 'use/call without dot',
    ['['] = '[] block', [']'] = '[] block with ws', _ = 'underscore', ['`'] = '` string', a = 'argument',
    b = ')]} block', c = 'class', d = 'digit(s)', e = 'CamelCase / snake_case', f = 'function', g = 'entire file',
    i = 'indent', o = 'block, conditional, loop', q = [[quote `"']], t = 'tag', u = 'use/call',
    ['{'] = '{} block', ['}'] = '{} with ws',
  }
  local groups = { a = 'around', i = 'inside', an = 'next', ['in'] = 'next', al = 'last', il = 'last' }
  local ret, mode = {}, { 'o', 'x' }
  for prefix, group in pairs(groups) do
    ret[#ret + 1] = { prefix, lhs = prefix, desc = group, group = true, mode = mode }
    for id, desc in pairs(objects) do
      ret[#ret + 1] = { prefix .. id, lhs = prefix .. id, desc = desc, mode = mode }
    end
  end
  return ret
end

function M.setup()
  -- `remap` lets an unknown id fall back to user-defined mappings
  local function map(mode, lhs, rhs, desc)
    vim.keymap.set(mode, lhs, rhs, { expr = true, remap = true, silent = true, desc = desc })
  end
  map({ 'n', 'x', 'o' }, 'g[', function() return H.expr_motion('left') end, 'Move to left "around"')
  map({ 'n', 'x', 'o' }, 'g]', function() return H.expr_motion('right') end, 'Move to right "around"')
  for ai, name in pairs({ a = 'Around', i = 'Inside' }) do
    for suffix, method in pairs({ [''] = 'cover_or_next', n = 'next', l = 'prev' }) do
      local which = ({ n = ' next', l = ' last' })[suffix] or ''
      for _, mode in ipairs({ 'x', 'o' }) do
        map(mode, ai .. suffix, function() return H.expr_textobject(mode, ai, method) end, name .. which .. ' textobject')
      end
    end
  end
end

return M
