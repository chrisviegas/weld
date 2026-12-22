-- Zero-plugin SchemaStore catalog loader for jsonls & yamlls.
-- Resolution order (cached in memory after first load):
--   1. Local cached catalog JSON: stdpath("data") .. "/weld/schemastore/catalog.json"
--   2. Local SchemaStore.nvim catalog.lua (loaded via loadfile, zero lazy.nvim dependency)
--   3. Curated built-in fallback list (~30 high-value schemas)
local M = {}

local CATALOG_URL = "https://www.schemastore.org/api/json/catalog.json"

M._paths = {
  cache = vim.fn.stdpath("data") .. "/weld/schemastore/catalog.json",
  lazy_catalog = vim.fn.expand("~/.local/share/nvim/lazy/SchemaStore.nvim/lua/schemastore/catalog.lua"),
}

local BUILTIN_SCHEMAS = {
  {
    name = "package.json",
    description = "NPM configuration file",
    fileMatch = { "package.json" },
    url = "https://json.schemastore.org/package.json",
  },
  {
    name = "tsconfig.json",
    description = "TypeScript compiler configuration file",
    fileMatch = { "tsconfig.json", "tsconfig.*.json", "jsconfig.json", "jsconfig.*.json" },
    url = "https://json.schemastore.org/tsconfig.json",
  },
  {
    name = "docker-compose",
    description = "Docker Compose specification",
    fileMatch = {
      "docker-compose.yml",
      "docker-compose.yaml",
      "docker-compose.*.yml",
      "docker-compose.*.yaml",
      "compose.yml",
      "compose.yaml",
      "compose.*.yml",
      "compose.*.yaml",
    },
    url = "https://raw.githubusercontent.com/compose-spec/compose-spec/master/schema/compose-spec.json",
  },
  {
    name = "GitHub Workflow",
    description = "GitHub Actions workflow file",
    fileMatch = { ".github/workflows/*.yml", ".github/workflows/*.yaml" },
    url = "https://json.schemastore.org/github-workflow.json",
  },
  {
    name = "GitHub Action",
    description = "GitHub Actions action metadata file",
    fileMatch = { "action.yml", "action.yaml", ".github/actions/**/action.yml", ".github/actions/**/action.yaml" },
    url = "https://json.schemastore.org/github-action.json",
  },
  {
    name = "GitHub Dependabot",
    description = "GitHub Dependabot configuration file",
    fileMatch = { ".github/dependabot.yml", ".github/dependabot.yaml" },
    url = "https://json.schemastore.org/dependabot-2.0.json",
  },
  {
    name = "ESLint",
    description = "ESLint configuration file",
    fileMatch = { ".eslintrc", ".eslintrc.json", ".eslintrc.yml", ".eslintrc.yaml" },
    url = "https://json.schemastore.org/eslintrc.json",
  },
  {
    name = "Prettier",
    description = "Prettier configuration file",
    fileMatch = { ".prettierrc", ".prettierrc.json", ".prettierrc.yml", ".prettierrc.yaml" },
    url = "https://json.schemastore.org/prettierrc.json",
  },
  {
    name = "Biome",
    description = "Biome configuration file",
    fileMatch = { "biome.json", "biome.jsonc" },
    url = "https://biomejs.dev/schemas/latest/schema.json",
  },
  {
    name = "Dev Container",
    description = "Development Container configuration",
    fileMatch = { ".devcontainer/devcontainer.json", ".devcontainer/**/devcontainer.json", "devcontainer.json" },
    url = "https://raw.githubusercontent.com/devcontainers/spec/main/schemas/devContainer.schema.json",
  },
  {
    name = "mise",
    description = "mise-en-place configuration file",
    fileMatch = { "mise.toml", ".mise.toml", "mise.*.toml", ".mise.*.toml" },
    url = "https://mise.jdx.dev/schema/mise.json",
  },
  {
    name = "Renovate",
    description = "Renovate configuration file",
    fileMatch = { "renovate.json", "renovate.json5", ".renovaterc", ".renovaterc.json", ".github/renovate.json" },
    url = "https://docs.renovatebot.com/renovate-schema.json",
  },
  {
    name = "OpenAPI 3.1",
    description = "OpenAPI specification",
    fileMatch = { "*openapi*.yml", "*openapi*.yaml", "*openapi*.json", "*swagger*.yml", "*swagger*.yaml", "*swagger*.json" },
    url = "https://raw.githubusercontent.com/OAI/OpenAPI-Specification/main/schemas/v3.1/schema.json",
  },
  {
    name = "Kustomization",
    description = "Kubernetes Kustomize configuration",
    fileMatch = { "kustomization.yaml", "kustomization.yml" },
    url = "https://json.schemastore.org/kustomization.json",
  },
  {
    name = "Helm Chart.yaml",
    description = "Helm chart metadata",
    fileMatch = { "Chart.yaml", "Chart.yml" },
    url = "https://json.schemastore.org/chart.json",
  },
  {
    name = "GitLab CI",
    description = "GitLab CI/CD pipeline configuration",
    fileMatch = { ".gitlab-ci.yml", ".gitlab-ci.yaml", "*.gitlab-ci.yml", "*.gitlab-ci.yaml" },
    url = "https://gitlab.com/gitlab-org/gitlab/-/raw/master/app/assets/javascripts/editor/schema/ci.json",
  },
  {
    name = "golangci-lint",
    description = "golangci-lint configuration file",
    fileMatch = { ".golangci.yml", ".golangci.yaml", ".golangci.json", ".golangci.toml" },
    url = "https://golangci-lint.run/jsonschema/golangci.jsonschema.json",
  },
  {
    name = "pyproject.toml",
    description = "Python project metadata and tool configuration",
    fileMatch = { "pyproject.toml" },
    url = "https://json.schemastore.org/pyproject.json",
  },
  {
    name = "Cargo.toml",
    description = "Rust Cargo manifest",
    fileMatch = { "Cargo.toml" },
    url = "https://json.schemastore.org/cargo.json",
  },
  {
    name = "LuaLS .luarc.json",
    description = "Lua Language Server configuration",
    fileMatch = { ".luarc.json", ".luarc.jsonc" },
    url = "https://raw.githubusercontent.com/LuaLS/vscode-lua/master/setting/schema.json",
  },
  {
    name = "Pyright",
    description = "Pyright / BasedPyright configuration",
    fileMatch = { "pyrightconfig.json" },
    url = "https://raw.githubusercontent.com/microsoft/pyright/main/packages/vscode-pyright/schemas/pyrightconfig.schema.json",
  },
  {
    name = "Turborepo",
    description = "Turborepo configuration file",
    fileMatch = { "turbo.json", "turbo.jsonc" },
    url = "https://turbo.build/schema.json",
  },
  {
    name = "Vercel",
    description = "Vercel deployment configuration",
    fileMatch = { "vercel.json" },
    url = "https://openapi.vercel.sh/vercel.json",
  },
  {
    name = "Deno",
    description = "Deno runtime configuration",
    fileMatch = { "deno.json", "deno.jsonc" },
    url = "https://raw.githubusercontent.com/denoland/deno/main/cli/schemas/config-file.v1.json",
  },
  {
    name = "pre-commit",
    description = "pre-commit hooks configuration",
    fileMatch = { ".pre-commit-config.yaml", ".pre-commit-config.yml" },
    url = "https://json.schemastore.org/pre-commit-config.json",
  },
  {
    name = "GoReleaser",
    description = "GoReleaser configuration",
    fileMatch = { ".goreleaser.yml", ".goreleaser.yaml", "goreleaser.yml", "goreleaser.yaml" },
    url = "https://goreleaser.com/static/schema.json",
  },
  {
    name = "pnpm-workspace.yaml",
    description = "pnpm workspace configuration",
    fileMatch = { "pnpm-workspace.yaml", "pnpm-workspace.yml" },
    url = "https://json.schemastore.org/pnpm-workspace.json",
  },
  {
    name = "Tauri Config",
    description = "Tauri v2 configuration",
    fileMatch = { "tauri.conf.json", "tauri.*.conf.json" },
    url = "https://schema.tauri.app/config/2",
  },
  {
    name = "Ansible Playbook",
    description = "Ansible playbook YAML schema",
    fileMatch = { "playbook*.yml", "playbook*.yaml", "**/playbooks/*.yml", "**/playbooks/*.yaml" },
    url = "https://raw.githubusercontent.com/ansible/ansible-lint/main/src/ansiblelint/schemas/ansible.json#/$defs/playbook",
  },
  {
    name = "GitHub Funding",
    description = "GitHub repository sponsorship links",
    fileMatch = { ".github/FUNDING.yml", ".github/FUNDING.yaml" },
    url = "https://json.schemastore.org/funding.json",
  },
}

local cached_raw = nil
local cached_source = nil
local cached_json = nil
local cached_yaml = nil

local function normalize_file_match(fm)
  if type(fm) == "string" and fm ~= "" then
    return { fm }
  elseif type(fm) == "table" then
    local out = {}
    for _, pat in ipairs(fm) do
      if type(pat) == "string" and pat ~= "" then
        out[#out + 1] = pat
      end
    end
    if #out > 0 then
      return out
    end
  end
  return nil
end

local function is_yaml_pattern(pat)
  local lower = pat:lower()
  if lower:match("%.ya?ml$") or lower:find(".yml", 1, true) or lower:find(".yaml", 1, true) then
    return true
  end
  if lower:find("docker-compose", 1, true) or lower:find("kustomization", 1, true) or lower:find("gitlab-ci", 1, true) then
    return true
  end
  return false
end

local function read_text_file(path)
  if not path or path == "" or not vim.uv.fs_stat(path) then
    return nil
  end
  local ok_bridge, bridge = pcall(require, "weld.bridge")
  if ok_bridge and type(bridge.store_read) == "function" then
    local ok_r, content = pcall(bridge.store_read, path)
    if ok_r and type(content) == "string" then
      return content
    end
  end
  local fd = io.open(path, "r")
  if not fd then
    return nil
  end
  local data = fd:read("*a")
  fd:close()
  return data
end

local function load_catalog()
  if cached_raw then
    return cached_raw, cached_source
  end

  -- 1. Local cached JSON catalog
  local cache_path = M._paths.cache
  local raw_json = read_text_file(cache_path)
  if raw_json and raw_json ~= "" then
    local ok_dec, decoded = pcall(vim.json.decode, raw_json)
    if ok_dec and type(decoded) == "table" and type(decoded.schemas) == "table" and #decoded.schemas > 0 then
      cached_raw = decoded.schemas
      cached_source = "cache"
      return cached_raw, cached_source
    end
  end

  -- 2. Local SchemaStore.nvim catalog.lua (without lazy.nvim on rtp)
  local lazy_path = M._paths.lazy_catalog
  if lazy_path and lazy_path ~= "" and vim.uv.fs_stat(lazy_path) then
    local chunk = loadfile(lazy_path)
    if type(chunk) == "function" then
      local ok_run, mod = pcall(chunk)
      if ok_run and type(mod) == "table" and type(mod.json) == "table" and type(mod.json.schemas) == "table" and #mod.json.schemas > 0 then
        cached_raw = mod.json.schemas
        cached_source = "lazy_catalog"
        return cached_raw, cached_source
      end
    end
  end

  -- 3. Curated built-in fallback
  cached_raw = BUILTIN_SCHEMAS
  cached_source = "builtin"
  return cached_raw, cached_source
end

function M.clear_cache()
  cached_raw = nil
  cached_source = nil
  cached_json = nil
  cached_yaml = nil
end

function M.source()
  local _, src = load_catalog()
  return src
end

function M.json_schemas()
  if cached_json then
    return cached_json
  end
  local raw = load_catalog()
  local out = {}
  for _, entry in ipairs(raw) do
    local fm = normalize_file_match(entry.fileMatch)
    if fm and type(entry.url) == "string" and entry.url ~= "" then
      out[#out + 1] = {
        name = entry.name,
        description = entry.description,
        fileMatch = fm,
        url = entry.url,
      }
    end
  end
  cached_json = out
  return cached_json
end

function M.yaml_schemas()
  if cached_yaml then
    return cached_yaml
  end
  local raw = load_catalog()
  local map = {}
  local seen_per_url = {}
  for _, entry in ipairs(raw) do
    local fm = normalize_file_match(entry.fileMatch)
    if fm and type(entry.url) == "string" and entry.url ~= "" then
      local url = entry.url
      for _, pat in ipairs(fm) do
        if is_yaml_pattern(pat) then
          if not map[url] then
            map[url] = {}
            seen_per_url[url] = {}
          end
          if not seen_per_url[url][pat] then
            seen_per_url[url][pat] = true
            map[url][#map[url] + 1] = pat
          end
        end
      end
    end
  end
  cached_yaml = map
  return cached_yaml
end

function M.update(cb)
  if vim.fn.executable("curl") ~= 1 then
    local err = "weld schemastore: 'curl' executable not found"
    vim.notify(err, vim.log.levels.ERROR, { title = "weld" })
    if type(cb) == "function" then
      cb(false, err)
    end
    return
  end

  vim.notify("Updating SchemaStore catalog...", vim.log.levels.INFO, { title = "weld" })
  vim.system(
    { "curl", "-fsSL", "--max-time", "30", CATALOG_URL },
    { text = true },
    vim.schedule_wrap(function(res)
      if res.code ~= 0 or not res.stdout or res.stdout == "" then
        local err = "weld schemastore: download failed: " .. vim.trim(res.stderr or ("exit " .. tostring(res.code)))
        vim.notify(err, vim.log.levels.ERROR, { title = "weld" })
        if type(cb) == "function" then
          cb(false, err)
        end
        return
      end

      local ok_dec, decoded = pcall(vim.json.decode, res.stdout)
      if not ok_dec or type(decoded) ~= "table" or type(decoded.schemas) ~= "table" or #decoded.schemas == 0 then
        local err = "weld schemastore: invalid catalog JSON received"
        vim.notify(err, vim.log.levels.ERROR, { title = "weld" })
        if type(cb) == "function" then
          cb(false, err)
        end
        return
      end

      local ok_write, write_err = pcall(function()
        require("weld.bridge").store_write(M._paths.cache, res.stdout)
      end)
      if not ok_write then
        local err = "weld schemastore: failed to write cache: " .. tostring(write_err)
        vim.notify(err, vim.log.levels.ERROR, { title = "weld" })
        if type(cb) == "function" then
          cb(false, err)
        end
        return
      end

      M.clear_cache()
      local count = #decoded.schemas
      vim.notify(
        string.format("Updated SchemaStore catalog (%d schemas cached)", count),
        vim.log.levels.INFO,
        { title = "weld" }
      )
      if type(cb) == "function" then
        cb(true, count)
      end
    end)
  )
end

vim.api.nvim_create_user_command("WeldSchemaStoreUpdate", function()
  M.update()
end, { desc = "Download and cache latest SchemaStore JSON catalog" })

return M
