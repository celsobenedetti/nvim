# `:DiffView`/`:DiffQf` auto-refresh

A `:DiffView`/`:DiffQf` tab re-runs its `Git diff`/`Git show` and rebuilds its
tree/quickfix in place — closes its tab, reopens it on the same args
(`lib.Diff.open`/`open_qf`, untouched), `tabmove`s it back into position —
whenever the worktree might have changed: on `FocusGained` and on `TabEnter`
into the Diff tab (`after/plugin/DiffView.lua`). No filesystem watcher; both are
cheap, infrequent events and a `git diff` is cheap to redo.

## Why not `User FugitiveChanged`

It looks like the obvious hook (it's what fugitive's statusline/airline
integrations use), but it does **not** fire for the things this feature is
for. Verified against a real repo, not just by reading the source:

- Writing a file and firing `FocusGained` fires the event **zero** times.
- `:Git add -A` (an actual fugitive-run git command) fires it **once**.

`fugitive#DidChange()`'s internal branching (`autoload/fugitive.vim:4425`)
takes the full broadcast path (`s:ReloadTabStatus` + `exe
s:DoAutocmdChanged(...)`, which fires the event) only when called with no
argument or a truthy non-zero one — which is how fugitive calls it after its
**own** git-mutating `:Git` commands finish. The low-level triggers
(`BufWritePost`, `ShellCmdPost`, `FocusGained`, `FileChmodPost`,
`autoload/fugitive.vim:4449-4467`) all call it with an explicit `0`, which
takes the cheap branch (`s:ReloadWinStatus()` only) and returns **before**
reaching `s:DoAutocmdChanged` — so none of them ever fire `User
FugitiveChanged`.

What actually refreshes fugitive's own status buffer on an external change is
simpler and has nothing to do with that event: `FocusGained` while it is the
*current window* unconditionally reloads it (`s:ReloadWinStatus`, no
staleness check beyond "a `.git/HEAD` mtime cache got invalidated"), and
`BufEnter`/`TabEnter` on it does the same when you switch into it
(`augroup fugitive_status`). This is what `after/plugin/DiffView.lua` mirrors —
scanning the whole current tab's windows rather than just the current buffer,
since the default `:DiffView` entry point leaves focus on the **tree**
sidebar, not the patch buffer `diff_refresh_args` lives on.

## Gotchas

- **`nested = true` is required** on both autocmds. `lib.Diff.refresh` re-runs
  `:Git diff`/`:Git show`, which sets `filetype=git` on a fresh buffer and
  expects the `FileType git` autocmd (treesitter highlight/`vim.treesitter.start()`,
  `after/plugin/autocmds.lua`) to attach a parser to it. Autocmds do not nest by
  default, so running that `FileType` event from inside our own non-nested
  `FocusGained`/`TabEnter` callback gets silently suppressed: the buffer ends
  up `filetype=git` but with no treesitter parser attached, and
  `M.tree_rows`/`M.parse_items` fail on it (`vim.treesitter.get_parser`
  returns nil). The identical `lib.Diff.refresh` call run standalone (not from
  inside an autocmd) works fine — this only reproduces nested.
- **Close the tree window before `tabclose`, not during it.** `M.open_tree`
  closes the sidebar itself on `BufUnload`/`BufHidden` of the patch buffer
  (its `close_tree`, keyed to the buffer about to be replaced). Letting
  `:tabclose` trigger that nested close while it is itself in the middle of
  closing the tab's windows raises a spurious `E444: Cannot close last window`
  (verified: the tab still ends up closed correctly either way, but the error
  aborts `M.refresh` before it reopens the tab). `M.refresh` closes the tree
  window itself first, so `tabclose` only ever has one window left to deal
  with. Whatever width ratio the tree had (`diff_tree_ratio`) is lost either
  way — it lives on the patch buffer, which a refresh always replaces with a
  fresh one from the new `Git` job.
- **Fold/viewed state and cursor position reset on every refresh** — a full
  reopen, not a targeted content diff. Acceptable for now; revisit only if it
  turns out to matter in practice.

## Testing

`tests/integration/test_diff_refresh.lua` (`make test-integration`), against a
throwaway repo: opens `:DiffView`, edits a tracked file directly on disk
(bypassing nvim, like an external `git`/editor would), and checks that
`doautocmd FocusGained` — with focus left on the tree sidebar, not the patch
buffer — replaces the tab's buffer and picks up the change, without adding an
extra tab. A second scenario opens a scratch tab, edits the worktree again,
and switches back (`TabEnter`) to check the same thing.
