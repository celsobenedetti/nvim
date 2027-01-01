# Patch buffer auto-refresh

A fugitive `:Git diff` buffer keeps itself in sync with the repo, the way
fugitive's own status buffer does — so in a `:Diff` tab (`after/plugin/Diff.lua`)
you can stage a file in the left pane and watch it leave the patch on the right.

`lib.Diff.attach_refresh` installs it; `lib.Diff.refresh_patch` does the work.
Attached from `User FugitivePager` in `after/plugin/Diff.lua`, so it covers
every fugitive patch buffer — `:Diff`'s own pane, `:Review`, a bare `:Git diff`
— not just the ones a command of ours opened.

## Why a patch buffer needs this at all

`:Git diff` produces a fugitive **temp/pager** buffer: `buftype=nowrite`,
`bufhidden=delete`, `filetype=git`, `b:fugitive_type='temp'`, backed by a real
file under `/tmp/nvim.*/`. It is a one-shot capture of a finished job and
nothing re-runs it. `:edit` does not: it re-reads the stale temp file on disk
(verified — the text came back unchanged after the worktree moved).

The status buffer next to it is a different mechanism entirely and was never
stale; fugitive reloads it from its own `fugitive_status` augroup.

## What fires

`User FugitiveChanged` looks like the whole answer and is not. It fires only
after fugitive's **own** git-mutating commands. Measured against a real repo:

| trigger                          | `User FugitiveChanged` |
| -------------------------------- | ---------------------- |
| buffer `:write`                  | 0                      |
| external write + `FocusGained`   | 0                      |
| external write + `checktime`     | 0                      |
| `:!git add -A`                   | 0                      |
| `:Git add -A`                    | 1                      |
| `:Git reset`                     | 1                      |

`fugitive#DidChange()` (`autoload/fugitive.vim:4425`) only takes the broadcast
path when called with no argument or a truthy one — how fugitive calls it after
its own `:Git` commands. Its low-level hooks (`BufWritePost`, `ShellCmdPost`,
`FocusGained`, `FileChmodPost`) all pass an explicit `0`, which returns after
`s:ReloadWinStatus()` and never reaches `s:DoAutocmdChanged`.

So the trigger set is that event *plus* fugitive's own low-level set, which
also keeps the two panes of a `:Diff` tab in step:

- `User FugitiveChanged` — staging from the status pane, and any other `:Git`
- `BufWritePost`, `ShellCmdPost`, `FocusGained` — fugitive's set, minus
  `FileChmodPost` (not an event in this nvim: `exists('##FileChmodPost')` is 0)
- `TermLeave` — git run inside an `:terminal` fires none of the others: no
  focus change, and terminal jobs are not `ShellCmdPost`
- `R` in the patch buffer — forces one by hand. Free to bind: fugitive uses
  `R` only in its *status* buffer (for "Reloading is automatic", now true here
  too), and normal-mode `R` is Replace, useless in a `nomodifiable` buffer.

## Why it is cheap

The expensive half of a refresh is the re-render, not git. Measured on a
deliberately large diff (200 files, 6200 lines; a typical one is several times
cheaper — `git diff` there is ~2.5ms):

| step                                    | cost           |
| --------------------------------------- | -------------- |
| `git diff` spawn                        | ~15ms (async)  |
| `nvim_buf_set_lines`                    | ~1ms           |
| treesitter reparse                      | ~20ms          |
| `M.tree_rows` rebuild (sidebar open)    | ~13ms          |
| **compare fresh text against buffer**   | **0.01ms**     |

Hence three layers, in the order that matters:

1. **An unchanged diff touches nothing.** `M.apply_patch` compares the replay
   against the buffer first and returns on a match: no `set_lines`, so no
   reparse, no tree rebuild, no redraw. `FocusGained` fires on every alt-tab
   back into the terminal and almost never means a changed diff, so this is the
   common path. (`b:changedtick` not moving is asserted in the test.)
2. **Off-screen buffers wait.** No window in the current tabpage means a dirty
   mark and nothing else; the replay happens on the next `BufEnter`/`WinEnter`/
   `TabEnter` that brings it back into view. A backgrounded Diff tab is free.
3. **Bursts debounce** into one run (`REFRESH_DEBOUNCE_MS`, 80ms): a `:wa` over
   twenty buffers is twenty `BufWritePost`, and one `:Git add -A` fires
   `FugitiveChanged` more than once.

The git call itself is async (`fugitive#Execute` takes a Lua callback), so even
a cold run blocks nothing. `M.refresh_patch(buf, { sync = true })` is the
exception, for `<space>`-staging: an explicit keypress wants the result now,
and it keeps `test_diff_stage.lua` deterministic.

## In place, not a reopen

The refresh rewrites the **same buffer** (`nvim_buf_set_lines`) instead of
running `:Git diff` into a new one. That is what keeps the treesitter parser,
the sidebar's buffer-local bookkeeping, the viewed marks, `diff_stageable` and
every window's cursor/scroll alive across it.

The deleted `:DiffView` refresh closed and reopened the whole tab instead, and
paid for it twice over:

- it needed `nested = true`, because the new buffer's `FileType git` had to
  reach the autocmd that attaches a treesitter parser — without it the buffer
  came back `filetype=git` with no parser and `M.tree_rows` failed on it;
- and it tripped `E444: Cannot close last window` when `:tabclose` triggered
  the sidebar's own teardown mid-close.

Neither can happen when no buffer is created. What survives is worth being
precise about:

- **Viewed marks** survive — `diff_tree_viewed` lives on the patch buffer,
  which is rewritten, not replaced.
- **`diff_stageable`** survives — it is read back off fugitive's job record
  (`working_tree_stageable`), which a text rewrite does not touch.
- **Cursor and scroll** are saved per window (`winsaveview`) and clamped on
  restore: a diff that got shorter leaves saved positions past the end.
- **Tree folds** are lost. The sidebar rebuild is a close/reopen
  (`rebuild_tree`) — the simplest correct rebuild — which restores the cursor
  by row index but not fold state.

## What is replayed

Only a `diff` whose output depends on the worktree or index, since re-running
anything else is pure cost (`replayable`):

| command                                              | replayed |
| ---------------------------------------------------- | -------- |
| `diff`, `diff --cached`, `diff <rev>`, `diff -- path` | yes      |
| `diff <rev1> <rev2>`, `diff <rev1>..<rev2>`           | no       |
| `show <rev>`, `log`, anything not `diff`              | no       |

Two revision operands name two fixed commits; a `..` range is the same thing
spelled as one operand (valid refnames never contain `..`). Operands after `--`
are pathspecs and stop the count. Declining them is what makes attaching to
every `User FugitivePager` buffer safe.

This is what decides whether a `:Diff` tab refreshes itself, and it lands where
you would want it to: the no-arg split and `:Diff <rev>` (both diff *against*
the worktree) stay current, while `:Diff <rev1> <rev2>` and `:Diff a...b` —
patches between two commits that cannot change — are left alone.

The replay itself goes through fugitive's own job record —
`fugitive#Result(buf).args` into `fugitive#Execute` — rather than a hand-built
git command, so the output is byte-identical to what filled the buffer: same
binary, same `--no-literal-pathspecs`, same repo resolution, and the same
`i/`/`w/` mnemonic prefixes the tree's path parsing reads. A buffer with no
fugitive job behind it (the staging tests build one by hand) falls back to a
plain work-tree `git diff`, the only form `diff_stageable` can mean.

## Gotchas

- **`User FugitivePager` is the attach point**, not `BufReadPost` or a
  `FileType` hook: it fires once per pager buffer, after the job is done and
  with `fugitive#Result().args` readable, and never for the status buffer.
- **`bufhidden=delete`** means hiding the window ends the buffer. The autocmds
  are buffer-local in a per-buffer augroup torn down on `BufUnload`/
  `BufWipeout` (which also closes the debounce timer), and the async callback
  revalidates the buffer before touching it — git may outlive it.
- **One replay at a time.** A trigger arriving mid-flight is remembered, not
  queued: the running job cannot see the change that fired it, so exactly one
  more run is owed however many triggers land.
- **`after/plugin/Diff.lua` uses `require('lib.Diff')`, not the global `lib`**
  — the callback runs from inside fugitive's `BufReadPost`, reachable before
  that global is set up.

## Testing

`tests/integration/test_diff_refresh.lua` (`make test-integration`), against a
throwaway repo: `:Git add` drops the staged file from the patch (and leaves the
other one), an external write is picked up on `FocusGained`, an unchanged
refresh leaves `b:changedtick` alone, an off-screen patch waits until the tab
is re-entered, and a `diff HEAD~1 HEAD` buffer is never attached.
