-- Integration test (real nvim, headless): `:Diff` opens a new tab holding
-- fugitive's `:Git` summary on the left third and the full `:Git diff` patch
-- on the right two thirds — and, given revisions, their patch alone.
--
-- Run via `make test-integration` (nvim --headless -u NONE -l).
-- Fugitive comes from the lazy install dir; nothing is auto-sourced under
-- -u NONE, so its plugin file is sourced explicitly.

local cwd = vim.fn.getcwd()
vim.opt.rtp:prepend(cwd)
vim.opt.rtp:append(cwd .. '/after')
package.path = cwd .. '/lua/?.lua;' .. package.path

local lazy = vim.fn.expand('~/.local/share/nvim/lazy')
vim.opt.rtp:append(lazy .. '/vim-fugitive')
vim.cmd('runtime plugin/fugitive.vim')
-- The icon the tab name is built from (`:Diff <rev>` names its own tab, see
-- lib.tab.name_from_command); -u NONE sources no config to provide it.
_G.config = { icons = { git = { git = '' } } }
-- Under -u NONE, after/plugin files are never sourced.
vim.cmd('luafile after/plugin/Diff.lua')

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

-- Sorted by screen column: fugitive summary left, diff patch right.
local left_win = wins[1]
local right_win = wins[2]
if vim.fn.win_screenpos(left_win)[2] > vim.fn.win_screenpos(right_win)[2] then
  left_win, right_win = right_win, left_win
end
assert_eq(vim.bo[vim.api.nvim_win_get_buf(left_win)].filetype, 'fugitive', 'left window is the :Git summary')
assert_eq(vim.bo[vim.api.nvim_win_get_buf(right_win)].filetype, 'git', 'right window is the diff patch')

-- Widths: 1/3 vs 2/3 of the screen, separator column excluded.
local cols = vim.o.columns
local left = vim.api.nvim_win_get_width(left_win)
local right = vim.api.nvim_win_get_width(right_win)
assert_eq(left, math.floor((cols - 1) / 3), 'fugitive gets a third')
assert_eq(left + right, cols - 1, 'diff patch gets the remaining two thirds')

-- ------------------------------------------------------------------
-- `:Diff <rev>` / `:Diff <rev1> <rev2>`: the patch for those revisions, in a
-- tab of its own. No summary pane — there is no working tree state for one
-- to describe — so the tab is a single window.
-- ------------------------------------------------------------------
git('add', '.')
git('commit', '-qm', 'second')
git('checkout', '-qb', 'side')
vim.fn.writefile({ 'on the side' }, dir .. '/a.txt')
git('commit', '-qam', 'third')
git('checkout', '-q', '-')

---The fugitive job args behind the current window's buffer — what the command
---actually asked git for.
local function args_of_current()
  local buf = vim.api.nvim_get_current_buf()
  local result = vim.fn['fugitive#Result'](buf)
  if result.job ~= nil then
    vim.fn['fugitive#Wait'](result, 5000)
  end
  return result.args
end

for _, case in ipairs({
  { cmd = 'Diff side...HEAD', want = { 'diff', 'side...HEAD' } },
  { cmd = 'Diff side HEAD', want = { 'diff', 'side', 'HEAD' } },
  { cmd = 'Diff side', want = { 'diff', 'side' } },
}) do
  vim.cmd('tabonly!')
  vim.cmd(case.cmd)
  assert_eq(#vim.api.nvim_list_tabpages(), 2, case.cmd .. ' opens its own tab')
  assert_eq(#vim.api.nvim_tabpage_list_wins(0), 1, case.cmd .. ' is one window, not the split')
  assert_eq(vim.bo[vim.api.nvim_get_current_buf()].filetype, 'git', case.cmd .. ' shows a patch buffer')
  assert_eq(args_of_current(), case.want, case.cmd .. ' passes its revisions to `Git diff`')
end

-- The revision patch is of the commits, not of the unstaged worktree the
-- no-arg form shows.
vim.cmd('tabonly!')
vim.cmd('Diff side HEAD')
local patch = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
assert_true(patch:find('on the side') ~= nil, 'the revision patch holds the committed change')

-- Completion is fugitive's, against the `:Git diff …` line the command runs
-- (asked for `Diff si`, fugitive would otherwise answer with git
-- *subcommands*).
local completions = vim.fn.getcompletion('Diff si', 'cmdline')
assert_true(vim.tbl_contains(completions, 'side'), 'a branch completes: ' .. vim.inspect(completions))

print('OK: :Diff opens Git summary (1/3) | Git diff patch (2/3), and <rev> patches alone')
