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

---@class LibMarkdown
local M = {}

local base_opts = {}
local reading_mode = false

function M.set_reading_mode(enabled)
  reading_mode = enabled
  local render_markdown = require('render-markdown')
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
