-- Integration test (real nvim, headless): `:Diff` opens a new tab holding
-- fugitive's `:Git` summary on the left third and zdiff's review on the right
-- two thirds.
--
-- Run via `make test-integration` (nvim --headless -u NONE -l).
-- Fugitive/zdiff come from the lazy install dir; nothing is auto-sourced under
-- -u NONE, so their plugin files are sourced explicitly.

local cwd = vim.fn.getcwd()
vim.opt.rtp:prepend(cwd)
vim.opt.rtp:append(cwd .. '/after')
package.path = cwd .. '/lua/?.lua;' .. package.path

local lazy = vim.fn.expand('~/.local/share/nvim/lazy')
vim.opt.rtp:append(lazy .. '/vim-fugitive')
vim.opt.rtp:append(lazy .. '/zdiff.nvim')
vim.cmd('runtime plugin/fugitive.vim')
vim.cmd('runtime plugin/zdiff.lua')
-- Under -u NONE, after/plugin files are never sourced.
vim.cmd('luafile after/plugin/diff-split.lua')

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

-- Scratch repo: one commit so every diff base resolves, then unstaged edits
-- plus an untracked file for both views to show.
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
vim.cmd('Diff')

-- New tab, two windows.
assert_eq(#vim.api.nvim_list_tabpages(), 2, 'a second tab page is opened')
local wins = vim.api.nvim_tabpage_list_wins(0)
assert_eq(#wins, 2, 'the new tab holds two windows')

-- Sorted by screen column: fugitive left, zdiff right.
local left_win = wins[1]
local right_win = wins[2]
if vim.fn.win_screenpos(left_win)[2] > vim.fn.win_screenpos(right_win)[2] then
  left_win, right_win = right_win, left_win
end
assert_eq(vim.bo[vim.api.nvim_win_get_buf(left_win)].filetype, 'fugitive', 'left window is the :Git summary')
assert_eq(vim.bo[vim.api.nvim_win_get_buf(right_win)].filetype, 'zdiff', 'right window is the zdiff review')

-- Widths: 1/3 vs 2/3 of the screen, separator column excluded.
local cols = vim.o.columns
local left = vim.api.nvim_win_get_width(left_win)
local right = vim.api.nvim_win_get_width(right_win)
assert_eq(left, math.floor((cols - 1) / 3), 'fugitive gets a third')
assert_eq(left + right, cols - 1, 'zdiff gets the remaining two thirds')

print('OK: :Diff opens Git (1/3) | Zdiff (2/3) in a new tab')
