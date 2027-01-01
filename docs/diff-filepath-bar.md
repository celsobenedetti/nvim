# Inline filepath bars for `diff --git` headers

Each `diff --git a/x b/x` header line in fugitive patch buffers
(`filetype=git`: `:Git diff` / `show` / `log -p`, incl. `:Diff`) is rendered
as a winbar-like bar — `checkbox icon path  +N -M` — instead of the raw
header. The buffer text is never modified: the bar is pure extmarks.

```
󰄱 󰦪 dir0/file108.txt +3 -3
󰄵 󰦪 dir0/file108.txt +3 -3   <- viewed (`<space>`)
```

The leading **review checkbox** is GitHub's per-file "Viewed"
(`lib.Diff.toggle_viewed`, docs/diff-tree.md). It is drawn in both states,
not only when ticked: it is the only thing on the line saying the file can be
marked at all, and both glyphs are one cell wide, so ticking one shifts
nothing after it.

## Pipeline

```
fugitive streams output ──► filetype=git buffer
        │                        │
        │              after/ftplugin/git.lua   (FileType + on_lines)
        ▼                        ▼
  buffer lines ──────► lib.Diff.parse_blocks(bufnr)
                               │
              1. treesitter `diff` grammar: `block` nodes + `+`/`-` stats
              2. new path (strip a/ b/ i/ w/ prefix, C-quoting)
              3. mini.icons glyph + hl
                               ▼
                  extmarks in ns "nvim.diff_filepath"
                  conceal = "", virt_text_pos = "inline"
```

## Mechanism

`lib.diff_filepath.render(bufnr)` clears and re-sets one extmark per block, on
the block's 0-based header row:

- `conceal = ''` over exactly the header text (`end_col = #header`) hides it,
  however long it is. An earlier version overlaid the bar on the raw text
  instead, painted invisible with an `fg == bg` group: `'overlay'` virt_text
  only covers as many cells as the bar's own width, so the rest of the header
  — always longer than the bar — showed through unstyled. `conceal` has no
  such limit. It needs `'conceallevel'` 2 and a `'concealcursor'` covering
  every mode, both set per buffer-in-window in `after/ftplugin/git.lua`.
- `hl_group = 'DiffFileBar'` with `hl_eol = true` washes the rest of the
  screen line in the bar's background.
- `virt_text` with `virt_text_pos = 'inline'` stands the bar in its place:
  `{checkbox, DiffFileBar(Un)Viewed}`, `{icon, mini.icons hl}`,
  `{path, DiffFileBarPath}`, and the `+N -M` change counts split into their
  add/remove chips: `{'+N', DiffFileBarAdd}`, `{'-M', DiffFileBarDel}` — each
  side wearing the diff wash, the same green/red the DiffTree's file rows
  paint them with.
- Default extmark priority (4096) draws above treesitter's 100.

A hovered block and a viewed one are both re-emitted as whole marks rather
than restyled: no extmark can change another's baked-in virt_text highlights,
which is why the checkbox is a chunk of the bar and not a mark layered over
it.

## treesitter-context integration

The namespace is named `nvim.diff_filepath` **on purpose**.
`nvim-treesitter-context` renders its sticky context line in a separate
floating scratch buffer and mirrors source extmarks into it via
`render.copy_extmarks`, which filters to namespaces whose name starts with
`nvim.`:

```lua
for nm, id in pairs(api.nvim_get_namespaces()) do
  if vim.startswith(nm, 'nvim.') then namespaces[id] = true end
end
```

So the single in-buffer extmark shows up both on the header line and in the
context window with no treesitter-context fork. The `diff` context query
captures `(block)` clamped to its first line, so the bar maps to row 0 of the
context buffer.

## Data

`lib.Diff.parse_blocks(bufnr)` is the shared parse behind this feature and
`M.tree_rows` (the `:DiffTree` sidebar). Each block:

```
{ row, lnum, path, icon, icon_hl, adds, dels, summary }
```

## Highlight groups

Defined in `after/plugin/diff-colors.lua` (`apply()`, re-applied on
ColorScheme). Nothing else defines them — they are invented here — so without
that block the bar renders colourless, which is what it did while the file sat
commented out in full. They derive from the **active colorscheme** rather than
from fixed values, because the groups that file also restyled
(`DiffAdd`/`DiffDelete`/`Added`/`GitSigns*`) are the colorscheme's own, and
overriding those to match a fixed palette would fight the theme:

- `DiffFileBar` — `bg` from `TreesitterContext` (then `Folded`, `CursorLine`).
  It washes the whole screen line (`hl_eol`) under the concealed header.
- `DiffFileBarPath` — the same bg, `fg` from `Normal`. A colorscheme that
  leaves `Normal` to the terminal yields no fg, which is the right answer: the
  chunk falls back to the default foreground and the path reads as plain text.
- `DiffFileBarViewed` / `DiffFileBarUnviewed` — the checkbox: `DiagnosticOk`'s
  green when ticked, `Comment`'s grey when empty (legible, but not competing
  with the path beside it).
- `DiffFileBarAdd` / `DiffFileBarDel` — the change-count chips, `bg` from
  `DiffAdd` / `DiffDelete` so the counts read like the lines they count. The
  fg is explicit because a virt_text chunk inherits its anchor cell's fg where
  unset, and the anchor here is the concealed header text. They keep their
  washes on the hover palette too: hovering swaps the path palette, the counts
  stay what they mean.
- `DiffFileBarHover*` — the same set over `Visual`'s background.

Taking the bar's bg from `TreesitterContext` is what makes it blend into
treesitter-context's floating window, where the same extmark is mirrored.

## Trigger

`after/ftplugin/git.lua` attaches an `on_lines` watcher (coalesced to one
`vim.schedule` per tick) because fugitive sets `filetype=git` before its job
streams the diff — same timing as the old word-diff emphasis
(docs/diff-emph.md, deprecated).

## Testing

- Integration: `tests/integration/test_diff_filepath.lua` — buffer text
  unchanged; extmarks carry the expected `virt_text` chunks, positions, and
  highlight groups. `tests/integration/test_diff_viewed_review.lua` covers the
  checkbox in both states against a real fugitive patch.
- The treesitter-context copy behavior is pinned by the namespace-name filter
  (the `nvim.` prefix), verified headless against the real plugin's
  `render.open` during development.
