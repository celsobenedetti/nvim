--- render-markdown.nvim config shared across markdown buffers.
---
--- "Reading mode": keep markup hidden on the cursor line too.
---
--- Two layers re-show markup under the cursor and `anti_conceal` drives both:
--- the plugin skips its own decorations (bullets, heading icons) on the cursor
--- line, and while anti conceal is on its `win_options` preset pins
--- `concealcursor` to `''` (`lib/presets.lua`), which is what reveals the
--- `**` / backtick markers there. Disabling anti conceal flips `concealcursor`
--- to `'nvic'`, so nothing unfolds under the cursor.
---
--- The plugin exposes no public toggle for the flag, so rebuild the config:
--- `setup()` merges it into the user opts (global, applies to every attached
--- buffer) and `enable()` re-renders every attached buffer with the new
--- window options.
---
--- `anti_conceal` only covers decorations added as extra marks over the
--- source text. Wide tables that need to wrap render their rows as `replace`
--- marks instead (whole-line virtual text standing in for the source line,
--- backed by native `conceal_lines`), and `core/ui.lua`'s `Updater:hide`
--- hides those unconditionally on the cursor row — "virtual row, no editable
--- screen cells, must hide" — with no regard for `anti_conceal.enabled`.
--- Disabling `pipe_table.wrap` sidesteps this entirely: wide tables then
--- render through the same overlay marks as everything else, so they stay
--- rendered under the cursor in reading mode. Trade-off: an overflowing row
--- soft-wraps at arbitrary columns (`wrap` is on globally for markdown,
--- `after/ftplugin/markdown.lua`) instead of neatly per-cell.

---@class LibMarkdown
local M = {}

local base_opts = {}
local reading_mode = false

function M.set_reading_mode(enabled)
  reading_mode = enabled
  local render_markdown = require('render-markdown')
  render_markdown.setup(vim.tbl_deep_extend('force', base_opts, {
    anti_conceal = { enabled = not reading_mode },
    pipe_table = { wrap = not reading_mode },
  }))
  render_markdown.enable()
end

function M.toggle_reading_mode()
  M.set_reading_mode(not reading_mode)
  vim.notify('markdown reading mode: ' .. (reading_mode and 'on' or 'off'))
end

return M
