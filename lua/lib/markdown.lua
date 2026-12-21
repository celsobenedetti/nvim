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
--- marks instead (whole-line virtual text standing in for the source line),
--- and `core/ui.lua`'s `Updater:hide` hides those unconditionally on the
--- cursor row — "virtual row, no editable screen cells, must hide" — with no
--- regard for `anti_conceal.enabled`. That's right for editing (you need the
--- real line back to type on it) but wrong for reading mode, which has
--- nothing to edit. `patch_replace_hide` wraps `Updater:hide` once to skip
--- that branch while reading mode is on, so wrapped tables stay rendered
--- under the cursor like everything else — keeping `pipe_table.wrap` on
--- (so wide tables still wrap neatly per-cell instead of overflowing the
--- window) at the cost of a soft dependency on this internal.

---@class LibMarkdown
local M = {}

local base_opts = {}
local reading_mode = false

local function patch_replace_hide()
  local updater = require('render-markdown.core.ui').updater
  local hide = updater.hide
  updater.hide = function(self, extmark, range)
    if reading_mode and extmark:get().replace then
      return false
    end
    return hide(self, extmark, range)
  end
end

local patched = false

-- render-markdown never prunes wiped buffers from `manager.buffers`, so
-- `enable()` loops over dead ids after `setup()` resets the config cache and
-- throws "Invalid buffer id" building their config. Drop them first.
local function prune_invalid_buffers()
  local manager = require('render-markdown.core.manager')
  manager.buffers = vim.tbl_filter(vim.api.nvim_buf_is_valid, manager.buffers)
end

function M.set_reading_mode(enabled)
  reading_mode = enabled
  if not patched then
    patch_replace_hide()
    patched = true
  end
  local render_markdown = require('render-markdown')
  prune_invalid_buffers()
  render_markdown.setup(vim.tbl_deep_extend('force', base_opts, {
    anti_conceal = { enabled = not reading_mode },
  }))
  render_markdown.enable()
end

function M.toggle_reading_mode()
  M.set_reading_mode(not reading_mode)
  vim.notify('markdown reading mode: ' .. (reading_mode and 'on' or 'off'))
end

return M
