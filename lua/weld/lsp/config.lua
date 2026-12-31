-- Derived from snacks.nvim (Apache-2.0, folke): the `lsp_config` picker
local M = {}

local function names()
  local seen = {}
  for _, file in ipairs(vim.api.nvim_get_runtime_file("lsp/*.lua", true)) do
    seen[vim.fs.basename(file):gsub("%.lua$", "")] = true
  end
  for _, client in ipairs(vim.lsp.get_clients()) do
    seen[client.name] = true
  end
  return vim.tbl_keys(seen)
end

local function preview(item)
  local config, lines = item.config, { "# `" .. item.name .. "`", "" }
  local function add(fmt, ...)
    vim.list_extend(lines, vim.split(fmt:format(...), "\n"))
  end
  local function list(values)
    return "`" .. table.concat(vim.tbl_map(vim.inspect, values), "`, `") .. "`"
  end
  local function block(title, value)
    if value and not vim.tbl_isempty(value) then
      add("- **%s**:\n```lua\n%s\n```", title, vim.inspect(value))
    end
  end
  add("- **cmd**: `%s`", type(config.cmd) == "table" and table.concat(config.cmd, " ") or "<function>")
  if item.bin ~= "" then
    add("- **installed**: `%s`", vim.fn.fnamemodify(item.bin, ":~"))
    add("- **enabled**: %s", item.enabled and "yes" or "no")
  else
    add("- **installed**: not installed")
  end
  if config.filetypes then
    add("- **filetypes**: %s", list(config.filetypes))
  end
  if config.root_markers then
    add("- **root markers**: %s", list(config.root_markers))
  end
  for _, client in ipairs(item.clients) do
    add("\n## Client [id=%d]\n", client.id)
    for key, value in vim.spairs(client.server_info or {}) do
      add("- **%s**: `%s`", key, value)
    end
    local roots = vim.tbl_map(function(folder)
      return vim.fn.fnamemodify(vim.uri_to_fname(folder.uri), ":~")
    end, client.workspace_folders or {})
    if #roots > 0 then
      add("- **workspace**: %s", list(roots))
    end
    add("- **buffers**: %s", list(vim.tbl_keys(client.attached_buffers)))
    add("- **server capabilities**:")
    for name, value in vim.spairs(client.server_capabilities) do
      if value then
        add("  * **%s**", name)
        for _, detail in ipairs(type(value) == "table" and (value.commands or value.codeActionKinds) or {}) do
          add("    - `%s`", detail)
        end
      end
    end
    local dynamic = vim.tbl_get(client, "dynamic_capabilities", "capabilities") or {}
    if next(dynamic) then
      add("- **dynamic capabilities**: %s", list(vim.tbl_keys(dynamic)))
    end
    block("settings", client.settings)
    block("init options", client.config.init_options)
  end
  return lines
end

function M.pick()
  local buf = vim.api.nvim_get_current_buf()
  local items = {}
  for _, name in ipairs(names()) do
    local clients = vim.lsp.get_clients({ name = name })
    local config = clients[1] and clients[1].config or vim.lsp.config[name] or {}
    local item = {
      name = name,
      clients = clients,
      config = config,
      bin = config.cmd and vim.fn.exepath(require("weld.lsp").executable(config)) or "",
      enabled = #clients > 0 or vim.lsp.is_enabled(name),
      here = vim.iter(clients):any(function(client)
        return client.attached_buffers[buf] ~= nil
      end),
    }
    item.rank = item.here and 1 or #clients > 0 and 2 or item.enabled and 3 or item.bin ~= "" and 4 or 5
    items[#items + 1] = item
  end
  table.sort(items, function(a, b)
    if a.rank ~= b.rank then
      return a.rank < b.rank
    end
    return a.name < b.name
  end)
  local signs = {
    { "󰖩 ", "DiagnosticOk" }, -- attached here
    { "󰖩 ", "DiagnosticHint" }, -- attached to another buffer
    { " ", "DiagnosticInfo" }, -- enabled
    { " ", "DiagnosticWarn" }, -- installed only
    { " ", "DiagnosticError" }, -- not installed
  }
  local icons = require("weld.icons")
  local rows = vim.tbl_map(function(item)
    local sign, hl = unpack(signs[item.rank])
    local display = ("%s%-20s"):format(sign, item.name)
    local highlights = { { 0, #sign, hl } }
    for _, ft in ipairs(item.config.filetypes or {}) do
      local icon, icon_hl = icons.file(nil, ft)
      highlights[#highlights + 1] = { #display + 1, #display + 1 + #icon, icon_hl }
      display = display .. " " .. icon .. " " .. ft
      highlights[#highlights + 1] = { #display - #ft, #display, "Comment" }
    end
    return {
      text = display:sub(#sign + 1),
      match_offset = #sign,
      display = display,
      highlights = highlights,
      preview_lines = preview(item),
      preview_ft = "markdown",
      preview_title = item.name,
    }
  end, items)
  require("weld.picker.ui").open({
    title = "Lsp Config",
    mode = "static",
    on_open = function(session)
      session:set_items(rows)
    end,
    on_confirm = function() end,
  })
end

return M
