-- HTML and CSS typed end to end with the real servers, against what VS Code writes for the same keys.
-- nvim --headless -u nvim-config/init.lua "+luafile tests/web.lua" +qa!
local clipboard = table.concat(vim.fn.readfile("tests/clipboard.lua"), "\n")
load(clipboard)()
require("weld.lsp") -- puts Mason's servers in PATH
for _, name in ipairs({ "vscode-html-language-server", "vscode-css-language-server", "emmet-language-server" }) do
  if vim.fn.executable(name) == 0 and vim.fn.executable(vim.fn.stdpath("data") .. "/mason/bin/" .. name) == 0 then
    print("WEB_TEST_SKIPPED: " .. name .. " is not installed")
    return
  end
end

local dir = vim.fn.tempname()
vim.fn.mkdir(dir .. "/.git", "p")
vim.fn.mkdir(dir .. "/img", "p")
vim.fn.writefile({}, dir .. "/img/logo.png")
vim.fn.writefile(vim.split(clipboard, "\n"), dir .. "/clipboard.lua")
local child = vim.fn.jobstart({
  vim.v.progpath, "--embed", "--headless", "-i", "NONE", "-n",
  "--cmd", "luafile " .. dir .. "/clipboard.lua", "-u", vim.fn.fnamemodify("nvim-config/init.lua", ":p"),
}, { rpc = true, cwd = dir, env = { XDG_STATE_HOME = dir } })

local function lua(code, ...) return vim.rpcrequest(child, "nvim_exec_lua", code, { ... }) end
local function press(keys)
  vim.rpcrequest(child, "nvim_input", keys)
  lua("return true")
end
local function wait(what, code)
  assert(vim.wait(10000, function() return lua("return " .. code) end, 20), "timed out: " .. what)
end

local files = 0
--- Type into `text` at its `|`. "{menu}" and "{closed}" wait for the menu, "{pause}" for what comes on its own.
local function typing(ft, text, keys)
  press("<Esc><Esc>")
  files = files + 1
  local before, after = text:match("^(.-)|(.*)$")
  local path = ("%s/%d.%s"):format(dir, files, ft)
  vim.fn.writefile(vim.split(before .. after, "\n"), path)
  lua("vim.cmd('silent! %bdelete!') vim.cmd.edit(...)", path)
  for _, name in ipairs({ ft == "html" and "html" or "cssls", "emmet_language_server" }) do
    wait(name, ("(vim.lsp.get_clients({ bufnr = 0, name = %q })[1] or {}).initialized == true"):format(name))
  end
  press("i")
  local lines = vim.split(before, "\n")
  lua("vim.api.nvim_win_set_cursor(0, { ... })", #lines, #lines[#lines])
  vim.wait(50)
  for part, sync in (keys .. "{end}"):gmatch("(.-){(%l+)}") do
    -- One key at a time: typed at once, the menu would only see the last
    for key in part:gsub("<%u%w*>", function(name) return "\1" .. name .. "\1" end):gmatch("[^\1]+") do
      if key:match("^<%u%w*>$") then
        press(key)
      else
        for char in vim.gsplit(key, "") do
          press(char == "<" and "<lt>" or char)
          vim.wait(20)
        end
      end
    end
    if sync == "menu" then wait("menu for " .. keys, "require('weld.completion').is_open()") end
    if sync == "closed" then wait("closed menu for " .. keys, "not require('weld.completion').is_open()") end
    vim.wait(sync == "pause" and 500 or 150)
  end
  return table.concat(lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), "\n")
end

local function eq(got, want, what)
  assert(got == want, ("%s:\n--- want\n%s\n--- got\n%s"):format(what, want, got))
end
local function closed(what)
  assert(not lua("return require('weld.completion').is_open()"), what)
end

local function run()
  -- Emmet, with <CR> and with <Tab>, and nothing opens once it is written
  eq(typing("html", "<body>\n  |\n</body>", "ul>li*2{menu}<CR>{pause}"),
    "<body>\n  <ul>\n    <li></li>\n    <li></li>\n  </ul>\n</body>", "Emmet")
  closed("the menu stays closed after Emmet")
  eq(typing("html", "<body>\n  |\n</body>", ".card{menu}<Tab>{pause}x"), '<body>\n  <div class="card">x</div>\n</body>', "Emmet with <Tab>")
  eq(typing("css", ".a {\n  |\n}", "m10{menu}<CR>{closed}"), ".a {\n  margin: 10px;\n}", "Emmet in CSS")
  eq(typing("html", '<p style="|"></p>', "m10{menu}<CR>{closed}"), '<p style="margin: 10px;"></p>', "Emmet in a style attribute")

  -- The values come up after a property, and Emmet keeps out of them
  eq(typing("css", ".a {\n  |\n}", "displ{menu}<CR>{menu}fl{menu}<CR>{closed}"), ".a {\n  display: flex;\n}", "property and value")
  eq(typing("html", "<style>\n  .a {\n    |\n  }\n</style>", "displ{menu}<CR>{menu}fl{menu}<CR>{closed}"),
    "<style>\n  .a {\n    display: flex;\n  }\n</style>", "property and value in <style>")
  eq(typing("scss", "@mixin box { color: red }\n.a {\n  @include |\n}", "bo{menu}<CR>{closed}"),
    "@mixin box { color: red }\n.a {\n  @include box()\n}", "mixin")
  eq(typing("scss", "$brand: red;\n.a {\n  color: |;\n}", "$br{menu}<CR>{closed}"), "$brand: red;\n.a {\n  color: $brand;\n}", "SCSS variable")
  eq(typing("css", ":root { --brand: red }\n.a {\n  color: |;\n}", "--b{menu}<CR>{closed}"),
    ":root { --brand: red }\n.a {\n  color: var(--brand);\n}", "CSS variable")

  -- A brace opens a block, not the menu
  eq(typing("css", "|", ".a {{pause}<CR>top: 0;<CR>left: 1px;"), ".a {\n  top: 0;\n  left: 1px;\n}", "rule")
  typing("html", "<!-- | -->", "div{pause}")
  closed("no menu in comments")
  typing("css", ".a {\n  margin: |;\n}", "10{pause}")
  closed("no menu for a number")

  -- Scripts complete the page's own API, which needs lsp/html-server.js
  eq(typing("html", "<script>\n|\n</script>", "docum{menu}<CR>{closed}.getElementById{menu}<CR>{closed}"),
    "<script>\ndocument.getElementById\n</script>", "DOM")

  -- Quotes and end tags
  eq(typing("html", "<a|></a>", " href={pause}x"), '<a href="x"></a>', "quotes after =")
  eq(typing("html", "<a|></a>", ' href={pause}"x"'), '<a href="x"></a>', "quotes typed over the added ones")
  eq(typing("html", "<a|></a>", ' href="x"'), '<a href="x"></a>', "quotes typed at once")
  eq(typing("html", "<main>x|", "</{pause}"), "<main>x</main>", "end tag")
  eq(typing("html", '<img src="|">', "img/{menu}<CR>{closed}"), '<img src="img/logo.png">', "path")

  -- Enter
  eq(typing("html", "<body>\n  <div>|</div>\n</body>", "<CR>x"), "<body>\n  <div>\n    x\n  </div>\n</body>", "between two tags")
  eq(typing("html", "<div>\n  <p>x</p>|\n</div>", "<CR>y"), "<div>\n  <p>x</p>\n  y\n</div>", "after a tag")
  eq(typing("html", "<body>\n  <main>\n    x|\n</body>", "<CR></main>"), "<body>\n  <main>\n    x\n  </main>\n</body>", "end tag on its own line")
  eq(typing("html", "<style>|</style>", "<CR>x"), "<style>\n  x\n</style>", "into <style>")
  if lua("return require('weld.treesitter.install').current('css') ~= nil") then
    eq(typing("html", "<style>\n  |\n</style>", ".a {<CR>top: 0;<CR>&:hover {<CR>top: 1px;"),
      "<style>\n  .a {\n    top: 0;\n    &:hover {\n      top: 1px;\n    }\n  }\n</style>", "rules in <style>")
    eq(typing("html", "<style>\n|\n</style>", ".a {<CR>top: 0;"), "<style>\n.a {\n  top: 0;\n}\n</style>", "rules at the margin")
    assert(lua([[
      vim.treesitter.get_parser(0):parse(true)
      return vim.iter(vim.treesitter.get_captures_at_pos(0, 2, 3)):any(function(item)
        return item.lang == "css" and item.capture == "property"
      end)
    ]]), "CSS is highlighted in <style>")
  end
  eq(lua("return vim.v.errmsg"), "", "no errors")
end

local ok, err = pcall(run)
pcall(vim.fn.jobstop, child)
vim.fn.delete(dir, "rf")
if not ok then
  io.stderr:write("WEB_TEST_FAILED: " .. tostring(err) .. "\n")
  vim.cmd("cquit 1")
end
print("WEB_TEST_PASSED")
