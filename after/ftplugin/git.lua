vim.wo.number = false

-- All window-local setup below is wrapped so it can re-run on `BufWinEnter`,
-- not just once at `FileType`: in `:Review` (a `:Git ++curwin diff` beside a
-- markdown body window), `FileType` alone leaves this window's 'foldlevel'
-- at whatever the markdown window had (folds are per-window, and a plain
-- buffer-in-new-window switch doesn't reset window options to any default).
-- `BufWinEnter` fires once more once the buffer actually settles into this
-- window and is what reliably corrects it there.
local function setup_window()
  -- lib.diff_filepath conceals each `diff --git` header line and stands its bar
  -- in its place (inline virt_text). Window-local-to-buffer and set
  -- unconditionally here, rather than trusting the global default
  -- ('conceallevel' from lua/init/options.lua): both are window options, so a
  -- window that last showed a markdown buffer with reading mode or
  -- `<leader>uc` toggled off would otherwise carry that value into a patch
  -- buffer reusing it. `concealcursor` covers every mode so the bar never
  -- reveals the raw header merely because the cursor (or a `,`/`.` jump) lands
  -- on its line.
  vim.wo[0][0].conceallevel = 2
  vim.wo[0][0].concealcursor = 'nvic'

  -- Folded blocks keep the filepath bar's background instead of flipping to
  -- `Folded`: lib.fold_hl stamps each closed fold with the window's fold surface,
  -- and 'winhighlight' is what picks that surface per window (DiffFolded, see
  -- after/plugin/diff-colors.lua). Kept per buffer-in-window (`vim.wo[0][0]`) and
  -- appended so nothing else already in 'winhighlight' is lost.
  local wh = vim.wo[0][0].winhighlight
  if not wh:find('Folded:', 1, true) then
    vim.wo[0][0].winhighlight = wh == '' and 'Folded:DiffFolded' or (wh .. ',Folded:DiffFolded')
  end

  -- Treesitter folds (the `diff` grammar's folds.scm captures `block`, `hunks`,
  -- `hunk`) drive `zc`/`za` here and the DiffTree's `za` mirror. Set per
  -- buffer-in-window: the global default is `indent`, and the treesitter plugin
  -- only stamps expr folding on whatever window is current when it configures
  -- itself, so a patch window that came later can be left without it.
  --
  -- Force `foldlevel` 99 ourselves instead of inheriting it: splits (e.g.
  -- `:Review`'s body window, or a python/go/markdown window) copy the local
  -- window options, and a lower foldlevel closes the nested `hunks`/`hunk`
  -- folds so reopening a `block` reveals only closed hunks. With every fold
  -- open here, each `block` is closed explicitly below while its hunks stay
  -- open. Same for `foldenable`, in case it was off in the window we split from.
  vim.wo[0][0].foldmethod = 'expr'
  vim.wo[0][0].foldexpr = 'v:lua.vim.treesitter.foldexpr()'
  vim.wo[0][0].foldlevel = 99
  vim.wo[0][0].foldenable = true
end

setup_window()

--- Fugitive patch buffers (`filetype=git`): `:Git diff` / show / log -p.
--- Navigation via the `diff` treesitter grammar (aliased onto `git` in
--- after/plugin/autocmds.lua):
---   `[[` / `]]`  previous / next hunk   (`@@` section)
---   `,` / `.`  previous / next file   (`diff --git` block)
---
--- These are buffer-local: the patch buffer is `buftype=nowrite`, so the
--- normal-mode `.` (repeat) has nothing to repeat, and `,` (reverse `f`/`t`)
--- is re-used here for block navigation.

local function nav(kind, dir)
  return function()
    lib.Diff.goto_node(kind, dir)
    vim.cmd.norm('zt')
  end
end

vim.keymap.set('n', ']', nav('hunk', 1), { buffer = 0, desc = 'diff: next hunk' })
vim.keymap.set('n', '[', nav('hunk', -1), { buffer = 0, desc = 'diff: previous hunk' })
vim.keymap.set('n', '.', nav('block', 1), { buffer = 0, desc = 'diff: next file' })
vim.keymap.set('n', ',', nav('block', -1), { buffer = 0, desc = 'diff: previous file' })

-- `<Tab>` toggles the whole file's changes open/closed (its `block` fold)
-- from anywhere inside its section, not only its header line -- `za` there
-- would act on the narrower hunk fold the cursor happens to be nested in.
vim.keymap.set('n', '<Tab>', function()
  lib.Diff.toggle_cursor_block_fold()
end, { buffer = 0, desc = 'diff: toggle file changes open/closed' })

-- `ga` stages the file section (`block`) the cursor sits in, running the same
-- flow as the global `ga` (after/plugin/git.lua) on that path: `Git add -p`
-- for unstaged changes, plain `git add` for an untracked file. The patch text
-- names the file, so no buffer for it has to exist.
vim.keymap.set('n', 'ga', function()
  local path = lib.Diff.cursor_block_path(0)
  if not path then
    Snacks.notify.warn('no file section under the cursor', { title = 'Git', icon = '', style = 'fancy' })
    return
  end
  lib.git.add(path)
end, { buffer = 0, desc = 'git: git add -p file under cursor' })

-- `<space>` is the row action on the section under the cursor, the same one
-- the tree binds (lib.Diff.src_row_action): in a no-arg `:Diff` (the
-- *unstaged* working tree) it git-adds that file, everywhere else -- a
-- `:Review`, a `<rev>` diff, `--cached` -- it toggles the file's viewed mark,
-- GitHub's review checkbox, which folds the file shut once it is ticked.
-- Only staging needs the sidebar open; the mark does not.
--
-- Buffer-local, so it shadows `<leader>` only inside patch buffers -- the
-- same trade the tree makes, for the same review flow.
vim.keymap.set('n', '<space>', function()
  lib.Diff.src_row_action(0)
end, { buffer = 0, desc = 'diff: toggle viewed (or stage the section, in an unstaged diff)' })

-- `gf` opens the file of the section under the cursor at the line the patch
-- points at: a hunk body line maps through the `@@` header onto the new side,
-- anywhere else in a section lands on line 1 (lib.Diff.file_location). It goes
-- to the tab's other window when the patch is a split beside code (`:Git show`
-- / `:Git diff`), else to the **first tab** (the working tab, marked with the
-- code icon in the tabline) — `:Diff`'s own tab opens no code inside itself,
-- which is why `git` is no longer in `config.filetypes.gf_open_in_top_split`.
-- Native `gf` is useless here — `<cfile>` on a `+++ b/x` line reads `b/x`.
vim.keymap.set('n', 'gf', function()
  lib.Diff.open_cursor_file()
end, { buffer = 0, desc = 'diff: open the file under the cursor beside the patch or in the first tab' })

-- Left-side tree of the file sections (lib.Diff.open_tree). `s` is the
-- quick toggle — buffer-local, so it shadows flash.nvim's jump only inside
-- patch buffers (`S`, `f`/`t` are untouched), and normal-mode `s` has nothing
-- to substitute in a `buftype=nowrite` buffer anyway. The tree buffer binds
-- the same key to close, so one key toggles the sidebar from either side.
vim.keymap.set('n', 'glt', function()
  lib.Diff.open_tree()
end, { buffer = 0, desc = 'diff: toggle file tree' })
vim.keymap.set('n', 's', function()
  lib.Diff.open_tree()
end, { buffer = 0, desc = 'diff: toggle file tree' })

-- Inline filepath bars for `diff --git` header lines (lib.diff_filepath),
-- closing each file's `block` fold to its one-line bar the first time it
-- appears (a `git diff --stat`-ish overview; `<Tab>`/`za` reopens one, `zR`
-- all of them), and the real-language syntax overlay for hunk bodies
-- (lib.diff_syntax). All three need the same re-scan: Fugitive creates the
-- buffer and sets filetype=git BEFORE its job streams the diff into it, so a
-- once-only pass at FileType time would be a no-op -- attach on_lines and
-- replan per event-loop tick (same pattern the old word-diff emphasis used).
-- The filepath bar's extmark namespace is `nvim.diff_filepath`, so
-- nvim-treesitter-context mirrors the bar into its sticky context window.
--
-- `foldlevel` alone can't express this: it closes/opens by absolute nesting
-- depth, so there is no setting of it that closes `block` (the outermost
-- fold) while leaving `hunks`/`hunk` (nested inside) open -- hence closing
-- each `block` explicitly instead. `closed_blocks` makes that a one-time
-- action per block (keyed by its header line, stable for the buffer's life):
-- without it, every replan while the diff streams in would re-close a block
-- the cursor had already reopened to read. A block is only marked done once
-- `:foldclose` actually succeeds -- the very first replan can race the
-- treesitter fold cache (no fold exists yet at that row, `:foldclose` raises
-- E490), and marking it done regardless would leave that block open forever.
if not vim.b.diff_filepath_setup then
  vim.b.diff_filepath_setup = true
  local bufnr = vim.api.nvim_get_current_buf()
  -- Captured now (synchronously, at `FileType` time) rather than trusting
  -- the ambient current window inside `replan`'s deferred callback below:
  -- by the time it runs, focus may genuinely have moved on (the user
  -- switched windows), but it can also merely *look* unchanged while
  -- actually having round-tripped through something else's blocking wait
  -- in between (nvim-orgmode's lazy init did exactly this to a markdown
  -- window maintaining its own folds the same way -- see
  -- after/ftplugin/markdown.lua). `vim.fn.foldlevel`/`:foldclose` silently
  -- operate on whatever window happens to be current, so pin it instead.
  local win = vim.api.nvim_get_current_win()
  local closed_blocks = {}

  -- `force`: re-attempt every known block regardless of `closed_blocks`,
  -- for `BufWinEnter` below -- a window swap resets fold state (folds are
  -- per-window), so a block already marked closed in the old window still
  -- needs re-closing in the new one.
  --
  -- Returns whether every known block is now closed: `foldlevel()` only
  -- reads a row's fold level once Neovim's own redraw cycle has caught up
  -- to it (lazy, for 'foldmethod=expr'), so a row deep in a diff this size,
  -- well past one screenful, can still read 0 (uncomputed) the first few
  -- times this runs -- the caller retries until it doesn't.
  local function close_blocks(force)
    local ok, blocks = pcall(lib.Diff.parse_blocks, bufnr)
    if not ok or not vim.api.nvim_win_is_valid(win) then
      return true
    end
    local all_closed = true
    vim.api.nvim_win_call(win, function()
      for _, block in ipairs(blocks) do
        local lnum = block.row + 1
        if force or not closed_blocks[lnum] then
          if vim.fn.foldlevel(lnum) > 0 then
            closed_blocks[lnum] = pcall(vim.cmd, lnum .. 'foldclose')
          end
          if not closed_blocks[lnum] then
            all_closed = false
          end
        end
      end
    end)
    return all_closed
  end

  local pending = false
  -- `retries`: bounds the catch-up loop below, in case some row never gets
  -- a fold at all (a binary/rename block, or folds genuinely off) -- that
  -- would otherwise retry forever.
  local function replan(retries)
    if pending then
      return
    end
    pending = true
    vim.defer_fn(function()
      pending = false
      if not vim.api.nvim_buf_is_valid(bufnr) then
        return
      end
      lib.diff_filepath.render(bufnr)
      lib.diff_syntax.render(bufnr)
      if not close_blocks(false) and (retries or 0) < 20 then
        replan((retries or 0) + 1)
      end
    end, 100)
  end

  replan()
  vim.api.nvim_buf_attach(bufnr, false, { on_lines = replan })

  -- Defensive: if this buffer ever ends up displayed in a *different*
  -- window (folds are per-window, so a plain buffer-in-new-window switch
  -- starts foldless there), re-pin `win` to it and redo both the window
  -- options and the known block closes.
  vim.api.nvim_create_autocmd('BufWinEnter', {
    buffer = bufnr,
    callback = function()
      win = vim.api.nvim_get_current_win()
      setup_window()
      local function retry_close(retries)
        vim.defer_fn(function()
          if not close_blocks(true) and retries < 20 then
            retry_close(retries + 1)
          end
        end, 100)
      end
      retry_close(0)
    end,
  })
end
