-- Integration test (real nvim, headless): a fugitive-style `filetype=git`
-- patch window (after/ftplugin/git.lua) starts with every file (`block`) fold
-- closed and its `hunks`/`hunk` folds open -- even when the window inherited a
-- lower 'foldlevel'/foldenable=false from the window it was split from (as
-- `:Review` does from its markdown body window). Toggling a file fold open
-- must reveal its hunks already open.
--
-- Run via `make test-integration` (nvim --headless -u NONE -l).

local cwd = vim.fn.getcwd()
vim.opt.rtp:prepend(cwd)
vim.opt.rtp:append(cwd .. '/after')
package.path = cwd .. '/lua/?.lua;' .. package.path

local function assert_eq(got, want, msg)
  if vim.inspect(got) ~= vim.inspect(want) then
    error(string.format('%s: got %s, want %s', msg or 'assert', vim.inspect(got), vim.inspect(want)))
  end
end

vim.treesitter.language.register('diff', 'git')
_G.lib = require('lib')
vim.cmd('filetype plugin on')

-- Simulate a window that inherited folds from e.g. markdown (foldlevel=2) or
-- a split from a folds-off window.
vim.wo.foldmethod = 'expr'
vim.wo.foldexpr = 'v:lua.vim.treesitter.foldexpr()'
vim.wo.foldlevel = 2
vim.wo.foldenable = false

-- Fugitive sets filetype=git before its job streams the patch in, so start
-- empty and fill after the ftplugin is in place; the line changes then drive
-- the parser/fold cache and the ftplugin's replan.
local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_win_set_buf(0, buf)
vim.bo[buf].filetype = 'git'
vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
  'diff --git a/a.txt b/a.txt', -- 1  block 1
  'index 1111111..2222222 100644', -- 2
  '--- a/a.txt', -- 3
  '+++ b/a.txt', -- 4
  '@@ -1,2 +1,2 @@', -- 5  hunk 1a
  '-old line', -- 6
  '+new line', -- 7
  ' context', -- 8
  '@@ -5,1 +5,1 @@', -- 9  hunk 1b
  '-x', -- 10
  '+y', -- 11
  'diff --git a/b.txt b/b.txt', -- 12 block 2
  'index 3333333..4444444 100644', -- 13
  '--- a/b.txt', -- 14
  '+++ b/b.txt', -- 15
  '@@ -1 +1 @@', -- 16 hunk 2
  '-a', -- 17
  '+b', -- 18
})

local function closed(lnum)
  return vim.fn.foldclosed(lnum)
end

local ready = false
for _ = 1, 100 do
  if closed(1) ~= -1 and closed(12) ~= -1 then
    ready = true
    break
  end
  vim.wait(50)
end
assert(ready, 'both file blocks closed')

assert_eq(vim.wo.foldmethod, 'expr', 'expr foldmethod set')
assert_eq(vim.wo.foldexpr, 'v:lua.vim.treesitter.foldexpr()', 'treesitter foldexpr set')
assert_eq(vim.wo.foldlevel, 99, 'foldlevel forced to 99, not inherited')
assert_eq(vim.wo.foldenable, true, 'foldenable forced on')
assert_eq({ closed(1), closed(12) }, { 1, 12 }, 'file folds start closed')

local function feed(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'x', false)
  vim.wait(50)
end

vim.api.nvim_win_set_cursor(0, { 7, 0 })
feed('<Tab>')
assert_eq(closed(1), -1, 'toggling file fold opens it')
assert_eq({ closed(5), closed(9) }, { -1, -1 }, 'and its hunk folds are open, not closed')
feed('<Tab>')
assert_eq(closed(1), 1, 'toggling it closed again folds the file')
feed('<Tab>')
assert_eq(closed(1), -1, 'reopening it works again')
assert_eq({ closed(5), closed(9) }, { -1, -1 }, 'still with hunk folds open')

print('OK: git patch folds (files closed, hunks open)')
vim.cmd('qa!')
