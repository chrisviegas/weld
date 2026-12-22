return {
  cmd = require("weld.lsp").project_cmd({ "tailwindcss-language-server", "--stdio" }),
  -- lspconfig's list without markdown, like LazyVim.
  -- stylua: ignore
  filetypes = {
    "aspnetcorerazor", "astro", "astro-markdown", "blade", "clojure", "django-html", "htmldjango", "edge", "eelixir",
    "elixir", "ejs", "erb", "eruby", "gohtml", "gohtmltmpl", "haml", "handlebars", "hbs", "html", "htmlangular",
    "html-eex", "heex", "jade", "leaf", "liquid", "mdx", "mustache", "njk", "nunjucks", "php", "razor", "slim", "twig",
    "css", "less", "postcss", "sass", "scss", "stylus", "sugarss", "javascript", "javascriptreact", "reason",
    "rescript", "typescript", "typescriptreact", "vue", "svelte", "templ",
  },
  capabilities = { workspace = { didChangeWatchedFiles = { dynamicRegistration = true } } },
  workspace_required = true,
  root_dir = function(buf, on_dir)
    local markers = {
      "tailwind.config.js",
      "tailwind.config.cjs",
      "tailwind.config.mjs",
      "tailwind.config.ts",
      "postcss.config.js",
      "postcss.config.cjs",
      "postcss.config.mjs",
      "postcss.config.ts",
      "theme/static_src/tailwind.config.js",
      "theme/static_src/tailwind.config.cjs",
      "theme/static_src/tailwind.config.mjs",
      "theme/static_src/tailwind.config.ts",
      "theme/static_src/postcss.config.js",
      ".git", -- Tailwind v4 needs no config file
    }
    local file = vim.api.nvim_buf_get_name(buf)
    local with_field = require("weld.lsp").markers_with_field
    markers = with_field(markers, { "package.json", "package.json5" }, "tailwindcss", file)
    markers = with_field(markers, { "mix.lock", "Gemfile.lock" }, "tailwind", file)
    on_dir(vim.fs.dirname(vim.fs.find(markers, { path = file, upward = true })[1]))
  end,
  settings = {
    tailwindCSS = {
      validate = true,
      lint = {
        cssConflict = "warning",
        invalidApply = "error",
        invalidScreen = "error",
        invalidVariant = "error",
        invalidConfigPath = "error",
        invalidTailwindDirective = "error",
        recommendedVariantOrder = "warning",
      },
      classAttributes = { "class", "className", "class:list", "classList", "ngClass" },
      includeLanguages = {
        eelixir = "html-eex",
        elixir = "html-eex",
        eruby = "erb",
        heex = "html-eex",
        htmlangular = "html",
        templ = "html",
      },
    },
  },
  before_init = function(_, config)
    config.settings.editor = { tabSize = vim.lsp.util.get_effective_tabstop() }
  end,
}
