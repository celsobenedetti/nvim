--- @module "DiffTree"
--- `:DiffTree`: left-side tree sidebar for the current diff buffer (any
--- buffer that parses as `diff` — the treesitter grammar after/plugin/
--- autocmds.lua aliases onto `git`), grouped by parent directory (dir header
--- -> its files -> their hunks), focused; hovering a row previews the
--- section (see docs/diff-tree.md). Toggle: a second call closes it.
vim.api.nvim_create_user_command('DiffTree', function()
  lib.Diff.open_tree()
end, { desc = 'diff: toggle file tree sidebar (left split)' })
