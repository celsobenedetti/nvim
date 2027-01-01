--- Highlight groups for the diff surfaces this config draws itself: the
--- inline filepath bar on each `diff --git` header (lib.diff_filepath), its
--- review checkbox, the DiffTree sidebar's viewed marks and hover, and the
--- fold surface patch windows map `Folded` to. Nothing else defines them --
--- they are invented here -- so without this block they resolve to nothing
--- and every one of those surfaces renders colourless.
---
--- Derived from the active colorscheme instead of from fixed values. The
--- delta-derived palette this file used to apply (below, commented out) also
--- restyled DiffAdd/DiffDelete/DiffText/Added/Removed/GitSigns*, which the
--- colorscheme now defines itself; reviving it wholesale would override the
--- theme. These groups take their colours *from* those groups instead, so
--- the bar follows whatever colorscheme is loaded.

---@param name string
---@return vim.api.keyset.get_hl_info
local function hl(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false })
end

---The first of `names` that defines `field`, or nil when none does -- in
---which case the attribute is left unset, and a virt_text chunk falls back to
---the default foreground. That is the right answer for a colorscheme that
---leaves `Normal` to the terminal, which is exactly when this returns nil.
---@param field 'fg'|'bg'
---@param names string[] most specific source first
---@return integer?
local function inherit(field, names)
  for _, name in ipairs(names) do
    local value = hl(name)[field]
    if value then
      return value
    end
  end
  return nil
end

local function apply()
  -- The bar carries **no background of its own**: it sits on whatever the
  -- window's is, like the rest of the patch. It used to wash its line in
  -- TreesitterContext's background and wear the DiffAdd/DiffDelete washes on
  -- its `+N -M`, which read as a black strip with a green and a red chip in
  -- it -- three backgrounds on a line whose neighbours have none. Meaning now
  -- rides entirely on the foreground.
  --
  -- Hover is the one exception, below: a selection has to be a background to
  -- be a selection.
  local hover_bg = inherit('bg', { 'Visual', 'CursorLine' })
  -- Added lines, and "settled": the `+N` count, the ticked checkbox, and the
  -- sidebar's gutter glyph.
  local add_fg = inherit('fg', { 'DiagnosticOk', 'Added', 'diffAdded', 'String' })
  -- Removed lines: the `-M` count.
  local del_fg = inherit('fg', { 'DiagnosticError', 'Removed', 'diffRemoved', 'ErrorMsg' })
  -- An *empty* checkbox has to be legible -- it is the affordance saying the
  -- file can be marked at all -- without competing with the path beside it.
  local quiet_fg = inherit('fg', { 'Comment', 'LineNr' })
  -- Done, and therefore out of the way: a viewed sidebar row's text.
  local faded_fg = inherit('fg', { 'LineNr', 'Comment' })
  -- The path reads as ordinary text.
  local path_fg = inherit('fg', { 'Normal' })

  -- Deliberately empty. The extmark still sets this group over the line
  -- (`hl_eol`), so it is the lever that would wash the bar's row if one were
  -- ever wanted; with nothing in it the row keeps the window's background.
  vim.api.nvim_set_hl(0, 'DiffFileBar', {})
  vim.api.nvim_set_hl(0, 'DiffFileBarPath', { fg = path_fg })
  -- The ` +N -M` counts read like the lines they count -- as coloured digits
  -- now, not as chips. They keep these foregrounds on hover too: hovering
  -- swaps the path palette, the counts stay what they mean.
  vim.api.nvim_set_hl(0, 'DiffFileBarAdd', { fg = add_fg })
  vim.api.nvim_set_hl(0, 'DiffFileBarDel', { fg = del_fg })
  -- The review checkbox (`<space>`, lib.Diff.toggle_viewed).
  vim.api.nvim_set_hl(0, 'DiffFileBarViewed', { fg = add_fg })
  vim.api.nvim_set_hl(0, 'DiffFileBarUnviewed', { fg = quiet_fg })
  -- A deleted file's icon, standing in for the filetype glyph it has no file
  -- left to take one from. Linked, not copied: it is the same "this is gone"
  -- red as the `-N` beside it and should never drift from it. Note this is
  -- the *icon* -- `DiffFileBarDel` is the count.
  vim.api.nvim_set_hl(0, 'DiffFileBarDeleted', { link = 'DiffFileBarDel' })
  -- Hover palette: an extmark's hl_group cannot restyle another extmark's
  -- virt_text, so a hovered bar is re-emitted wearing these instead. The one
  -- place a background survives -- this is a selection, and the only signal
  -- that the sidebar cursor is on this file.
  vim.api.nvim_set_hl(0, 'DiffFileBarHover', { bg = hover_bg })
  vim.api.nvim_set_hl(0, 'DiffFileBarHoverPath', { bg = hover_bg, fg = path_fg })
  vim.api.nvim_set_hl(0, 'DiffFileBarHoverViewed', { bg = hover_bg, fg = add_fg })
  vim.api.nvim_set_hl(0, 'DiffFileBarHoverUnviewed', { bg = hover_bg, fg = quiet_fg })
  vim.api.nvim_set_hl(0, 'DiffFileBarHoverDeleted', { bg = hover_bg, fg = del_fg })

  -- A closed `block` fold is a bar and nothing else, so it gets the bar's
  -- (absent) background rather than `Folded`'s -- mapped per window with
  -- 'winhighlight' in after/ftplugin/git.lua. lib.fold_hl spreads a source
  -- group's background over the whole fold line and skips a source that has
  -- none, so an empty group here means a folded file reads like the rest of
  -- the patch. That matters more now that a viewed file folds itself shut.
  vim.api.nvim_set_hl(0, 'DiffFolded', {})

  -- DiffTree sidebar: the row the diff cursor is in (a selection again, so a
  -- background), and the viewed marks.
  vim.api.nvim_set_hl(0, 'DiffTreeActive', { bg = hover_bg })
  -- The sidebar's `+N -M` counts, and the `A`/`D` status letters that mean the
  -- same thing. Linked rather than copied: they are the bar's counts on
  -- another surface, and should never drift from them. They exist at all
  -- because nvim's own `Added`/`Removed` are background washes -- which is how
  -- the sidebar ended up wearing chips the bar had just dropped.
  vim.api.nvim_set_hl(0, 'DiffTreeAdd', { link = 'DiffFileBarAdd' })
  vim.api.nvim_set_hl(0, 'DiffTreeDel', { link = 'DiffFileBarDel' })
  vim.api.nvim_set_hl(0, 'DiffViewed', { fg = faded_fg })
  vim.api.nvim_set_hl(0, 'DiffViewedSign', { fg = add_fg })
end

apply()
vim.api.nvim_create_autocmd('ColorScheme', {
  group = vim.api.nvim_create_augroup('diff.colors', { clear = true }),
  callback = apply,
})

-- ---------------------------------------------------------------------------
-- Superseded: the full delta-derived palette, which also restyled the
-- colorscheme's own diff groups. Kept for reference.
-- ---------------------------------------------------------------------------

-- -- Consolidated diff color palette, colorscheme-agnostic, delta north star.
-- --
-- -- Line/char values are delta 0.19.2's actual default theme, extracted from
-- -- its ANSI output (not approximated), so every diff surface in this editor
-- -- matches what `git diff | delta` shows:
-- --
-- --   delta concept             dark      light      usage here
-- --   plus-style           #002800   #D0FFD0   whole added line
-- --   minus-style          #3F0001   #FFE0E0   whole removed line
-- --   plus-emph-style      #006000   #A0EFA0   changed chars in added line
-- --   minus-emph-style     #901011   #FFC0C0   changed chars in removed line
-- --   line-numbers-style   #444444   #444444   fg of line numbers / metadata
-- --
-- -- "change" (a line modified in place) has no delta equivalent — git diff is
-- -- only +/- and delta renders old/new pairs (red minus line + green plus
-- -- line). In gid that pairing is show_deleted (red virt line) + the modified
-- -- line itself, so every "change" surface here uses delta's plus-style GREEN:
-- -- the modified line reads as "new" exactly like an added line. There is no
-- -- yellow anywhere in this palette.
-- --
-- -- Delta-style mapping to editor groups:
-- --   plus-style     -> DiffAdd, DiffChange, diffAdded, diffChanged,
-- --                     diffNewFile, Added, Changed, GitSigns*Ln (linehl),
-- --                     GitSigns* sign glyphs, GitSignsAddPreview,
-- --                     fugitive terminal `+` lines
-- --   minus-style    -> DiffDelete, diffRemoved, diffOldFile, Removed,
-- --                     GitSignsDeleteVirtLn, GitSignsDeletePreview,
-- --                     fugitive terminal `-` lines
-- --   plus-emph      -> DiffText, ChangedText, GitSignsAddInline,
-- --                     GitSignsAddLnInline, GitSignsChangeInline,
-- --                     GitSignsChangeLnInline (gitsigns `change` regions
-- --                     pair green emphasis with the red deleted line),
-- --                     codediff char_insert, PlusEmph (word-level emph in
-- --                     fugitive patch buffers). Emph groups are bg + fg
-- --                     (colored text) for visibility.
-- --   minus-emph     -> GitSignsDeleteInline, GitSignsDeleteLnInline,
-- --                     GitSignsDeleteVirtLnInLine, codediff char_delete,
-- --                     MinusEmph (bg + fg)
-- --   line-numbers   -> GitSignsVirtLnum, diffIndexLine
-- --
-- -- Not delta-derived: the DiffTree hover surface (DiffFileBarHover*) and its
-- -- reverse (DiffTreeActive — the sidebar row the diff cursor is in) take
-- -- Visual's background, so hovering a row in the sidebar or reading the diff
-- -- both read like a selection rather than a diff state. The viewed marks
-- -- (DiffViewed*) do reuse the palette: line-numbers grey for the row,
-- -- plus-style green for the  in its gutter.
--
-- local function apply()
--   -- colors.diff keys resolve against vim.o.background at access time.
--   local p = colors.diff
--
--   -- --------------------------------------------------------------------
--   -- 1. Core diff groups (vimdiff, :Gitsigns diffthis, diff-mode).
--   -- --------------------------------------------------------------------
--   vim.api.nvim_set_hl(0, 'diffFile', { link = 'Comment' })
--   vim.api.nvim_set_hl(0, 'diffSubname', { link = 'Comment' })
--
--   -- Inline filepath bar replacing each `diff --git` header line
--   -- (lib.diff_filepath, wired in after/ftplugin/git.lua). The range group's
--   -- fg matches its bg so the raw header text is invisible beneath the
--   -- overlay virt_text; the chunk groups carry the visible fg. Header bg
--   -- matches TreesitterContext so the bar blends into nvim-treesitter-context's
--   -- floating window.
--   vim.api.nvim_set_hl(0, 'DiffFileBar', { bg = p.header, fg = p.header })
--   vim.api.nvim_set_hl(0, 'DiffFileBarPath', { bg = p.header, fg = p.header_fg })
--   -- The bar's ` +N -M` change counts, split into `+N`/`-M` chunks by
--   -- lib.diff_filepath: each side wears the default diff add/remove wash — the
--   -- same delta palette as DiffAdd/DiffDelete. The fg is explicit because a
--   -- virt_text chunk inherits its anchor cell's fg where unset, and the anchor
--   -- here is the (invisible) header text; add_fg mirrors the added lines in
--   -- the diff buffer (diffAdded), the delete digits take the header's own text
--   -- colour (delta's removed lines keep the default foreground over the wash).
--   vim.api.nvim_set_hl(0, 'DiffFileBarAdd', { bg = p.add, fg = p.add_fg })
--   vim.api.nvim_set_hl(0, 'DiffFileBarDel', { bg = p.delete, fg = p.header_fg })
--   -- The bar's own `` chunk for a file flagged viewed in the DiffTree: the
--   -- sidebar's green check, on the bar's background.
--   vim.api.nvim_set_hl(0, 'DiffFileBarViewed', { bg = p.header, fg = p.add_fg })
--
--   -- The fold surface for patch windows, mapped there with 'winhighlight' in
--   -- after/ftplugin/git.lua. lib.fold_hl gives every closed fold one background
--   -- by copying that group's bg over the whole line; pointing it at the bar's
--   -- header bg means a folded `diff --git` block keeps the bar's color instead
--   -- of flipping to `Folded`, so the bar's overlay chunks — the one layer no
--   -- stamp can outrank — sit on the same background as the rest of the line.
--   vim.api.nvim_set_hl(0, 'DiffFolded', { bg = p.header })
--
--   -- DiffTree sidebar hover (lib.Diff focus_row -> lib.diff_filepath
--   -- set_hover): hovering a tree file row re-emits that block's bar on
--   -- Visual's background — an extmark's hl_group can't restyle another
--   -- extmark's virt_text, so the bar itself must carry the hover palette.
--   -- Visual usually defines only a bg; without one, fall back to the header
--   -- fg so the hover state is still a visible change.
--   local hover_bg = vim.api.nvim_get_hl(0, { name = 'Visual' }).bg or p.header_fg
--   vim.api.nvim_set_hl(0, 'DiffFileBarHover', { bg = hover_bg })
--   vim.api.nvim_set_hl(0, 'DiffFileBarHoverPath', { bg = hover_bg, fg = p.header_fg })
--   -- The summary chips (DiffFileBarAdd / DiffFileBarDel above) deliberately
--   -- keep their diff washes on hover: the path/text swap palettes, the counts
--   -- stay what they mean.
--   vim.api.nvim_set_hl(0, 'DiffFileBarHoverViewed', { bg = hover_bg, fg = p.add_fg })
--
--   -- The reverse hover: while the *diff* window is focused, lib.Diff washes the
--   -- DiffTree row the diff cursor is in (the tree's own cursorline can't show
--   -- it — it only draws in the focused window). Same Visual background as the
--   -- hover surfaces, so both directions read the same: the row you are on is a
--   -- selection. Applied bg-only under the row colours (status letter, icon,
--   -- Comment dim), exactly as the hover surfaces leave the row's foregrounds
--   -- alone.
--   vim.api.nvim_set_hl(0, 'DiffTreeActive', { bg = hover_bg })
--
--   -- "Viewed" marks (`<space>`, lib.Diff.tree_toggle_viewed): the sidebar
--   -- row's text drops to delta's line-numbers grey, so a viewed file still
--   -- reads as done, and the gutter glyph takes plus-style green, the
--   -- palette's "this is settled" colour.
--   vim.api.nvim_set_hl(0, 'DiffViewed', { fg = p.lnum_fg })
--   vim.api.nvim_set_hl(0, 'DiffViewedSign', { fg = p.add_fg })
--
--   vim.api.nvim_set_hl(0, 'DiffAdd', { bg = p.add })
--   vim.api.nvim_set_hl(0, 'DiffDelete', { bg = p.delete })
--   -- Modified lines read as "new" (delta plus-style) - no yellow.
--   vim.api.nvim_set_hl(0, 'DiffChange', { bg = p.add })
--   -- Changed chars inside a changed line: brighter emph bg + colored text.
--   vim.api.nvim_set_hl(0, 'DiffText', { bg = p.add_char, fg = p.add_char_fg })
--
--   -- nvim 0.10+ builtin groups: DiffAdd/DiffChange/DiffDelete/DiffText are
--   -- linked to these by default, and gitsigns' sign groups derive from them
--   -- (highlight.lua fallback chain includes 'Added'/'Removed'/'Changed' for
--   -- nvim >= 0.10). Delta renders the +/- markers with the line's wash, so
--   -- bg-only here puts the sign glyphs in the palette too.
--   vim.api.nvim_set_hl(0, 'Added', { bg = p.add })
--   vim.api.nvim_set_hl(0, 'Removed', { bg = p.delete })
--   vim.api.nvim_set_hl(0, 'Changed', { bg = p.add })
--   vim.api.nvim_set_hl(0, 'ChangedText', { bg = p.add_char, fg = p.add_char_fg })
--
--   -- --------------------------------------------------------------------
--   -- 2. Diff syntax groups (fugitive :Gdiff / :Git diff buffers).
--   -- --------------------------------------------------------------------
--   vim.api.nvim_set_hl(0, 'diffAdded', { bg = p.add, fg = p.add_fg })
--   vim.api.nvim_set_hl(0, 'diffRemoved', { bg = p.delete })
--   vim.api.nvim_set_hl(0, 'diffChanged', { bg = p.add })
--   vim.api.nvim_set_hl(0, 'diffOldFile', { bg = p.delete })
--   vim.api.nvim_set_hl(0, 'diffNewFile', { bg = p.add })
--   -- Metadata (`index abc..def`) dimmed like delta's non-diff lines.
--   vim.api.nvim_set_hl(0, 'diffIndexLine', { fg = p.lnum_fg })
--
--   -- Word-level emphasis inside fugitive patch buffers (`:Git log -p`,
--   -- `:Git show`, `:Git diff`): the changed words within +/- lines, painted
--   -- by after/ftplugin/git.lua extmarks. Emphasis cranked past delta's
--   -- subtle default like the gitsigns inline groups below.
--   vim.api.nvim_set_hl(0, 'PlusEmph', { bg = p.add_char, fg = p.add_char_fg })
--   vim.api.nvim_set_hl(0, 'MinusEmph', { bg = p.delete_char, fg = p.delete_char_fg })
--
--   -- --------------------------------------------------------------------
--   -- 3. Gitsigns inline diffs.
--   -- --------------------------------------------------------------------
--   -- Line-level (`linehl`): GitSigns*Ln, *Nr, *Cul and the sign-column
--   -- groups derive from DiffAdd/DiffChange/DiffDelete via gitsigns' fallback
--   -- chain (highlight.lua), so they pick up the washes in section 1
--   -- automatically. GitSignsStaged* derive the same backgrounds (fg_factor
--   -- only blends fg, which is nil for bg-only groups), matching delta's
--   -- indifference to staged/unstaged — no explicit setup needed here.
--
--   -- Char-level (`word_diff`): gitsigns' fallback for every *Inline group is
--   -- TermCursor, so without these they render as a block cursor. Map them to
--   -- delta's emph styles instead:
--   --   GitSigns*Inline    -> word diff in previews (preview_hunk /
--   --                          preview_hunk_inline added lines)
--   --   GitSigns*LnInline  -> word diff in the buffer (`word_diff`)
--   --
--   -- `change` regions (modified-in-place words) use the plus-emph GREEN, not
--   -- yellow: delta has no yellow, and in gid the red deleted virt line above
--   -- the modified line already conveys "old", so the changed chars read as
--   -- "new" (green). Emphasis is cranked past delta's subtle default: brighter
--   -- bg plus colored text so the changed chars are unmistakable.
--   vim.api.nvim_set_hl(0, 'GitSignsAdd', { fg = p.add_char })
--   vim.api.nvim_set_hl(0, 'GitSignsAddInline', { bg = p.add_char, fg = p.add_char_fg })
--   vim.api.nvim_set_hl(0, 'GitSignsChangeInline', { bg = p.add_char, fg = p.add_char_fg })
--   vim.api.nvim_set_hl(0, 'GitSignsDeleteInline', { bg = p.delete_char, fg = p.delete_char_fg })
--   vim.api.nvim_set_hl(0, 'GitSignsAddLnInline', { bg = p.add_char, fg = p.add_char_fg })
--   vim.api.nvim_set_hl(0, 'GitSignsChangeLnInline', { bg = p.add_char, fg = p.add_char_fg })
--   vim.api.nvim_set_hl(0, 'GitSignsDeleteLnInline', { bg = p.delete_char, fg = p.delete_char_fg })
--
--   -- Removed lines as virtual lines (preview_hunk_inline / show_deleted):
--   -- whole line = minus-style wash, changed chars inside it = minus-emph,
--   -- and the fake line numbers get delta's gray instead of inheriting the
--   -- red wash via the GitSignsDeleteVirtLn fallback.
--   vim.api.nvim_set_hl(0, 'GitSignsDeleteVirtLn', { bg = p.delete })
--   vim.api.nvim_set_hl(0, 'GitSignsDeleteVirtLnInLine', { bg = p.delete_char, fg = p.delete_char_fg })
--   vim.api.nvim_set_hl(0, 'GitSignsVirtLnum', { fg = p.lnum_fg })
--
--   -- Hunk preview popups (preview_hunk): added/removed line washes.
--   vim.api.nvim_set_hl(0, 'GitSignsAddPreview', { bg = p.add })
--   vim.api.nvim_set_hl(0, 'GitSignsDeletePreview', { bg = p.delete })
--   -- GitSignsNoEOLPreview / GitSignsCurrentLineBlame are not diff colors;
--   -- left to the colorscheme.
--   --
--   -- NOTE: the word_diff config docs mention GitSignsAddVirtLnInline /
--   -- GitSignsChangeVirtLnInline for word diff in virtual lines, but those
--   -- groups are not defined upstream (commented out in highlight.lua);
--   -- removed virt lines only ever use GitSignsDeleteVirtLnInLine.
-- end
--
-- apply()
--
-- local augroup = vim.api.nvim_create_augroup('DiffColors', { clear = true })
-- vim.api.nvim_create_autocmd('ColorScheme', { group = augroup, callback = apply })
-- vim.api.nvim_create_autocmd('OptionSet', { group = augroup, pattern = 'background', callback = apply })
--
-- -- -----------------------------------------------------------------------
-- -- Fugitive terminal patch prompts (`:Git add|checkout|commit|reset|restore|
-- -- stage|stash -p/--patch` and `-i/--interactive`) run through a real
-- -- :terminal, not Vim syntax highlighting, so git's own diff output there is
-- -- plain ANSI foreground only (no background). Recreate the DiffAdd/
-- -- DiffDelete wash by layering a bg-only extmark over the terminal buffer's
-- -- `+`/`-` lines (bg-only so the terminal's ANSI foreground for that cell is
-- -- preserved underneath). DiffAdd/DiffDelete carry the palette from section 1.
-- -- -----------------------------------------------------------------------
--
-- local patch_ns = vim.api.nvim_create_namespace('diff_colors_fugitive_patch')
--
-- -- Neovim's terminal buffer name/b:term_title only records the resolved
-- -- executable (e.g. "/usr/bin/git"), not the argv fugitive passed to
-- -- termopen() — so "was this `-p`/`--patch`?" isn't recoverable from the
-- -- buffer at all. Gate on `b:git_dir` instead: FugitiveDetect() sets it on
-- -- every terminal fugitive spawns, and all of those render unified-diff
-- -- `+`/`-` lines worth washing the same way.
-- local function is_fugitive_term(bufnr)
--   return vim.bo[bufnr].buftype == 'terminal' and vim.b[bufnr].git_dir ~= nil
-- end
--
-- ---@param line string
-- ---@return string?
-- local function classify(line)
--   if line:sub(1, 4) == '+++ ' or line:sub(1, 4) == '--- ' then
--     return nil
--   end
--   local first = line:sub(1, 1)
--   if first == '+' then
--     return 'DiffAdd'
--   elseif first == '-' then
--     return 'DiffDelete'
--   end
--   return nil
-- end
--
-- ---@param bufnr integer
-- ---@param firstline integer
-- ---@param lastline integer -1 means end of buffer
-- local function highlight_range(bufnr, firstline, lastline)
--   if not vim.api.nvim_buf_is_valid(bufnr) then
--     return
--   end
--   vim.api.nvim_buf_clear_namespace(bufnr, patch_ns, firstline, lastline)
--   local lines = vim.api.nvim_buf_get_lines(bufnr, firstline, lastline, false)
--   for i, line in ipairs(lines) do
--     local hl = classify(line)
--     if hl then
--       local row = firstline + i - 1
--       vim.api.nvim_buf_set_extmark(bufnr, patch_ns, row, 0, {
--         end_row = row + 1,
--         hl_group = hl,
--         hl_eol = true,
--         priority = 200,
--       })
--     end
--   end
-- end
--
-- vim.api.nvim_create_autocmd('TermOpen', {
--   group = vim.api.nvim_create_augroup('DiffColorsFugitivePatch', { clear = true }),
--   callback = function(args)
--     local bufnr = args.buf
--     vim.schedule(function()
--       if not vim.api.nvim_buf_is_valid(bufnr) or not is_fugitive_term(bufnr) then
--         return
--       end
--       highlight_range(bufnr, 0, -1)
--       vim.api.nvim_buf_attach(bufnr, false, {
--         on_lines = function(_, buf, _, firstline, _, new_lastline)
--           vim.schedule(function()
--             highlight_range(buf, firstline, new_lastline)
--           end)
--         end,
--       })
--     end)
--   end,
-- })
