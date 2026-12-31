-- Derived from nvim-lspconfig (Apache-2.0, Neovim contributors): lsp/rust_analyzer
local workspaces = {} ---@type table<string, string>

local home = vim.fs.normalize("~")
local libraries = {
  (vim.env.RUSTUP_HOME or home .. "/.rustup") .. "/toolchains",
  (vim.env.CARGO_HOME or home .. "/.cargo") .. "/registry/src",
  (vim.env.CARGO_HOME or home .. "/.cargo") .. "/git/checkouts",
}
local env = { RUSTUP_AUTO_INSTALL = "0" }

-- A toolchain from the system package manager keeps the standard library outside of rustup.
local asked_sysroot = false
local function detect_sysroot()
  if asked_sysroot then
    return
  end
  asked_sysroot = true
  pcall(vim.system, { "rustc", "--print", "sysroot" }, { text = true, env = env }, function(res)
    local dir = vim.trim(res.stdout or "")
    if res.code == 0 and dir ~= "" then
      libraries[#libraries + 1] = dir .. "/lib/rustlib/src/rust/library"
    end
  end)
end

return {
  cmd = { "rust-analyzer" },
  filetypes = { "rust" },
  root_dir = function(buf, on_dir)
    if vim.fn.executable("cargo") ~= 1 then
      return vim.notify_once("rust_analyzer: `cargo` is not installed", vim.log.levels.WARN)
    end
    detect_sysroot()
    local file = vim.api.nvim_buf_get_name(buf)

    -- Dependencies and the standard library belong to the workspace they were opened from.
    for _, dir in ipairs(libraries) do
      local clients = vim.fs.relpath(dir, file) and vim.lsp.get_clients({ name = "rust_analyzer" }) or {}
      if #clients > 0 then
        return on_dir(clients[#clients].root_dir)
      end
    end

    local crate = vim.fs.root(file, "Cargo.toml")
    if not crate then
      return on_dir(vim.fs.root(file, "rust-project.json") or vim.fs.root(file, ".git"))
    elseif workspaces[crate] then
      return on_dir(workspaces[crate])
    end

    -- Only cargo knows the workspace of a crate: `members` takes globs and `exclude`.
    local manifest = crate .. "/Cargo.toml"
    local cmd = { "cargo", "metadata", "--no-deps", "--format-version", "1", "--manifest-path", manifest }
    vim.system(cmd, { text = true, env = env }, function(res)
      vim.schedule(function()
        if res.code ~= 0 then
          local msg = ("rust_analyzer: cargo cannot read %s\n%s"):format(manifest, vim.trim(res.stderr or ""))
          return vim.notify(msg, vim.log.levels.ERROR)
        end
        local ok, metadata = pcall(vim.json.decode, res.stdout)
        workspaces[crate] = vim.fs.normalize(ok and metadata.workspace_root or crate)
        on_dir(workspaces[crate])
      end)
    end)
  end,
}
