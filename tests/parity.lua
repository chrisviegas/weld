-- Compares weld against key maps, options and LSP servers recorded from the real LazyVim setup
-- (tests/fixtures/lazyvim/<file>.json). Needs git and the language servers installed.
-- Run: nvim --headless -u nvim-config/init.lua "+luafile tests/parity.lua"
local here = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
dofile(here .. "/clipboard.lua")

-- Left out on purpose. Everything else recorded from LazyVim has to exist here.
local skipped = {
  ["n <Space>D"] = "DBUI",
  ["n <Space>L"] = "LazyVim changelog",
  ["n <Space>l"] = "lazy.nvim UI",
  ["n <Space>cm"] = "Mason UI",
  ["n <Space>sp"] = "lazy.nvim plugin specs",
  ["n <Space>gn"] = "Neogit: the git page is on gg",
  ["n <Space>gN"] = "Neogit: the git page is on gg",
  ["n <Space>gG"] = "Lazygit: the git page is on gg",
  ["n <Space>gL"] = "the commits are a list of the git page, on gl",
}

-- The island instead of a statusline, and the thin cursor of a field in the command line
local changed = {
  laststatus = "0",
  showtabline = "2",
  guicursor = "n-v-c-sm:block,i-ci-ve:ver25,r-cr-o:hor20,t:block-blinkon500-blinkoff500-TermCursor,c:ver25",
}

local samples = {
  ["a.lua"] = "local M = {}\nreturn M\n",
  ["a.md"] = "# title\n",
  ["a.py"] = "def foo(a):\n    return a\n",
  ["a.ts"] = "export const a = 1\n",
  ["main.go"] = "package main\n\nfunc main() {}\n",
}
local extra = { ["go.mod"] = "module t\n\ngo 1.22\n", ["package.json"] = "{}\n", ["tsconfig.json"] = "{}\n" }

local dir = vim.fn.tempname()
vim.fn.mkdir(dir, "p")
for name, text in pairs(vim.tbl_extend("error", samples, extra)) do
  vim.fn.writefile(vim.split(text, "\n"), vim.fs.joinpath(dir, name), "b")
end
vim.fn.system({ "git", "-C", dir, "init", "-q" })
vim.fn.system({ "git", "-C", dir, "add", "." })
vim.fn.system({ "git", "-C", dir, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "init" })
vim.cmd.cd(vim.fn.fnameescape(dir))

local function maps()
  local ret = {}
  for _, mode in ipairs({ "n", "x", "s", "o", "i", "c", "t" }) do
    for _, list in ipairs({ vim.api.nvim_get_keymap(mode), vim.api.nvim_buf_get_keymap(0, mode) }) do
      for _, m in ipairs(list) do
        ret[mode .. " " .. vim.fn.keytrans(vim.api.nvim_replace_termcodes(m.lhs, true, true, true))] = true
      end
    end
  end
  return ret
end

local problems, reported = {}, {}
local function problem(...)
  problems[#problems + 1] = table.concat({ ... }, " ")
end

for file in vim.spairs(samples) do -- a.lua first: Python's ftplugin changes global options
  local want = vim.json.decode(table.concat(vim.fn.readfile(here .. "/fixtures/lazyvim/" .. file .. ".json"), "\n"))
  vim.cmd.edit(vim.fs.joinpath(dir, file))
  local function clients()
    local names = vim.tbl_map(function(c)
      return c.name
    end, vim.lsp.get_clients({ bufnr = 0 }))
    table.sort(names)
    return names
  end
  local missing
  vim.wait(20000, function()
    missing = {}
    local have = maps()
    for key, desc in pairs(want.maps) do
      if not have[key] and not skipped[key] then
        missing[#missing + 1] = key .. " | " .. desc
      end
    end
    return #missing == 0 and vim.deep_equal(clients(), want.clients)
  end, 200)
  table.sort(missing)
  for _, m in ipairs(missing) do
    if not reported[m] then
      reported[m] = true
      problem(file, "missing map:", m)
    end
  end
  if not vim.deep_equal(clients(), want.clients) then
    problem(file, "LSP servers:", vim.inspect(clients()), "expected", vim.inspect(want.clients))
  end
  for name, value in pairs(want.opts or {}) do
    value = changed[name] or value
    if tostring(vim.o[name]) ~= value then
      problem(file, "option", name, "is", tostring(vim.o[name]), "expected", value)
    end
  end
end

if #problems > 0 then
  io.stderr:write(table.concat(problems, "\n") .. "\nWELD_PARITY_FAILED: " .. #problems .. "\n")
  vim.cmd("cq 1")
end
print("WELD_PARITY_PASSED")
vim.cmd("qa!")
