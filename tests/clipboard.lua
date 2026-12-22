-- In-memory clipboard, so the suites never write to the user's real one.
local saved = {}
local function copy(reg)
  return function(lines, kind)
    saved[reg] = { lines, kind }
  end
end
local function paste(reg)
  return function()
    return saved[reg] or { { "" }, "v" }
  end
end
vim.g.clipboard = {
  name = "test",
  copy = { ["+"] = copy("+"), ["*"] = copy("*") },
  paste = { ["+"] = paste("+"), ["*"] = paste("*") },
}
