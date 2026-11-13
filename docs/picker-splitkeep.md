# Snacks picker moves the cursor (`splitkeep` + split layouts)

Symptom: open a split-layout Snacks picker (`sH` etc. — `layout = 'ivy_split'`),
dismiss it with `<Esc>`/`q`, and the buffer is at a different position: the cursor
line moved (e.g. 250 → 233) or the view scrolled a few lines.

## Why

`ivy_split` (and any layout with `position = 'bottom' | 'top'`) opens a real
window split, so the window the picker was started from is resized: shrunk on
open, grown back on close.

Our config sets `splitkeep = 'screen'` (`lua/init/options.lua`), whose contract
is *keep the text on the same screen lines*, moving the cursor as needed
(`:h 'splitkeep'`: "the cursor position will be changed when necessary"). The
shrunk window keeps its `topline`, which can push the cursor line outside the
window. On close the picker re-enters the source window (`nvim_set_current_win`
in `Picker:close()`), nvim notices the off-screen cursor in the now-current
window and moves it back into view — into the middle of the still-small window.
When the split's rows are handed back the cursor stays where it was put, so the
buffer ends up at a different position.

Verified with `WinEnter`/`WinResized` logging: the cursor jumps at the
`WinEnter` of the source window, *before* any picker window is closed. With
`splitkeep = 'cursor'` the same sequence scrolls the window instead and the
cursor line never changes; `'topline'` behaves like `'screen'` here.

A plain `:belowright split` / `:close` opens and closes cleanly with `'screen'`,
so this only bites when the split is entered/left around the resize (what Snacks
does).

## Fix

`lua/plugins/snacks.lua`, around `require('snacks').setup()`:

- `Snacks.picker.pick` is wrapped to remember the source window, buffer, cursor
  and `winsaveview()` before the picker is created.
- `picker.opts.on_close` (chained, so per-source hooks such as
  `vim.ui.select`'s still run) flips `splitkeep` to `'cursor'` for the duration
  of the close, so nvim scrolls instead of moving the cursor.
- A one-shot `WinClosed` autocmd on the picker's layout root restores the saved
  `splitkeep` and, once the split has given its rows back (`vim.schedule`),
  `winrestview()`s the saved view — but only when the window still shows the
  same buffer at the same cursor, i.e. the picker was dismissed rather than
  confirmed (confirm/jump actions deliberately move the cursor).

Restoring in `on_close` directly does not work: the resize happens later, in the
scheduled `layout:close()`. Saving the view in `on_show` does not work either:
`Picker:show()` runs synchronously inside `Snacks.picker.pick()`, before the
wrapper has the picker instance, and with `splitkeep = 'cursor'` the view has
already changed by then.

Verified in a real UI (tmux): dismissal with the cursor at `zz`/`zb`/`zt`
positions restores `lnum` and `topline` exactly and leaves `splitkeep` at
`'screen'`; confirming a `lines` entry still jumps to the picked line.

Note: `make test`'s `tests/lib/test_tab.lua` failure is unrelated (terminal/`[No
Name]` assertion).
