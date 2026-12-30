-- Integration test (real nvim, headless): the `:Git` override in
-- lua/plugins/fugitive.lua — a bare `:Git` puts fugitive's summary in a
-- vertical split on the left, while every other form (`:Git <args>`,
-- `:Git!`, explicit `<mods>`, `++curwin`) keeps fugitive's own behaviour.
--
-- Run via `make test-integration` (nvim --headless -u NONE -l).
-- Fugitive comes from the lazy install dir; nothing is auto-sourced under
-- -u NONE, so its plugin file is sourced explicitly, and the lazy spec's
-- `config()` (which installs the override) is called by hand.

local cwd = vim.fn.getcwd()
vim.opt.rtp:prepend(cwd)
vim.opt.rtp:append(cwd .. '/after')
package.path = cwd .. '/lua/?.lua;' .. package.path

local lazy = vim.fn.expand('~/.local/share/nvim/lazy')
vim.opt.rtp:append(lazy .. '/vim-fugitive')
vim.cmd('runtime plugin/fugitive.vim')
require('plugins.fugitive')[1].config()

local function assert_eq(got, want, msg)
  if vim.inspect(got) ~= vim.inspect(want) then
    error(string.format('%s: got %s, want %s', msg or 'assert', vim.inspect(got), vim.inspect(want)))
  end
end

local function assert_true(cond, msg)
  if not cond then
    error(msg or 'assert_true failed')
  end
end

-- Scratch repo: one commit, then an unstaged edit and an untracked file so
-- the summary and the diff both have content.
local dir = vim.fn.resolve(vim.fn.tempname())
vim.fn.mkdir(dir, 'p')

local function git(...)
  local r = vim.system({ 'git', '-c', 'user.name=t', '-c', 'user.email=t@t', ... }, { cwd = dir }):wait()
  assert_eq(r.code, 0, 'git ' .. table.concat({ ... }, ' ') .. ' failed: ' .. (r.stderr or ''))
end

git('init', '-q')
vim.fn.writefile({ 'one' }, dir .. '/a.txt')
git('add', '.')
git('commit', '-qm', 'init')
vim.fn.writefile({ 'two' }, dir .. '/a.txt')
vim.fn.writefile({ 'new' }, dir .. '/b.txt')

vim.cmd('cd ' .. vim.fn.fnameescape(dir))

--- Back to a single window on `a.txt`.
local function reset()
  vim.cmd('silent! only!')
  vim.cmd('silent! enew')
  vim.cmd('silent! %bwipeout!')
  vim.cmd('edit a.txt')
end

-- ------------------------------------------------------------------
-- Bare `:Git`: vertical split, leftmost column, full height.
-- ------------------------------------------------------------------
reset()
local base_height = vim.api.nvim_win_get_height(0)
vim.cmd('Git')

assert_eq(vim.bo.filetype, 'fugitive', ':Git lands in the summary buffer')
assert_eq(#vim.api.nvim_tabpage_list_wins(0), 2, ':Git splits the current tab in two')
assert_eq(vim.api.nvim_win_get_position(0), { 0, 0 }, 'the summary sits in the top-left corner')
assert_eq(vim.api.nvim_win_get_height(0), base_height, 'the summary is full height (a vertical split)')
assert_true(vim.api.nvim_win_get_width(0) < vim.o.columns, 'the summary is narrower than the screen')

-- A second bare `:Git` reuses that window rather than splitting again.
local summary_win = vim.api.nvim_get_current_win()
vim.cmd('wincmd p')
vim.cmd('Git')
assert_eq(vim.api.nvim_get_current_win(), summary_win, 'a second :Git jumps to the open summary')
assert_eq(#vim.api.nvim_tabpage_list_wins(0), 2, 'a second :Git opens no further window')

-- ------------------------------------------------------------------
-- `:Git <args>`: untouched, fugitive's horizontal pager split.
-- ------------------------------------------------------------------
reset()
vim.cmd('Git diff')
assert_eq(vim.bo.filetype, 'git', ':Git diff opens a patch buffer')
assert_eq(vim.api.nvim_win_get_width(0), vim.o.columns, ':Git diff stays a horizontal split')
assert_true(vim.api.nvim_buf_line_count(0) > 3, ':Git diff buffer holds the patch')

-- ------------------------------------------------------------------
-- Explicit modifiers win over the injected `leftabove vertical`.
-- ------------------------------------------------------------------
reset()
vim.cmd('botright Git')
assert_eq(vim.api.nvim_win_get_width(0), vim.o.columns, ':botright Git stays horizontal')
assert_true(vim.api.nvim_win_get_position(0)[1] > 0, ':botright Git sits at the bottom')

reset()
vim.cmd('tab Git')
assert_eq(vim.fn.tabpagenr(), 2, ':tab Git opens a new tab (as :Diff relies on)')
assert_eq(#vim.api.nvim_tabpage_list_wins(0), 1, ':tab Git leaves the new tab with one window')
assert_eq(vim.bo.filetype, 'fugitive', ':tab Git shows the summary')
vim.cmd('tabclose')

-- ------------------------------------------------------------------
-- `++curwin` (used by `:Diff` and `:Review`) still edits in place, and
-- `:Git!` still goes to the preview window.
-- ------------------------------------------------------------------
reset()
vim.cmd('rightbelow vsplit')
local target = vim.api.nvim_get_current_win()
vim.cmd('Git ++curwin diff')
assert_eq(vim.api.nvim_get_current_win(), target, '++curwin reuses the current window')
assert_eq(#vim.api.nvim_tabpage_list_wins(0), 2, '++curwin leaves no stray split')

reset()
vim.cmd('Git!')
assert_true(vim.wo.previewwindow, ':Git! still uses the preview window')

-- ------------------------------------------------------------------
-- Command attributes survive the re-definition.
-- ------------------------------------------------------------------
assert_true(#vim.fn.getcompletion('Git sta', 'cmdline') > 0, ':Git completion is still wired up')

print('test_git_vsplit: ok')
vim.cmd('qa!')
