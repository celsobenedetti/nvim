--- fugitive's bare `:Git` (the summary buffer) always opens in a horizontal
--- split at the screen edge: `s:Mods(a:mods, 'Edge')` in autoload/fugitive.vim
--- picks top or bottom from 'splitbelow', and there is no option for a
--- vertical one.
---
--- So redefine `:Git` on top of fugitive's own `fugitive#Command()` (same
--- command attributes, same arguments) and inject `leftabove vertical` into
--- <mods> for the bare form only. Everything else is passed through
--- untouched: `:Git <args>` (`:Git diff`, `:Git show`, `:Git push`, …),
--- `:Git!` (preview window) and any explicit modifier — `:tab Git` as used by
--- `:Diff` (after/plugin/Diff.lua), `:botright Git`, `:vertical Git`, …

--- The split modifiers fugitive's own s:Mods() treats as "user picked a
--- direction", plus `vertical`.
local SPLIT_MODS = [[\<\d*\%(aboveleft\|belowright\|leftabove\|rightbelow\|topleft\|botright\|vertical\|tab\)\>]]

---@param opts vim.api.keyset.create_user_command.command_args
local function git(opts)
  local mods = opts.mods
  if opts.args == '' and not opts.bang and vim.fn.match(mods, SPLIT_MODS) < 0 then
    mods = vim.trim('leftabove vertical ' .. mods)
  end
  -- fugitive#Command() returns an Ex command line to run, exactly as
  -- plugin/fugitive.vim's `exe fugitive#Command(...)` does.
  vim.cmd(vim.fn['fugitive#Command'](opts.line1, opts.count, opts.range, opts.bang and 1 or 0, mods, opts.args))
end

return {
  {
    'tpope/vim-fugitive',
    cmd = { 'Git', 'Gclog' },
    keys = { { '<leader>gL', ':Gclog<CR>', desc = 'fugitive: Git log' } },
    -- Fugitive's own remap hook (s:Map in autoload/fugitive.vim): any entry
    -- here is substituted for the given lhs when it builds its buffer-local
    -- maps, so `=` (toggle inline diff) becomes `<Tab>` everywhere it's bound,
    -- in both the status buffer and visual-mode hunk selection.
    init = function()
      vim.g.nremap = vim.tbl_extend('force', vim.g.nremap or {}, { ['='] = '<Tab>' })
      vim.g.xremap = vim.tbl_extend('force', vim.g.xremap or {}, { ['='] = '<Tab>' })
    end,
    config = function()
      vim.api.nvim_create_user_command('Git', git, {
        nargs = '?',
        bang = true,
        range = -1,
        complete = 'customlist,fugitive#Complete',
        desc = 'git: fugitive :Git (bare form opens the summary in a left vertical split)',
      })
    end,
  },
}
