-- lazily grab fzf-lua so requiring this (lazy=false) module doesn't force-load it
local function fzf_lua()
  return require('fzf-lua')
end

-- ctrl-y for pickers with their own fixed action table (not covered by the
-- `actions.files` global default set in `config` below).
local YANK_ACTION = { fn = lib.fzf.yank_entry, exec_silent = true }

return {
  'ibhagwan/fzf-lua',
  dependencies = { 'nvim-mini/mini.icons' },
  config = function()
    local fzf = require('fzf-lua')
    ---@module "fzf-lua"
    ---@type fzf-lua.Config|{}
    ---@diagnostic disable: missing-fields
    local opts = {
      'telescope',
      winopts = {
        -- draw a border around the picker (the `ivy` profile is borderless by default)
        border = 'rounded',
        -- taller than the `telescope` profile's 0.9, so the preview gets more
        -- rows without shrinking the results list
        height = 0.95,
        preview = {
          border = 'rounded',
          -- stack preview above results (telescope's `vertical` strategy) instead
          -- of the profile's `flex`, which flips to a side-by-side split past
          -- `flip_columns = 120`
          layout = 'vertical',
          vertical = 'up:70%',
        },
      },
      keymap = {
        fzf = {
          ['ctrl-a'] = 'select-all', -- mark every result (then <a-q> to send all to qf)
        },
      },
      -- ctrl-y: yank the highlighted entry everywhere. `files` is fzf-lua's
      -- shared default action set, reused (directly or via fallback) by most
      -- builtin pickers (files, grep, buffers, lsp, diagnostics, quickfix...).
      -- Pickers with their own fixed action table need `ctrl-y` added at the
      -- call site instead (see keys below).
      actions = {
        -- ctrl-s: horizontal split, matching the telescope profile's ctrl-v (vsplit);
        -- the profile already remaps split to ctrl-x, so this is an addition, not a replacement.
        files = {
          ['ctrl-y'] = { fn = lib.fzf.yank_entry, exec_silent = true },
          ['ctrl-s'] = fzf.actions.file_split,
        },
      },
    }
    fzf.setup(opts)

    vim.api.nvim_create_autocmd('FileType', {
      pattern = 'fzf',
      callback = function()
        vim.opt_local.number = false
        vim.opt_local.relativenumber = false
      end,
    })
  end,
  keys = {
    {
      '<c-p>',
      function()
        require('fzf-lua').files({
          -- also list directories alongside files
          cmd = lib.fzf.fd_files_dirs_cmd(),
          actions = (function()
            -- Selecting a directory: `:e $dir`
            -- this is needed because fzf-lua's default file actions use bufadd(),
            -- which skips oil's netrw hijack, so directories would open as empty buffers.
            local function dir_or(default_action, splitcmd)
              return function(selected, opts)
                local full = lib.fzf.selected_path(selected, opts)
                if full and #selected == 1 and vim.fn.isdirectory(full) == 1 then
                  if splitcmd then
                    vim.cmd(splitcmd)
                  end
                  return vim.cmd.e(vim.fn.fnameescape(full))
                end
                return require('fzf-lua.actions')[default_action](selected, opts)
              end
            end
            return {
              ['enter'] = dir_or('file_edit_or_qf'),
              ['ctrl-s'] = dir_or('file_split', 'split'),
              ['ctrl-v'] = dir_or('file_vsplit', 'vsplit'),
            }
          end)(),
        })
      end,
    },

    {
      '<leader>zz',
      function()
        require('fzf-lua').files({
          cwd = config.dirs.garden,
          profile = 'fzf-vim',
          previewer = false,
          winopts = { height = 0.4, width = 0.6 },
        })
      end,
    },



    -- stylua: ignore start
    -- -- find
    { '<leader>,', function() fzf_lua().buffers() end, desc = 'fzf: Buffers', },
    { '<leader><leader>', function() fzf_lua().buffers() end, desc = 'fzf: Buffers', },
    { '<leader><', function() fzf_lua().buffers({ show_unlisted = true }) end, desc = 'fzf: Buffers (all)', },
    { '<leader>co', function() fzf_lua().commands({profile = "fzf-vim", actions = { ['ctrl-y'] = YANK_ACTION }}) end, desc = 'fzf: Commands', },
    { '<leader>zo', function() fzf_lua().zoxide({ actions = { ['ctrl-y'] = YANK_ACTION } }) end, desc = 'fzf: zoxide (session)', },
    { '<leader>fF', function() fzf_lua().git_files() end, desc = 'fzf: Find Files (git-files)', },
    { '<leader>rG', function() fzf_lua().live_grep({ hidden = true, no_ignore = true }) end, desc = 'fzf: grep (all)', },
    { '<leader>sC', function() fzf_lua().command_history({profile = "fzf-vim", actions = { ['ctrl-y'] = YANK_ACTION } }) end, desc = 'fzf: Command History', },
    { 'grs', function() fzf_lua().lsp_references() end, nowait = true, desc = 'fzf: References', },
    { '<leader>fg', function() fzf_lua().git_files() end, desc = 'fzf: Find Files (git-files)', },
    { '<leader>sr', function() fzf_lua().oldfiles() end, desc = 'fzf: Recent', },
    { '<leader>sR', function() fzf_lua().oldfiles({ cwd_only = true }) end, desc = 'fzf: Recent (cwd)', },
    { '<leader>gS', function() fzf_lua().git_stash({ actions = { ['ctrl-y'] = YANK_ACTION } }) end, desc = 'fzf: Git Stash', },
    { '<leader>/', function() fzf_lua().blines() end, desc = 'fzf: Buffer Lines', },
    { '<leader>sB', function() fzf_lua().lines() end, desc = 'fzf: Grep Open Buffers', },
    { '<leader>s"', function() fzf_lua().registers({ actions = { ['ctrl-y'] = YANK_ACTION } }) end, desc = 'fzf: Registers', },
    { '<leader>s/', function() fzf_lua().search_history({ actions = { ['ctrl-y'] = YANK_ACTION } }) end, desc = 'fzf: Search History', },
    { '<leader>sa', function() fzf_lua().autocmds() end, desc = 'fzf: Autocmds', },
    { '<leader>sd', function() fzf_lua().diagnostics_document() end, desc = 'fzf: Buffer Diagnostics', },
    { '<leader>sD', function() fzf_lua().diagnostics_workspace() end, desc = 'fzf: Diagnostics', },
    { '<leader>sh', function() fzf_lua().helptags({ actions = { ['ctrl-y'] = YANK_ACTION } }) end, desc = 'fzf: Help Pages', },
    { '<leader>sj', function() fzf_lua().jumps({ actions = { ['ctrl-y'] = YANK_ACTION } }) end, desc = 'fzf: Jumps', },
    { '<leader>sk', function() fzf_lua().keymaps({ actions = { ['ctrl-y'] = YANK_ACTION } }) end, desc = 'fzf: Keymaps', },
    { '<leader>slo', function() fzf_lua().loclist() end, desc = 'fzf: Location List', },
    { '<leader>sM', function() fzf_lua().manpages({ actions = { ['ctrl-y'] = YANK_ACTION } }) end, desc = 'fzf: Man Pages', },
    { '<leader>sm', function() fzf_lua().marks({ actions = { ['ctrl-y'] = YANK_ACTION } }) end, desc = 'fzf: Marks', },
    { '<leader>sq', function() fzf_lua().quickfix() end, desc = 'fzf: Quickfix List', },
    { '<leader>su', function() fzf_lua().undotree({ actions = { ['ctrl-y'] = YANK_ACTION } }) end, desc = 'fzf: Undotree', },
    { '<leader>dot', function () fzf_lua().files({ cwd = '~/.dotfiles' }) end , desc = 'snacks: search dotfiles', },
    -- ui
    { '<leader>uC', function() fzf_lua().colorschemes({ actions = { ['ctrl-y'] = YANK_ACTION } }) end, desc = 'fzf: Colorschemes', },
    { '<leader>sS', function() fzf_lua().lsp_live_workspace_symbols() end, desc = 'fzf: LSP Workspace Symbols', },
    { 'z=', function() fzf_lua().spell_suggest({ actions = { ['ctrl-y'] = YANK_ACTION } }) end, desc = 'fzf: spelling', },
    { '<leader>sn', function() lib.notes.focus_or_create_notes_tab(function() fzf_lua().files({ cwd = config.dirs.notes }) end) end, desc = 'fzf: search all notes (notes tab)', },
    { '<leader>of', function() lib.notes.focus_or_create_notes_tab(function() fzf_lua().files({ cwd = config.dirs.org }) end) end, desc = 'fzf: search org files (notes tab)', },
  },
}
