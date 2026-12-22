-- Derived from neogit (MIT, NeogitOrg)
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

local function yank(key)
  return function(p)
    if p.env[key] then
      vim.fn.setreg("+", p.env[key])
      git.info(("Copied %s to clipboard."):format(key))
    end
  end
end

return function(env)
  popup.open({
    name = "NeogitYankPopup",
    actions = {
      {
        "Yank Commit info",
        { "Y", "Hash", yank("hash") },
        { "s", "Subject", yank("subject") },
        { "m", "Message (subject and body)", yank("message") },
        { "b", "Message body", yank("body") },
        env.url ~= nil and { "u", "URL", yank("url") },
        { "d", "Diff", yank("diff") },
        { "a", "Author", yank("author") },
        env.tags ~= "" and { "t", "Tags", yank("tags") },
      },
    },
    env = env,
  })
end
