--- @module "Diff"
--- Simple user commands (`:Diff`, `:DiffQf`) designed to be a simple git viewer.
--- Simple premise:
--- 1. diff as regular buffer with `filetype=git`
--- 2. an index of the files affected, alongside it
---
--- We use vim-fugitive's `:Git` primitive to get diff in regular, navigable, `filetype` buffer.
--- Single buffer with whole diff.
--- The treesitter `diff` grammar (aliased onto `git` in after/plugin/autocmds.lua)
--- locates each per-file `block`; that drives both indexes:
---
--- - `:Diff`   -> DiffTree sidebar on the left, grouped by parent directory
---               (dir header -> its files -> their hunks), focused; hovering a
---               row previews the section (see docs/diff-tree.md).
--- - `:DiffQf` -> quickfix list below, one entry per block pointing at its
---               `diff --git` header line (the pre-tree default).
---
--- Usages (same for both commands):
--- `:Diff`                          -> working tree (`Git diff`)
--- `:Diff <rev>`                    -> `Git show <rev>`
--- `:Diff <rev1> <rev2>`            -> `Git diff <rev1> <rev2>`
--- `:Diff <rev1>..<rev2>`           -> `Git diff <rev1>..<rev2>`
--- `:Diff <rev1>...<rev2>`          -> `Git diff <rev1>...<rev2>`
---
--- Every form, including the no-arg working tree, opens through fugitive's
--- `:Git`, so untracked files (which plain `git diff` never reports) are not
--- part of the no-arg view; `<space>` still stages a row (`git apply
--- --cached`) without touching the index beforehand.

--- Shared argument parsing for both commands. `lib.Diff` is resolved inside
--- the callback, not captured here: `lib`'s __index requires the module on
--- first access, and that parses treesitter queries — keep it out of startup.
---@param name string command name, for the usage message
---@param fn 'open' | 'open_qf' lib.Diff entry point
local function diff_command(name, fn)
  return function(opts)
    local args = lib.strings.split_args(opts.args)
    if #args > 2 then
      vim.notify(('Usage: :%s [rev] [rev2]'):format(name), vim.log.levels.WARN)
      return
    end
    lib.Diff[fn](args)
  end
end

-- The canonical `:Diff` (an old duplicate once lived in after/plugin/git.lua;
-- nvim_create_user_command silently replaces, and git.lua sources later, so
-- the stale one could shadow this definition). force keeps the intent clear.
vim.api.nvim_create_user_command('DiffView', diff_command('Diff', 'open'), {
  nargs = '*',
  force = true,
  desc = 'git: diff working tree, show <rev>, or diff <rev1> <rev2> (tab + file tree)',
})

vim.api.nvim_create_user_command('DiffQf', diff_command('DiffQf', 'open_qf'), {
  nargs = '*',
  force = true,
  desc = 'git: like :Diff, with a quickfix list of the changed files instead of the tree',
})

-- Left-side tree of the current diff buffer's per-file `block`s and their
-- `hunk`s (see lua/lib/Diff.lua M.open_tree). Toggle: a second call closes it.
vim.api.nvim_create_user_command('DiffTree', function()
  lib.Diff.open_tree()
end, { desc = 'diff: toggle file tree sidebar (left split)' })

-- Auto-refresh open `:DiffView`/`:DiffQf` tabs on worktree changes, the same
-- way fugitive reloads its own status buffer (`augroup fugitive_status` in
-- autoload/fugitive.vim) — not a filesystem watcher, and not the `User
-- FugitiveChanged` event, which only fires for fugitive's *own* git-mutating
-- `:Git` commands, never for a plain file write, an external `git commit`, or
-- `FocusGained` itself (verified against a real repo: writing a file and
-- firing `FocusGained` fires the event zero times; `:Git add -A` fires it
-- once). What actually reloads the status buffer is simpler: `FocusGained`
-- while it is the *current* window, and `TabEnter` when switching into its
-- tab — both unconditional reloads, no change-detection involved. Scanning
-- the whole current tab rather than just the current buffer, unlike
-- fugitive's own (stricter) check, since the default `:DiffView` leaves focus
-- on the tree sidebar, not the patch buffer itself.
local diff_refresh_group = vim.api.nvim_create_augroup('lib.diff.refresh', { clear = true })

local function refresh_current_tab()
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local buf = vim.api.nvim_win_get_buf(win)
    if vim.b[buf].diff_refresh_args then
      -- One `:DiffView`/`:DiffQf` buffer per tab by design: refresh closes and
      -- reopens *this* tab, so the rest of `wins` (same tab, pre-refresh) is
      -- stale once it has run.
      lib.Diff.refresh(buf)
      return
    end
  end
end

-- `nested`: M.refresh re-runs `:Git diff`/`:Git show`, whose `FileType git`
-- (treesitter highlight/start, after/plugin/autocmds.lua) would otherwise be
-- suppressed as a nested autocmd — the buffer gets `filetype=git` but never
-- gets a treesitter parser attached, so M.tree_rows fails on it with "attempt
-- to index a nil value" (verified: identical refresh call succeeds standalone,
-- fails only when run from inside a non-nested autocmd callback).
vim.api.nvim_create_autocmd('FocusGained', {
  group = diff_refresh_group,
  nested = true,
  desc = 'diff: refresh a :DiffView/:DiffQf buffer in the current tab on refocus',
  callback = refresh_current_tab,
})

vim.api.nvim_create_autocmd('TabEnter', {
  group = diff_refresh_group,
  nested = true,
  desc = 'diff: refresh a :DiffView/:DiffQf buffer when switching into its tab',
  callback = refresh_current_tab,
})
