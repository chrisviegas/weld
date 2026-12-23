-- Derived from neogit (MIT, NeogitOrg)
-- Popups: switches, options and git variables above columns of actions.
--
-- open{ name, args = {...}, config = {...}, actions = {{...}, ...}, env, highlight, bold }
--   args and config: heading strings, switch{}, option{} and variable{}
--   actions: columns of heading strings, {} (a gap) and { keys, description, fn(popup), stay = };
--     neogit lists some actions it doesn't have: those come without fn
-- An action or argument that doesn't apply is false.
local M = {}

local api = vim.api
local ask = require("weld.neogit.ask")
local git = require("weld.neogit.git")
local look = require("weld.git.look")
local settings = require("weld.neogit.settings")
local ui = require("weld.neogit.ui")
local async = require("weld.git.repo").async

local Popup = {}
Popup.__index = Popup

local function set(list)
  local out = {}
  for _, v in ipairs(list or {}) do
    out[v] = true
  end
  return out
end

--- opts: on, internal, prefix ("--"), key_prefix ("-"), suffix, options, ask, forget, incompatible, dependent
function M.switch(key, cli, description, opts)
  return vim.tbl_extend("force", { prefix = "--", suffix = "", key_prefix = "-" }, opts or {}, {
    type = "switch",
    key = key,
    cli = cli,
    base = cli,
    description = description,
  })
end

--- opts: prefix, key_prefix ("="), separator, choices, fn(popup, option), incompatible, dependent
function M.option(key, cli, value, description, opts)
  return vim.tbl_extend("force", { prefix = "--", key_prefix = "=", separator = "=" }, opts or {}, {
    type = "option",
    key = key,
    cli = cli,
    value = value,
    description = description,
  })
end

--- A git variable. opts: options ({value, display, condition}), fn(popup, variable), passive
function M.variable(key, name, opts)
  return vim.tbl_extend("force", { key = key, name = name, value = git.config(name) or "" }, opts or {})
end

function Popup:setting(arg)
  return self.name .. "--" .. (arg.options and arg.suffix or arg.cli)
end

function Popup:load(arg)
  if arg.type == "option" then
    arg.value = settings.get(self:setting(arg), arg.value)
  elseif arg.options then
    arg.enabled = settings.get(self:setting(arg), "") ~= ""
    arg.cli = settings.get(self:setting(arg), arg.cli)
    arg.value = arg.cli
  else
    arg.enabled = settings.get(self:setting(arg), arg.on or false)
    if arg.on and type(arg.on) == "string" then
      arg.enabled, arg.cli = true, arg.cli .. arg.on
    end
  end
end

--- Arguments for git, in the order shown.
function Popup:arguments()
  local out = {}
  for _, arg in ipairs(self.args) do
    if arg.type == "switch" and arg.enabled and not arg.internal then
      out[#out + 1] = arg.prefix .. arg.cli .. arg.suffix
    elseif arg.type == "option" and arg.cli ~= "" and (arg.value or "") ~= "" then
      out[#out + 1] = arg.prefix .. arg.cli .. "=" .. arg.value
    end
  end
  return out
end

--- {[cli] = true} of the enabled switches that are not for git.
function Popup:internal()
  local out = {}
  for _, arg in ipairs(self.args) do
    if arg.type == "switch" and arg.enabled and arg.internal then
      out[arg.cli] = true
    end
  end
  return out
end

local function next_value(options, value)
  local values = {}
  for _, o in ipairs(options) do
    if not o.condition or o.condition() then
      values[#values + 1] = o.value
    end
  end
  for i, v in ipairs(values) do
    if v == value then
      return values[i + 1] or values[1]
    end
  end
  return values[1]
end

function Popup:disable(names)
  names = set(names)
  for _, arg in ipairs(self.args) do
    if names[arg.cli] then
      if arg.type == "switch" and arg.enabled then
        self:toggle(arg)
      elseif arg.type == "option" and (arg.value or "") ~= "" then
        self:set_option(arg)
      end
    end
  end
end

function Popup:toggle(arg)
  if arg.options then
    arg.cli = next_value(arg.options, arg.cli)
    arg.value, arg.enabled = arg.cli, arg.cli ~= ""
    settings.set(self:setting(arg), arg.cli)
    return
  end
  arg.enabled = not arg.enabled
  if arg.ask then
    local value = arg.enabled and ask.input(arg.prefix .. arg.base, { separator = "" })
    arg.cli = arg.base .. (value or "")
  end
  if not arg.forget then
    settings.set(self:setting(arg), arg.enabled)
  end
  self:disable(arg.enabled and arg.incompatible or not arg.enabled and arg.dependent or nil)
end

--- Clear the option when it is set, or else ask for a value.
function Popup:set_option(option)
  if (option.value or "") ~= "" then
    option.value = ""
  elseif option.choices then
    option.value = ask.pick(option.choices, { prompt = option.description, refocus = false })
  elseif option.fn then
    option.value = option.fn(self, option)
  else
    option.value = ask.input(option.cli, { separator = "=" })
  end
  settings.set(self:setting(option), option.value)
  self:disable((option.value or "") ~= "" and option.incompatible or (option.value or "") == "" and option.dependent or nil)
end

function Popup:set_variable(variable)
  if variable.options then
    variable.value = next_value(variable.options, variable.value)
    git.set_config(variable.name, variable.value)
  elseif variable.fn then
    variable.value = variable.fn(self, variable)
  else
    variable.value = ask.input(variable.name, { default = variable.value }) or variable.value
    git.set_config(variable.name, variable.value)
  end
  for _, v in ipairs(self.config) do
    if v.passive then
      v.value = git.config(v.name) or v.value
    end
  end
end

-- Rendering ----------------------------------------------------------------------------------

local function choices(item, prefix, suffix)
  local segs, on = {}, false
  for _, o in ipairs(item.options) do
    if o.display ~= "" and (not o.condition or o.condition()) then
      if #segs > 0 then
        segs[#segs + 1] = { prefix and "|" or "  ", "NeogitPopupConfigDisabled" }
      end
      local current = item.value == o.value
      on = on or current
      segs[#segs + 1] = { o.display, current and "NeogitPopupConfigEnabled" or "NeogitPopupConfigDisabled" }
    end
  end
  local hl = on and "NeogitPopupConfigEnabled" or "NeogitPopupConfigDisabled"
  return git.merge(prefix and { { prefix, hl } }, segs, suffix and { { suffix, hl } })
end

function Popup:nodes()
  local nodes = { ui.blank() }
  local names, descriptions = 0, 0 -- the widest ones: what follows them is a column
  for _, v in ipairs(self.config) do
    names = math.max(names, type(v) == "table" and api.nvim_strwidth(v.name) or 0)
  end
  for _, arg in ipairs(self.args) do
    descriptions = math.max(descriptions, type(arg) == "table" and api.nvim_strwidth(arg.description) or 0)
  end
  local function column(text, width)
    return "  " .. text .. (" "):rep(width - api.nvim_strwidth(text) + 3)
  end
  local function title(text)
    nodes[#nodes + 1] = ui.line({ { text, "NeogitPopupSectionTitle" } })
  end
  if #self.config > 0 then
    if type(self.config[1]) ~= "string" then
      title("Variables")
    end
    for _, v in ipairs(self.config) do
      if type(v) == "string" then
        title(v)
      else
        local value = v.options and choices(v)
          or (v.value or "") == "" and { { "unset", "NeogitPopupConfigDisabled" } }
          or { { v.value, v.hl or "NeogitPopupConfigEnabled" } }
        nodes[#nodes + 1] = ui.line(
          git.merge({
            { v.passive and " " or table.concat(vim.split(v.key, ""), " "), "NeogitPopupConfigKey" },
            { column(v.name, names), "WeldMuted" },
          }, value),
          { arg = v }
        )
      end
    end
    nodes[#nodes + 1] = ui.blank()
  end
  if #self.args > 0 then
    if type(self.args[1]) ~= "string" then
      title("Arguments")
    end
    for i, arg in ipairs(self.args) do
      if type(arg) == "string" then
        if i > 1 then
          nodes[#nodes + 1] = ui.blank()
        end
        title(arg)
      else
        local value
        local on = arg.type == "switch" and arg.enabled or arg.type == "option" and (arg.value or "") ~= ""
        if arg.type == "option" then
          local hl = on and "NeogitPopupOptionEnabled" or "NeogitPopupOptionDisabled"
          value = { { arg.prefix .. arg.cli .. arg.separator .. (arg.value or ""), hl } }
        elseif arg.options then
          value = choices(arg, arg.prefix, arg.suffix)
        else
          value = { { arg.prefix .. arg.cli, arg.enabled and "NeogitPopupSwitchEnabled" or "NeogitPopupSwitchDisabled" } }
        end
        local key_hl = arg.type == "option" and "NeogitPopupOptionKey" or "NeogitPopupSwitchKey"
        nodes[#nodes + 1] = ui.line(
          git.merge({ { arg.key_prefix .. arg.key, key_hl }, { column(arg.description, descriptions), not on and "WeldMuted" or nil } }, value),
          { arg = arg }
        )
      end
    end
    nodes[#nodes + 1] = ui.blank()
  end

  local cells, widths, rows = {}, {}, 0
  for c, group in ipairs(self.actions) do
    cells[c], widths[c] = {}, 0
    for r, action in ipairs(group) do
      local segs
      if type(action) == "string" then
        segs = { { action, "NeogitPopupSectionTitle" } }
      elseif not action[1] then
        segs = {}
      else
        segs = {}
        local off = not action[3] and "NeogitPopupActionDisabled" or nil
        for i, key in ipairs(type(action[1]) == "table" and action[1] or { action[1] }) do
          vim.list_extend(segs, { { i > 1 and "," or "", off }, { key, off or "NeogitPopupActionKey" } })
        end
        segs[#segs + 1] = { "  " .. action[2], off }
      end
      local width = 0
      for _, s in ipairs(segs) do
        width = width + api.nvim_strwidth(s[1])
      end
      cells[c][r] = { segs = segs, width = width }
      widths[c] = math.max(widths[c], width)
    end
    rows = math.max(rows, #group)
  end
  for r = 1, rows do
    local segs = {}
    for c = 1, #cells do
      local cell = cells[c][r] or { segs = {}, width = 0 }
      vim.list_extend(segs, cell.segs)
      segs[#segs + 1] = { (" "):rep(widths[c] - cell.width + (c == #cells and 0 or 4)) }
    end
    nodes[#nodes + 1] = ui.line(segs)
  end
  return nodes
end

-- Behaviour ----------------------------------------------------------------------------------

local keypad = { ["-"] = "<kMinus>", ["="] = "<kEqual>", ["+"] = "<kPlus>", ["<kMinus>"] = "-", ["<kEqual>"] = "=", ["<kPlus>"] = "+" }
local running, waiting = false, {}

--- One action at a time: the next one waits for the one that runs.
local function exclusive(fn)
  if running then
    table.insert(waiting, fn)
    return
  end
  running = true
  async(function()
    local ok, err = xpcall(fn, debug.traceback)
    running = false
    if not ok then
      git.error(err)
    end
    require("weld.neogit.status").refresh()
    local after = table.remove(waiting, 1)
    if after then
      exclusive(after)
    end
  end)
end

--- As wide and high as its text.
function Popup:fit()
  local width = 0
  for _, line in ipairs(self.view.lines) do
    local used = 0
    for _, seg in ipairs(line.segs) do
      used = used + api.nvim_strwidth(seg[1] or "")
    end
    width = math.max(width, used)
  end
  look.resize(self.view.win, { width = width, height = #self.view.lines + 1 })
end

function Popup:close()
  if self.view then
    local view = self.view
    self.view = nil
    view:close()
  end
end

function Popup:change(arg)
  async(function()
    self.asking = true
    local ok, err = xpcall(function()
      if arg.type == "switch" then
        self:toggle(arg)
      elseif arg.type == "option" then
        self:set_option(arg)
      elseif not arg.passive then
        self:set_variable(arg)
        require("weld.neogit.status").refresh()
      end
    end, debug.traceback)
    self.asking = false
    if self.view and self.view:valid() then
      self.view:focus()
      self.view:render()
      self:fit()
    end
    if not ok then
      git.error(err)
    end
  end)
end

function Popup:maps()
  local maps = {}
  maps.q = function()
    self:close()
  end
  maps["<esc>"] = maps.q
  maps["<tab>"] = function(view)
    local arg = view:get("arg")
    if arg then
      self:change(arg)
    end
  end
  local prefixes = {}
  for _, arg in ipairs(self.args) do
    if type(arg) == "table" then
      prefixes[arg.key_prefix] = prefixes[arg.key_prefix] or {}
      prefixes[arg.key_prefix][arg.key] = arg
    end
  end
  for prefix, args in pairs(prefixes) do
    maps[prefix] = function()
      local char = vim.fn.keytrans(vim.fn.getcharstr())
      local arg = args[keypad[char] or char]
      if arg then
        self:change(arg)
      end
    end
    maps[keypad[prefix] or prefix] = maps[prefix]
  end
  for _, v in ipairs(self.config) do
    if type(v) == "table" and not v.passive then
      maps[v.key] = function()
        self:change(v)
      end
    end
  end
  for _, group in ipairs(self.actions) do
    for _, action in ipairs(group) do
      if type(action) == "table" and action[1] then
        for _, key in ipairs(type(action[1]) == "table" and action[1] or { action[1] }) do
          maps[key] = function()
            if not action[3] then
              git.warn(action[2] .. " has not been implemented yet")
              return
            end
            if not action.stay then
              self:close()
            end
            exclusive(function()
              action[3](self)
            end)
          end
        end
      end
    end
  end
  return maps
end

local function present(list)
  return vim.tbl_filter(function(v)
    return v
  end, list or {})
end

local current

--- Open a popup. Runs in a task.
function M.open(def)
  local self = setmetatable({
    name = def.name,
    args = present(def.args),
    config = present(def.config),
    actions = vim.tbl_map(present, present(def.actions)),
    env = def.env or {},
  }, Popup)
  for _, arg in ipairs(self.args) do
    if type(arg) == "table" then
      self:load(arg)
    end
  end
  if current then
    current:close()
  end
  current = self
  self.view = ui.open({
    name = def.name,
    ft = "NeogitPopup",
    kind = "popup",
    title = def.name:match("^Neogit(.-)Popup$"):gsub("(%l)(%u)", "%1 %2"),
    hints = { { "esc", "close" } },
    pill = function(row)
      return self.view and self.view:get("arg", row) ~= nil
    end,
    maps = { n = self:maps() },
    render = function()
      return self:nodes()
    end,
    autocmds = {
      WinLeave = function()
        if not self.asking then
          vim.schedule(function()
            self:close()
          end)
        end
      end,
    },
    on_close = function()
      self.view = nil
    end,
  })
  local win = self.view.win
  self:fit()
  for _, name in ipairs(def.highlight or { git.state.branch or git.state.head }) do
    vim.fn.matchadd("NeogitPopupBranchName", name, 100, -1, { window = win })
  end
  for _, name in ipairs(def.bold or {}) do
    vim.fn.matchadd("NeogitPopupBold", name, 100, -1, { window = win })
  end
  return self
end

return M
