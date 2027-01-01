# The patch buffer winbar

The winbar over a fugitive `filetype=git` buffer — `:Diff`, `:Review`,
`:Git diff`, `:Git show`, `:Git log`. Built by `SPECIAL_FILETYPES.git` in
`after/plugin/winbar.lua`; the file count comes from `lib.Diff.file_count`.

Two shapes:

```
   git diff dev...HEAD |  Files changed 12      -- any patch buffer
   dev...feat/VA-4913 |  Files changed 20       -- a :Review patch
```

- **Head** — the command fugitive ran (`FugitiveResult().args`), under
  `config.icons.git.diff`. A `:Review` buffer instead names the PR's ref
  range under `config.icons.git.github`.
- **Tail** — `config.icons.separator.vertical`, then
  `config.icons.git.changed` and the file count.

## What makes a patch a review

`b:git_diff_label`, which only `:Review` sets (`after/plugin/review.lua`), to
`<baseRefName>...<headRefName>`. It is there because `:Review` diffs *SHAs*
(`baseRefOid...headRefOid`, so a merged PR whose branch is gone still
resolves), and `git diff -p 541bc72...a93f0e1` is not a useful thing to read
off a bar. The buffer keeps the real SHAs — `lib.remark_diff` needs them — so
only the bar is swapped.

The label doubles as "this patch came from a PR", which is what selects the
GitHub glyph. A `:Diff dev...HEAD` sets no label and shows its command.

## The count is a scan, not a parse

`lib.Diff.file_count` counts lines starting with `diff ` at column 0 rather
than calling `lib.Diff.parse_blocks`. The winbar is a `%!` expression,
re-evaluated **on every redraw, for every window**, and on a 200-file patch:

| | |
| --------------------------- | ----------- |
| `lib.Diff.parse_blocks`     | ~20.7ms     |
| scan for `^diff `           | ~0.34ms     |
| read `b:changedtick`        | ~0ms        |

`parse_blocks` also does much more than count (per-file icons, paths, ±stats)
and needs a treesitter parser attached, which is not guaranteed when the bar
first renders.

Even 0.34ms per keystroke per window is waste, so the result is cached against
`b:changedtick` (`b:diff_file_count`, `b:diff_file_count_tick`): computed once
per edit, and a redraw that changed no text costs a variable read. Setting a
buffer variable does not bump `changedtick` — only text does — so the cache
does not invalidate itself. It also means the auto-refresh
(`docs/diff-refresh.md`) updates the count for free: it rewrites the buffer,
`changedtick` moves, the next redraw recounts.

Buffer-local vars rather than a module-local table keyed by `bufnr`: patch
buffers are `bufhidden=delete` and nvim reuses buffer numbers, so a
bufnr-keyed cache would hand a stale count to an unrelated buffer.

**Why `^diff ` is safe.** Every content line in a unified diff carries a ` `,
`+` or `-` prefix, and a commit message body is indented, so a line starting
with `diff ` at column 0 is always a file header. It matches what fugitive
actually emits (`diff --git i/a.txt w/a.txt`, with the `i/`/`w/` mnemonics)
and also `diff --cc` from merge commits — which `parse_blocks` counts too, so
the two never disagree. The test asserts that equality directly.

## Zero is not shown

`Files changed 0` never renders; the segment is dropped. That covers a
`:Git log` with no patch in it, and a diff buffer fugitive has not filled yet
— its job is async, so the bar can render first. The next redraw after the
content lands picks the count up on its own.

## Testing

`tests/winbar/test_git_winbar.lua` (`make test-integration`), against real
fugitive buffers in a throwaway repo: the plain and `:Review` bar strings
whole, the SHA range not leaking into a review bar, `file_count` agreeing with
`#parse_blocks`, the cache not moving `changedtick`, `diff --cc` counted, and
both no-patch cases dropping the segment.
