--- @class LibDiffFilepath
--- Render each `diff --git` header line in fugitive patch buffers as a
--- winbar-like filepath bar: filetype icon + path + `+N -M` summary. The
--- buffer text is never touched — the header line is `conceal`ed (buffer-local
--- 'conceallevel'/'concealcursor', set in after/ftplugin/git.lua) and the bar
--- is an inline virt_text standing in its place. An earlier version overlaid
--- the bar on top of the raw text instead: 'overlay' virt_text only paints
--- over as many cells as the bar's own width, so any raw header text past
--- that point (the header line is always longer than the bar) showed through
--- unstyled, fold open or closed alike. `conceal` has no such limit.
---
--- The namespace is named `nvim.*` deliberately: nvim-treesitter-context's
--- render.copy_extmarks only mirrors extmarks from namespaces whose name starts
--- with `nvim.` into its floating context window, so the same bar shows up in
--- the sticky context line above the buffer for free. That mirroring drops
--- the `conceal` detail though, so M.patch_context (called from the plugin's
--- lazy.nvim spec) re-adds it after every context render.
local M = {}

local Diff = require('lib.Diff')
local ns = vim.api.nvim_create_namespace('nvim.diff_filepath')

--- Build the `[text, hl]` virt_text chunks for one block header. When
--- `hovered`, use the Hover palette variants (same text, see M.set_hover);
--- the icon stacks the base range group beneath it for a shared background.
--- Every bar leads with a **review checkbox**: ticked for a file flagged
--- viewed (`<space>`, lib.Diff.toggle_viewed), empty otherwise. GitHub's
--- per-file "Viewed", and the only thing on the line saying the file can be
--- marked at all -- which is why the box is drawn in both states rather than
--- appearing out of nothing when ticked. Both glyphs are one cell wide, so
--- ticking a file shifts nothing after it. It is a chunk of the bar rather
--- than a mark layered over it, because no later extmark can restyle this
--- one's virt_text.
---@param block table from lib.Diff.parse_blocks
---@param bufnr integer the patch buffer, for the viewed flag
---@param hovered boolean
---@return table[] chunks
local function chunks_for(block, bufnr, hovered)
  local base = hovered and 'DiffFileBarHover' or 'DiffFileBar'
  local chunks = {}
  local viewed = Diff.file_viewed(bufnr, block.path)
  chunks[#chunks + 1] = {
    (viewed and Diff.viewed_icon or Diff.unviewed_icon) .. ' ',
    base .. (viewed and 'Viewed' or 'Unviewed'),
  }
  -- A **deleted** file wears the diff-removed icon instead of a filetype
  -- glyph: there is no file left for the type to describe, and the bar is the
  -- only place the deletion shows -- a `-N` with no `+N` reads like any other
  -- one-sided change. A mini.icons glyph takes its colour from the filetype;
  -- this one is red, because that is the whole point of it.
  if block.deleted then
    chunks[#chunks + 1] = { Diff.deleted_icon .. ' ', base .. 'Deleted' }
  elseif block.icon ~= '' then
    local hl = block.icon_hl and { base, block.icon_hl } or base .. 'Path'
    chunks[#chunks + 1] = { block.icon .. ' ', hl }
  end
  chunks[#chunks + 1] = { block.path, base .. 'Path' }
  -- The ` +N -M` change counts, split into their add/remove sides so each
  -- wears its own colour (DiffFileBarAdd / DiffFileBarDel). They keep those
  -- colours on the hover palette too: hovering swaps the path/text
  -- palette, the counts stay what they mean. summary_text() already leads with
  -- a space (` +5 -2`), reproduced by the chunks verbatim.
  if block.summary ~= '' then
    -- Two independent matches (Lua patterns have no non-capturing groups, and
    -- `(...)?` after a capture misbehaves): `+N`, then a trailing `-M`.
    local adds = block.summary:match('^%s*%+(%d+)')
    local dels = block.summary:match('%-%d+$')
    if adds then
      chunks[#chunks + 1] = { ' +' .. adds, 'DiffFileBarAdd' }
      if dels then
        chunks[#chunks + 1] = { ' ' .. dels, 'DiffFileBarDel' }
      end
    else
      chunks[#chunks + 1] = { block.summary, 'DiffFileBarDel' } -- ` -M` only
    end
  end
  return chunks
end

--- DiffTree-hovered block header row per buffer: `bufnr -> row | nil`. Set by
--- M.set_hover, read by M.render so streaming replans keep the hover styling.
local hover_rows = {}

--- Clear and re-set the header bars for a buffer.
---@param bufnr integer
M.render = function(bufnr)
  -- Normalized: hover state is keyed by real buffer number too.
  bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
  if not vim.api.nvim_buf_is_valid(bufnr) or vim.bo[bufnr].filetype ~= 'git' then
    hover_rows[bufnr] = nil
    return
  end

  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  for b in pairs(hover_rows) do
    if not vim.api.nvim_buf_is_valid(b) then
      hover_rows[b] = nil
    end
  end

  local ok, blocks = pcall(Diff.parse_blocks, bufnr)
  if not ok then
    return
  end

  for _, block in ipairs(blocks) do
    if block.path ~= '' then
      local hovered = block.row == hover_rows[bufnr]
      local header = vim.api.nvim_buf_get_lines(bufnr, block.row, block.row + 1, false)[1] or ''
      vim.api.nvim_buf_set_extmark(bufnr, ns, block.row, 0, {
        -- `conceal` hides exactly the header text (byte length of the line),
        -- however long it is, unlike an 'overlay' virt_text that only paints
        -- over its own width. `hl_eol` washes the rest of the screen line past
        -- it. Hovered blocks swap in the Hover palette for both.
        end_col = #header,
        conceal = '',
        hl_group = hovered and 'DiffFileBarHover' or 'DiffFileBar',
        hl_eol = true,
        virt_text = chunks_for(block, bufnr, hovered),
        virt_text_pos = 'inline',
        -- Default priority (4096) already draws above treesitter's 100.
      })
    end
  end
end

--- Mark `row` (a `diff --git` header row, 0-based) as the DiffTree-hovered
--- file and re-render its bar on the Hover palette; nil clears. Called from
--- lib.Diff's tree focus_row: hovering a tree file row must light up the bar
--- itself, and no second extmark can restyle this namespace's baked-in
--- virt_text highlights — so the hovered block's mark is re-emitted with
--- Hover-group chunks instead of layering a highlight over the raw (already
--- invisible) text. render() honors the stored row too, so streaming replans
--- keep the styling.
---@param bufnr integer
---@param row? integer
M.set_hover = function(bufnr, row)
  bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
  if not vim.api.nvim_buf_is_valid(bufnr) or hover_rows[bufnr] == row then
    return
  end
  hover_rows[bufnr] = row
  M.render(bufnr)
end

--- Currently hovered block header row for a buffer, or nil.
---@param bufnr integer
---@return integer?
M.hover = function(bufnr)
  return hover_rows[bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr]
end

--- Mirroring the bar's extmark into the context window (see module doc) only
--- gets the bar halfway there: `render.copy_extmarks` copies virt_text and
--- hl_group but drops `conceal`, since it only forwards fields it can
--- reliably update later (nvim-treesitter-context/lua/treesitter-context/
--- render.lua). Without it the context window shows the bar *and* the raw
--- `diff --git a/path b/path` text it was supposed to hide, glued together on
--- one line. Patches `render.open` to re-stamp this namespace's mirrored
--- marks with `conceal` added back, right after every render. Idempotent and
--- safe to call before the plugin is loaded (requires it, which is what
--- loads it).
M.patch_context = function()
  local ok, render = pcall(require, 'treesitter-context.render')
  if not ok or render.diff_filepath_patched then
    return
  end
  render.diff_filepath_patched = true

  local original_open = render.open
  render.open = function(winid, ctx_ranges, ctx_lines, force_hl_update)
    original_open(winid, ctx_ranges, ctx_lines, force_hl_update)

    for _, win in ipairs(vim.api.nvim_list_wins()) do
      if vim.w[win].treesitter_context and vim.api.nvim_win_get_config(win).win == winid then
        local ctx_buf = vim.api.nvim_win_get_buf(win)
        local marks = vim.api.nvim_buf_get_extmarks(ctx_buf, ns, 0, -1, { details = true })
        for _, mark in ipairs(marks) do
          local id, row, col, details = mark[1], mark[2], mark[3], mark[4]
          details.ns_id = nil -- not a valid nvim_buf_set_extmark field; get_extmarks adds it, set_extmark rejects it
          details.conceal = ''
          details.id = id
          pcall(vim.api.nvim_buf_set_extmark, ctx_buf, ns, row, col, details)
        end
      end
    end
  end
end

return M
