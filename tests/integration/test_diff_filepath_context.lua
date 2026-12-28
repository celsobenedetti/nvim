-- Integration test (real nvim, headless): nvim-treesitter-context's
-- render.copy_extmarks mirrors the `nvim.diff_filepath` bar's virt_text and
-- hl_group into its floating context window, but drops the `conceal` detail
-- (it only forwards fields it can reliably update later). Without a fix the
-- context window shows the bar *and* the raw `diff --git a/path b/path` text
-- glued together on one line. lib.diff_filepath.patch_context() wraps
-- render.open to re-stamp the mirrored mark with `conceal` added back.
--
-- Run via `make test-integration` (nvim --headless -u NONE -l).

local cwd = vim.fn.getcwd()
vim.opt.rtp:prepend(cwd)
vim.opt.rtp:prepend(vim.fn.expand('~/.local/share/nvim/lazy/nvim-treesitter-context'))
package.path = cwd .. '/lua/?.lua;' .. package.path

local function assert_eq(got, want, msg)
  if vim.inspect(got) ~= vim.inspect(want) then
    error(string.format('%s: got %s, want %s', msg or 'assert', vim.inspect(got), vim.inspect(want)))
  end
end

vim.treesitter.language.register('diff', 'git')

local lines = {
  'diff --git a/foo.txt b/foo.txt',
  'index 1111111..2222222 100644',
  '--- a/foo.txt',
  '+++ b/foo.txt',
  '@@ -1,2 +1,2 @@',
  '-old line',
  '+new line',
  ' context',
}
local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
vim.bo[buf].filetype = 'git'

local parsed = false
for _ = 1, 100 do
  local ok = pcall(function()
    return vim.treesitter.get_parser(buf):parse()[1]
  end)
  if ok then
    parsed = true
    break
  end
  vim.wait(50)
end
assert(parsed, 'diff parser parsed buffer')

require('lib.diff_filepath').render(buf)
require('lib.diff_filepath').patch_context()

local winid = vim.api.nvim_open_win(buf, true, {
  relative = 'editor',
  row = 0,
  col = 0,
  width = 80,
  height = 10,
})

local Render = require('treesitter-context.render')
-- Mimic what treesitter-context.context.get(winid) would return for a
-- cursor sitting below the header: one context range covering row 0 only.
Render.open(winid, { { 0, 0, 1, 0 } }, { lines[1] }, true)

local ns = vim.api.nvim_create_namespace('nvim.diff_filepath')
local ctx_win
for _, w in ipairs(vim.api.nvim_list_wins()) do
  if vim.w[w].treesitter_context and vim.api.nvim_win_get_config(w).win == winid then
    ctx_win = w
  end
end
assert(ctx_win, 'treesitter-context opened a context window')

local ctx_buf = vim.api.nvim_win_get_buf(ctx_win)
local marks = vim.api.nvim_buf_get_extmarks(ctx_buf, ns, 0, -1, { details = true })
assert_eq(#marks, 1, 'one mirrored diff_filepath mark in the context buffer')
assert_eq(marks[1][4].conceal, '', 'mirrored mark keeps conceal so the raw header text stays hidden')

print('OK: lib.diff_filepath.patch_context restores conceal in the context window')
vim.cmd('qa!')
