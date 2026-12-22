-- `jj` leaves insert mode, with better-escape.nvim's semantics: the first `j` shows up at once, and
-- a second one typed within 'timeoutlen' takes it back together with the 'modified' flag it set.
local M = {}

local first -- { time, modified } of a `j` still waiting for its pair

function M.setup()
  -- Anything typed in between breaks the pair, even when it does not move the cursor.
  vim.on_key(function(_, typed)
    if first and typed ~= "" and typed ~= "j" then first = nil end
  end, vim.api.nvim_create_namespace("weld.editing"))

  vim.keymap.set("i", "j", function()
    local now = vim.uv.hrtime() / 1e6
    if first and now - first.time <= vim.o.timeoutlen then
      local flag = first.modified and "modified" or "nomodified"
      first = nil
      return "<BS><Cmd>setlocal " .. flag .. "<CR><Esc>"
    end
    first = { time = now, modified = vim.bo.modified }
    return "j"
  end, { expr = true, desc = "Escape with jj" })
end

return M
