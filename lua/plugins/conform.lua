local cwd = lib.cwd

return {
  'stevearc/conform.nvim',
  lazy = false,
  enabled = function()
    return not cwd.matches(config.dirs.dont_format)
  end,
  keys = {
    {
      '<leader>cF',
      function()
        require('conform').format({ timeout_ms = 3000 })
      end,
      mode = { 'n', 'x' },
      desc = 'Format Injected Langs',
    },
  },
  config = function()
    -- BUG: this only runs when neovim starts up, if we change the dir later, this config is already set
    local use_eslint = false
    for _, project in ipairs(config.dirs.format_with_eslint) do
      if cwd.matches({ project }) then
        use_eslint = true
        break
      end
    end
    local fmt_js = { 'oxfmt' }
    -- local is_deno = cwd.root_contains('deno.json')
    -- if is_deno or use_eslint then
    --   fmt_js = { lsp_format = 'fallback', async = true }
    -- end

    require('conform').setup({
      format_on_save = function()
        if not state.autoformat then
          return nil
        end

        return {
          -- never delegate to an LSP formatter (e.g. tsc); only run the
          -- formatters configured below
          lsp_format = 'never',
          timeout_ms = 500,
        }
      end,

      formatters_by_ft = {
        -- org = { 'mfmt_org' },
        -- gitcommit = { 'mfmt' },
        --
        css = fmt_js,
        go = { 'goimports', 'gofmt' },
        html = { 'prettier' },
        javascript = fmt_js,
        javascriptreact = fmt_js,
        json = fmt_js,
        lua = { 'stylua' },
        odin = { 'odinfmt' },
        sh = { 'shfmt' },
        markdown = { 'prettier' },
        typescript = fmt_js,
        typescriptreact = fmt_js,
        python = { 'black' },
        vue = fmt_js,
        typst = { 'typstyle' },
        toml = { 'taplo' },
        org = { 'org-fmt' },
        yaml = { 'yq' },
      },
      formatters = {
        goimports = { prepend_args = { '-local', 'github.com/celsobenedetti/' } },
        shfmt = { prepend_args = { '--indent', '4' } },
        -- mfmt = { command = 'mfmt' },
        -- mfmt_org = { command = 'mfmt', prepend_args = { '--parser=orgmode' } },
        prettierd = {
          env = {
            PRETTIERD_LOCAL_PRETTIER_ONLY = 'true',
          },
        },
        ['org-fmt'] = { command = 'org-fmt' },
      },
    })
  end,
}
