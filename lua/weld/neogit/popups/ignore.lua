-- Derived from neogit (MIT, NeogitOrg)
local ask = require("weld.neogit.ask")
local git = require("weld.neogit.git")
local popup = require("weld.neogit.popup")

--- Add rules to file for paths the user picks; the paths are relative to dir of the worktree.
local function ignore(p, file, dir)
  local rules = vim.tbl_map(function(name)
    return dir and vim.startswith(name, dir .. "/") and name:sub(#dir + 2) or name
  end, git.unique(git.merge(p.env.paths, (git.query({ "ls-files", "--others", "--exclude-standard" })))))
  local picked = ask.pick(rules, { multi = true, prompt = "File or pattern to ignore" })
  if not picked or #picked == 0 then
    return
  end
  vim.fn.mkdir(vim.fs.dirname(file), "p")
  local f, err = io.open(file, "a+")
  if not f then
    git.error(err)
    return
  end
  -- Start on a line of its own when the last one has no end.
  local size = f:seek("end")
  if size > 0 then
    f:seek("set", size - 1)
    if f:read(1) ~= "\n" then
      f:write("\n")
    end
  end
  f:write(table.concat(picked, "\n"), "\n")
  f:close()
end

return function(env)
  local excludes = git.config("core.excludesfile", "global")
  popup.open({
    name = "NeogitIgnorePopup",
    actions = {
      {
        "Gitignore",
        { "t", "shared at top-level            (.gitignore)", function(p)
          ignore(p, git.state.root .. "/.gitignore")
        end },
        { "s", "shared in sub-directory        (path/to/.gitignore)", function(p)
          local dir = ask.input("Ignore sub-directory", { completion = "dir" })
          if dir then
            dir = vim.fs.normalize(vim.fn.fnamemodify(dir, ":p")):gsub("/$", "")
            ignore(p, dir .. "/.gitignore", vim.fs.relpath(git.state.root, dir))
          end
        end },
        { "p", "privately for this repository  (.git/info/exclude)", function(p)
          ignore(p, git.state.commondir .. "/info/exclude")
        end },
        excludes ~= nil and {
          "g",
          ("privately for all repositories (%s)"):format(vim.fn.fnamemodify(vim.fn.expand(excludes or ""), ":~")),
          function(p)
            ignore(p, vim.fs.normalize(excludes))
          end,
        },
      },
    },
    env = env,
  })
end
