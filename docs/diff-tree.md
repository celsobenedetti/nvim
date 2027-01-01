# Diff tree sidebar (`:DiffTree`)

An InspectTree-like outline of a `filetype=git` diff buffer, in a left-side
split, in three levels: a **directory group header** per parent directory, the
**files** changed in it, and each file's **hunks**. The lower two are the `diff`
grammar's navigable sections (`block`, `hunk`); the group headers are ours, so
files sharing a parent directory sit together (mini.icons puts a glyph in
front of each basename; not shown here):

```
  lua/lib/
󰄵 M Diff.lua   +407 -168     <- viewed (`<space>`), so it is folded shut
  A git.lua   +86
    @@ -0,0 +1,86 @@
  lua/plugins/
  M treesitter.lua   +6 -1
```

Interaction follows `:InspectTree`: hovering a row scrolls the section to the
top of the diff buffer, `<CR>` jumps there, and the diff buffer's own cursor
keeps the tree in sync.

## Surface

- `:DiffTree` (any buffer that parses as `diff`) — toggles the sidebar on
  whatever diff buffer is in the current window: `:Diff`'s own tab (the
  fugitive summary + patch split, or the single patch window its `<rev>`
  forms open, `after/plugin/Diff.lua`), a plain
  `:Git diff`/`:Git show`/`:Git log -p`, anything the git→diff treesitter
  alias covers. See `after/plugin/DiffTree.lua`.
- `glt` and `s` in `filetype=git` patch buffers — see `after/ftplugin/git.lua`.
  `s` is the quick toggle and is bound in the tree buffer too, so one key opens
  and closes the sidebar from either side. Being buffer-local it shadows
  flash.nvim's `s` only inside patch buffers (`S` and `f`/`t` are untouched),
  and normal-mode `s` has nothing to substitute in a `buftype=nowrite` buffer
  anyway.
- All of these call `lib.Diff.open_tree()`, which toggles: a second call closes
  the tree.

The sidebar opens 30 columns wide the first time, and after that at **the share
of `'columns'` it had when it was last closed** for that buffer (`tree_width` /
`record_tree_ratio`) — so toggling it off and on keeps a `<C-w>>` resize, and a
terminal resized in between keeps the proportion rather than the column count.
It never opens so wide that the diff window is left under 10 columns. Rows are
rendered for the actual width, which is what decides how much room a long name
gets before it is truncated. The window carries no number column (`nonumber` +
`norelativenumber`).

The git→diff treesitter alias (`after/plugin/autocmds.lua`, see
`docs/ts-git-diff-alias.md`) makes fugitive patch buffers parse with the
`diff` grammar, so the tree works on `:Diff`, `:Git diff/show/log -p`.

## Rows

`lib.Diff.tree_rows(bufnr)` walks the parse tree and returns one flat list of
three row kinds:

- **dir** (one space in): the parent directory with its trailing slash
  (`lua/lib/`, `./` for repo-root files). Emitted once per directory, in
  first-appearance order, with every file of that directory underneath it.
- **block** (a file, also one space in): ` <status> <icon> <name>   <+N -M>` — the
  **basename** only, since the directory is the header above it. `status` is
  `A`/`D`/`R`/`M` (added / deleted / renamed / modified), read from git's
  `new file mode` / `deleted file mode` / `rename from|to` line and falling
  back to the `/dev/null` side of the `---`/`+++` pair. The path itself comes
  from the `+++ b/x` line (falling back to the `diff --git` command's last path
  token, `/dev/null`-aware for deletions). The `+N -M` summary sits **three
  spaces behind the name** — right-aligning it at the sidebar's edge parked
  every short name's summary a screen away from it. The name is truncated with
  `…` only when the two together would overflow, so the summary stays
  readable.
- **hunk** (indented under its file): the full `@@ -a,b +c,d @@` line,
  including git's trailing function/class heading — the `location` node's text,
  whose range the row keeps as `location` for the hover highlight.

Grouping is by directory **key**, not by consecutive runs: git's path sort
interleaves them (`a/b.txt`, `a/bb/z.txt`, `a/c.txt`), which would otherwise
open `a/` twice. Files pulled up to their group keep their own `lnum`, so
nothing about the jump targets changes.

Every row carries `lnum` (1-based jump target) and `range` (0-based node span,
used for containment); a dir row borrows both from its first file, which is
what hover and `<CR>` act on there. Hunk rows
also carry their block's `path`, so file-scoped actions (`ga`) work from any
row kind but a dir, plus `location`, the span hover highlights. Dir rows instead carry `blocks`, the header line of every
file in the group, so one fold command can fold all of them.

**Columns 0-1 are blank on every row kind** — they are the gutter the viewed
marks paint into (see `<space>` below), so nothing shifts when one appears.
Two cells rather than one: the glyph needs a space after it or it runs into
the row's first character, and the blank has to be exactly as wide.

Colours come from extmarks in the `lib.diff.tree` namespace: the group header
as `Directory`, the status letter as `DiffTreeAdd`/`DiffTreeDel`/`Changed`,
the mini.icons glyph in its own group, the `+N -M` change counts split into
their add/remove sides as `DiffTreeAdd`/`DiffTreeDel` (so the counts read like
the lines they count — an `A` and a `+N` mean the same thing, so they wear
the same colour), and hunk rows dimmed as `Comment`. Like the filepath bar's
counts, which those two groups are linked to, they are **foreground-only**:
nvim's own `Added`/`Removed` are background washes, and nothing in the sidebar
wears a background it did not ask for. Viewed rows
add a second namespace, `lib.diff.tree.viewed`: `DiffViewedSign` on the
gutter glyph, `DiffViewed` over the rest of the line, both at priority 4200
so they sit above the row colours (`after/plugin/diff-colors.lua` derives them
from the active colorscheme: `DiagnosticOk`'s green for the glyph, `LineNr`'s
grey for the row).

## Interaction (mirrors `:InspectTree`)

- **Hover** — `CursorMoved` in the tree (`M.tree_focus`) does three things to
  the diff window, and never moves focus out of the tree; only `<CR>` moves
  you. A dir row acts on its first file, so hovering a group previews where it
  starts. **Folds are left exactly as they are**: hovering is a scroll, not an
  edit of the fold state, so a closed section stays closed until `zo`/`zO` on
  the row opens it.
  1. **park it on top** — `zt`, on every hover and not only when the section is
     off-screen. It **respects the diff window's `'scrolloff'`**: the section
     lands that many lines below the top edge, keeping the usual margin of
     context. That needs the diff window's cursor to move there too (see the
     gotcha below).
  2. **highlight the section** — a block row re-emits lib.diff_filepath's
     overlay bar on its hover palette (`DiffFileBarHover*`); the header line's
     visible pixels belong to that extmark, whose `virt_text` chunks no second
     extmark can restyle, so the bar has to carry the palette itself. A dir row
     previews its first file, so it lights up that file's bar. A hunk row
     highlights its `@@` header line — the `location` node's exact span (git's
     trailing function heading included, the node covers it) — with a
     `DiffHunkHover` extmark in the `lib.diff.tree.hover` namespace. That one
     is plain buffer text, so the group is background-only and the treesitter
     foreground of the `@@` line survives underneath. Both hover surfaces take
     `Visual`'s background (`after/plugin/diff-colors.lua`), so the two row
     kinds read the same. One mark at a time: every hover clears the namespace
     first, and leaving the tree (`BufLeave`) or closing it drops both the
     highlight and the bar hover.
  3. **refresh the sticky context** — nvim-treesitter-context for the *diff*
     window, so hovering a hunk keeps its `diff --git` header (filepath bar
     included, see `docs/diff-filepath-bar.md`) pinned above it even though the
     cursor is in the tree. The plugin only ever updates the **current** window
     (`nvim_get_current_win()` in its `CursorMoved`/`WinScrolled` handler, and
     `WinScrolled` is not one of its multiwindow events), so `refresh_context`
     drives its two winid-parameterized internals for the diff window itself:
     `treesitter-context.context.get(win)` → `render.open(win, …)`, or
     `render.close(win)` when there is no context. It no-ops when the plugin is
     absent (`-u NONE` in the tests) or switched off (`:TSContextToggle`), and
     runs *after* the `zt` — the context is computed from the window's topline.
     The diff grammar's context query is `[(block) (hunk)] @context`, so a hunk
     hover pins the file header and a block hover has nothing above it to pin
     (the float is closed).
- **`<CR>`** — jumps the diff window's cursor to the row's `lnum`, reusing a
  window that already shows the diff buffer (never splitting a new one: the
  native jump only reuses a window showing a "normal" buffer, and fugitive's
  `Git` output buffers are `buftype=nowrite`).
- **`q`** / **`s`** — close the tree (`s` is the toggle from the diff side).
- **`J`** / **`K`** — scroll the diff window down / up without leaving the
  sidebar: one line per press, `v:count` lines with a count (`5J`), and the
  sticky context recomputed afterwards, same as on hover. `normal! <C-e>` runs
  through `nvim_win_call`, so the diff window is briefly current and
  `'scrolloff'` can drag its cursor along — see the sync gotcha below.
- **`ga`** — stages the row's file via `lib.git.add` (same flow as
  `ga` in a normal buffer or in the patch buffer — `Git add -p` for unstaged
  changes, plain `git add` when untracked). Focus moves to the diff window
  first, so fugitive's interactive split doesn't open inside the 30-column
  sidebar. From a hunk row it stages the whole file (rows carry their block's
  path); on a dir row it does nothing — group headers carry no path, and
  staging a whole directory is not what `ga` means anywhere else.
- **`gf`** — opens the row's file at the line its section points at: a hunk
  row lands on the hunk's first new-side line, a file or dir row on line 1
  (their `lnum` is a `diff --git` header, and `lib.Diff.file_location` maps
  anything outside a hunk to the top of the file). The same key does the same
  thing from the patch buffer itself (`after/ftplugin/git.lua`), where the
  cursor's own line is what gets mapped — a `+`/context line onto the line it
  became, a `-` line onto the line that replaced it. Paths in a patch are
  root-relative, so they are resolved through `lib.git.root`; a file that is
  not in the work tree (a deletion, an old-vs-old diff) warns instead.

  Where it opens depends on the tab. When the patch is a **split beside code**
  (`:Git show` / `:Git diff`, which fugitive opens as a split of the current
  tab), `lib.fs.open_in_current_tab` edits that sibling window, so the diff
  stays on screen. `:Diff`'s own tab has no code window — its only siblings are
  the DiffTree sidebar (`buftype=nofile`) and the patch buffer itself — so it
  falls back to `lib.fs.open_in_first_tab`, the working tab. Either picks a
  window already showing the file, else the first normal one; a sidebar,
  terminal or float is never replaced.
- **`<space>`** — flags the row as **viewed**, GitHub's review checkbox:
  `󰄵` in its gutter and the label dimmed. Propagation, in
  `lib.Diff.tree_toggle_viewed`:
  - a **file** row carries its hunks with it,
  - marking the last unviewed **hunk** of a file marks the file too (unmarking
    any of them clears it again),
  - a **dir** header does its whole group at once, and is itself shown viewed
    exactly when every file under it is (it stores no flag of its own).

  A file that just became viewed then **folds shut on both sides** — its row
  here and its `diff --git` section in the diff buffer, the pair `zc` on that
  row closes — and unfolds when the flag is cleared, so what is left open is
  what is left to review. A file with no hunks (binary/rename) folds only in
  the diff: its tree row starts no fold, and folding that line would collapse
  its whole directory.

  The **diff buffer shows the same flags**, repainted by `paint_viewed_src` on
  every toggle and when the tree opens:
  - every **file** leads its filepath bar with a **checkbox**: `󰄵`
    (`DiffFileBarViewed`) when flagged, `󰄱` (`DiffFileBarUnviewed`) when not,
    each with a hover-palette variant. Both states are drawn, unlike the tree's
    gutter, which stays blank until a row is viewed — the sidebar has dir rows,
    whose flag is derived rather than toggled, while on a bar the empty box is
    the only thing saying the file can be marked at all. Both glyphs are one
    cell wide, so ticking one shifts nothing after it. It has to be a
    chunk of that bar rather than a mark over it: the bar is one overlay
    extmark, and no later extmark can restyle another's virt_text — the same
    constraint hover works around (`lib.diff_filepath.chunks_for`, which asks
    `lib.Diff.file_viewed`).
  - a viewed **hunk** gets a `󰄵` **sign** on its `@@` header
    (`sign_hl_group = DiffViewedSign`) and that header line dimmed, in the
    `lib.diff.viewed` namespace. `'signcolumn'` is `yes` globally, so the column
    is already reserved and the sign shifts no text; the hunk's body keeps its
    diff colours, exactly as the tree dims the row and not the section.

  The flags live on the **diff** buffer (`vim.b.diff_tree_viewed`, a
  `f:<path>` / `h:<path>:<@@ line>` → `true` map), so closing and reopening the
  sidebar repaints them and a fresh `:Diff` starts clean. They are
  **ephemeral**: a patch buffer is `bufhidden=delete`, so closing the tab
  forgets them — there is no on-disk store keyed by PR the way GitHub has.
  Closing the sidebar leaves the diff buffer's own marks in place — they belong
  to the patch, not to the sidebar. `<space>` is the
  leader key everywhere else; buffer-locally in a nomodifiable list of sections
  there is nothing worth having a `<leader>` chord for.

  **`<space>` works from the patch buffer too, with no sidebar open**
  (`after/ftplugin/git.lua` → `lib.Diff.src_row_action` → `M.toggle_viewed`).
  It marks the file the *cursor* is in, resolved from the `block` treesitter
  node it sits in rather than from a tree row, which is what makes the mark
  usable in `:Review` — that opens a patch beside the PR body and no sidebar at
  all. Staging, the other thing `<space>` does (in an unstaged `:Diff`), still
  needs the tree: the region it feeds `git apply --cached` is a tree row's
  range, so without one it warns. Both keys write through the same
  `set_viewed`, which mirrors the flags onto whichever surfaces exist.

  The same key does the same thing from the patch buffer itself
  (`after/ftplugin/git.lua` -> `lib.Diff.src_row_action`): it resolves the
  deepest row containing the diff cursor (`M.tree_row_containing`, a hunk over
  its file) and runs this exact action on it — staging in a no-arg `:Diff`
  (`vim.b.diff_stageable`), the viewed toggle otherwise — so reviewing never
  needs a hop to the sidebar. Two differences, both forced:
  - the **sidebar has to be open** (it owns the rows and the marks); with it
    closed the key warns instead, and `s` opens it;
  - the **cursor stays put**. The tree's `<space>` advances a row; advancing
    the diff cursor would scroll away from what was just marked. Staging
    refreshes the diff either way, and focus comes back to the diff window
    (`refill_working_tree` ends in the tree only when the press came from it).
- **`z` fold commands** — fold the **diff buffer**, mirrored onto the tree.
  `lib.Diff.tree_fold(tree_buf, key)` drives all of them from one spec table
  (`TREE_FOLD_ACTIONS`):
  - *line-scoped* `za` `zA` `zc` `zC` `zo` `zO` — act on the row's section: a
    file row folds its whole `diff --git` block, a hunk row its `@@` section,
    and a **dir row every block in its group** (the diff buffer has no
    directory level of its own, so the command is sent once per member file,
    and the direction comes from the tree's own fold — that is what `za`
    toggles there).
    `toggle` (`za`/`zA`) reads the current state, the capitals pass `!` for the
    recursive form. Sent as the range form (`:{lnum}foldclose`), which acts on
    a line **without moving the diff window's cursor** — unlike `normal! zc`.
    Note the native scoping: a command only touches folds containing that line,
    so `zC` from a *hunk* row is what closes the enclosing block.
    Dir and file rows mirror the new state onto their own fold here, so a
    collapsed directory hides its files and a collapsed file its hunk rows;
    hunk rows have no tree fold to mirror. The mirror only acts when the row's
    fold isn't already in that state (see the `:foldclose` gotcha below).
  - *window-wide* `zR` `zM` `zr` `zm` — only move the window's `'foldlevel'`,
    so they are cursor-independent and get forwarded verbatim (with a count:
    `3zm`), then re-run in the tree window. The tree simply has one level more
    than the diff: `zM` collapses it to one row per **directory** (the diff to
    one line per file), `zr` from there reveals the file rows, `zR` expands
    everything again.
  - not forwarded (act on the tree only): `zv`, `zx`/`zX`, `zn`/`zN`/`zi`, and
    the `zj`/`zk` motions. Folding in the diff buffer itself is not mirrored
    back onto the tree.
  - a row with no fold at all (binary/rename block, or folds off) notifies
    once; a repeated `zo`/`zc` in the same direction is a silent no-op (that is
    an `E490` from `:foldopen`/`:foldclose`).
- **Bidirectional** — `CursorMoved` in the diff buffer moves the tree cursor
  to the deepest row (hunk over block) containing the source cursor, and paints
  that row in the sidebar while the diff window is focused (the `DiffTreeActive`
  wash, in the `lib.diff.tree.active` namespace). It is the reverse of the
  hover marks: hover lights the *diff* section while the *tree* is focused;
  this lights the *tree* row while the *diff* is — and for the same reason
  (cursorline only draws in the focused window, so the sidebar's own cursor is
  invisible while you read the patch). One mark at a time, cleared when the
  tree regains focus (its cursorline and hover take over) and when the diff
  cursor leaves every row (e.g. a `:Git log -p` commit header).
- **Fold (the tree's own)** — `foldmethod=expr` +
  `lib.Diff.tree_foldexpr()`, three levels mirroring the rows: a dir header
  opens level 1, a file row opens level 2 when it has hunks, and hunk rows sit
  at level 2. So `zc` on a directory hides its whole subtree, `zc` on a file
  hides its hunks, and `'foldlevel'` 0/1/2 gives dirs / dirs+files /
  everything. A file without hunks (binary/rename) is a plain line inside its
  group.

`'scrolloff'` doubles as the room the context float needs: at the default 4,
`zt` leaves four lines above the section and the float (`max_lines = 3`) paints
over those instead of over the section itself.

## Lifecycle

`open_tree` records the tree window and an augroup on the source buffer
(`vim.b.diff_tree_win` / `diff_tree_group`, plus `diff_tree_viewed` once
anything is marked); it changes no window options there. The tree closes (and the group is deleted) on: `q`, a second
`:DiffTree`, or `BufHidden`/`BufUnload` of the source buffer. Leaving the tree
drops the hovered block's bar back to its normal palette; entering it drops the
diff-cursor row wash (`DiffTreeActive`), whose own cursorline and hover take
over.

## Testing

`tests/integration/test_diff_tree.lua` (`make test-integration`) covers
`tree_rows` (the dir/file/hunk shape, paths, statuses, summaries, `@@` text,
ranges, a group's `blocks`), `tree_row_containing`, the rendered buffer lines,
the fold options **and the resulting fold levels**, the default width and
the missing number column, the width restored on reopen, `s` closing the tree, the hovered file's bar (and
that a dir row previews its first file), hover's `zt` (topline with a non-zero
`'scrolloff'`, the source cursor, and that a closed section stays closed), the
hovered hunk's `@@` highlight (its exact span, that only one exists at a time,
and that leaving the tree clears it), `J`/`K` scrolling (with counts, the clamp
at the first line, and that neither focus nor the tree cursor moves), the
source->tree sync ignoring moves made from the tree, the diff-cursor row
wash (that it tracks the cursor from the diff window, moves between hunks and
file rows, clears when the tree is focused and repaints when the diff is, and
is left cleared while hovering in the tree), the `<CR>` jump, every
forwarded fold command
(`za`/`zA`/`zc`/`zC`/`zo`/`zO` on all three row kinds, `zR`/`zM`/`zr` incl. a
count, plus the tree mirror and the no-op repeats), the `ga` hand-off to
`lib.git`, and the toggle-close. A second fixture covers the grouping itself:
files spread over `./`, `lua/`, `lua/lib/` and `new/`, with `lua/lib/`
interrupted mid-patch, one file of every status, a rename with no hunks, and a
name long enough to be truncated.
`tests/integration/test_diff_viewed.lua` covers the viewed marks from the
sidebar, and `tests/integration/test_diff_viewed_review.lua` covers them from
the patch buffer with no sidebar open — a real fugitive `base...head` diff, the
shape `:Review` opens — including the marks surviving a refresh. Between them:
the
propagation in all three directions (hunk → file, file → hunks, dir → group),
the glyph and the two highlight spans, that TREE_NS's row colours survive the
gutter edit, the folds a viewed file closes on both sides, the diff buffer's
own marks (a sign per viewed hunk, the glyph chunk in a viewed file's bar and
its absence from an unviewed one, both cleared again when the flag is), and the
flags being restored when the sidebar is reopened.
`lib.git.add` itself is covered against a throwaway repo in
`tests/integration/test_diff_ga.lua`, and the `gf` flow — `file_location`'s
line mapping (both hunks of a file, deletions, additions, context, the
outside-a-hunk fall-back to line 1, a `+0,0` deletion-only hunk),
`open_in_first_tab`'s window choice (reuse, clamped line, skipped sidebar),
`open_in_current_tab`'s sibling-window pick, and both entry points — in
`tests/integration/test_diff_gf.lua`.

## Gotchas

- **A closed fold drops virtual text.** With `'foldtext'` empty (this config's
  default) the fold's first line is drawn as itself — highlighting included,
  but *not* its extmarks' virt_text. A viewed file collapses, so an overlay
  glyph would vanish exactly when it matters most; `paint_viewed` therefore
  writes the `󰄵` into the row's gutter cell as real text
  (`nvim_buf_set_text` on column 0 only, which shifts the row's other extmarks
  along with it instead of dropping them the way replacing the line would).

- **A window's cursor pins its view.** nvim keeps the cursor on screen, so a
  `winrestview({ topline = … })` that would scroll it out of view is undone —
  the pre-`zt` "reveal if off-screen" scroll therefore did nothing for any
  section further away than a screen. Hover moves the diff window's cursor to
  the section and then `zt`s. Moving a **non-current** window's cursor fires no
  `CursorMoved`, so the source→tree sync autocmd cannot loop back on this.
- **`CursorMoved` never fires under `--headless`** (no UI). The hover and
  bidirectional autocmds can't be driven by feeding cursor moves in tests;
  `tree_focus` / `tree_row_containing` are called directly, and the sync
  autocmd itself with `nvim_exec_autocmds`.
- **The source→tree sync must ignore its own side effects.** Hover moves the
  diff window's cursor and `J`/`K` let `'scrolloff'` push it; if the sync
  followed those, it would move the tree cursor, hover that row, and `zt` the
  view back — a scroll that snaps home. It therefore acts only on moves made
  while the diff window is the current one, with a `scrolling` flag covering
  the tick `nvim_win_call` makes it current for.
- **`index` commit hashes must be 4–64 hex chars** for the `diff` grammar to
  keep parsing a block; short fake hashes (`index 111..222`) turn the section
  into an ERROR node and drop its hunks. Tests use `1111111..2222222`.
- **Buffer vars before `foldmethod`**: assigning `'foldmethod'` evaluates the
  foldexpr immediately. `open_tree` used to store `vim.b.diff_tree_rows` after
  setting the option, so that first evaluation saw no rows, cached level 0 for
  every line, and — nothing ever edits the tree buffer to invalidate the cache
  — no row folded, in the tree or (once the `z` forwarding existed) anywhere. The rows are now
  stored first; the test asserts `foldlevel()`, not just the option values.
- **`:foldclose` climbs.** On a line whose innermost fold is already closed it
  closes the *enclosing* one — native `zc` behaviour. The tree has a directory
  level the diff buffer hasn't, so a second `zc` on a file row would fold its
  whole group away here while nothing moves there. The mirror therefore only
  runs when the row's own fold isn't already in the wanted state
  (`mirror_fold`).
- **`multiwindow = true` is required** (`lua/plugins/treesitter.lua`). With it
  off, nvim-treesitter-context binds its close handler to `WinLeave`/`BufLeave`
  — entering the tree would close the diff window's context — and every update
  it runs for the tree window calls `Render.close_contexts({ tree_win })`,
  garbage-collecting the context we just opened for the diff window. The flag
  is global, so contexts now render in every visible window, not only the
  current one.
- **Folds in the diff window**: the forwarded `z` commands need real folds
  there, so
  `after/ftplugin/git.lua` sets `foldmethod=expr` +
  `v:lua.vim.treesitter.foldexpr()` per patch window (the diff grammar's
  `folds.scm` captures `block`, `hunks`, `hunk`). The global default is
  `indent`, and the treesitter plugin only stamps expr folding on whichever
  window is current when it configures itself.
- **Deletions** emit `+++ /dev/null`; `block_path` treats that as "no new
  path" and falls back to the `diff --git` command line (the pre-existing
  quickfix builder did not, and would label a deleted file `dev/null`).
