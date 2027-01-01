-- Integration test (real nvim, headless): `:DiffView`/`:DiffQf` tabs refresh
-- on worktree changes, mirroring fugitive's own status-buffer reload
-- (`augroup fugitive_status`, autoload/fugitive.vim) — not a filesystem
-- watcher: `FocusGained` while a Diff tab's window is current, and `TabEnter`
-- when switching into it, both re-run the same `Git diff`/`Git show` and
-- replace the tab's content (lib.Diff.refresh, registered by
-- after/plugin/DiffView.lua). `User FugitiveChanged` fires only for fugitive's own
-- git-mutating `:Git` commands, never for an external change or a plain
-- refocus, so it isn't the hook used here (see after/plugin/DiffView.lua).
--
-- Run via `make test-integration` (nvim --headless -u NONE -l).

local cwd = vim.fn.getcwd()
local fugitive_dir = vim.fn.expand('~/.local/share/nvim/lazy/vim-fugitive')
if vim.fn.isdirectory(fugitive_dir) == 0 then
  print('SKIP: vim-fugitive not installed')
  os.exit(0)
end

vim.opt.rtp:prepend(cwd)
vim.opt.rtp:append(cwd .. '/after')
vim.opt.rtp:prepend(fugitive_dir)
vim.cmd('runtime! plugin/fugitive.vim')
package.path = cwd .. '/lua/?.lua;' .. package.path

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

vim.treesitter.language.register('diff', 'git')
_G.config = { icons = { git = { git = '' } } }
_G.lib = require('lib')
local Diff = require('lib.Diff')

-- Registers the FocusGained/TabEnter autocmds under test (and the user
-- commands, unused here — tests call lib.Diff directly, same as the other
-- `:Diff*` integration tests).
vim.cmd('luafile ' .. cwd .. '/after/plugin/DiffView.lua')

-- ------------------------------------------------------------------
-- A throwaway repo: one tracked file, one unstaged change.
-- ------------------------------------------------------------------
local repo = vim.fn.tempname()
vim.fn.mkdir(repo, 'p')

local function git_run(...)
  local result = vim.system({ ... }, { cwd = repo }):wait()
  assert(result.code == 0, table.concat({ ... }, ' ') .. ' failed: ' .. tostring(result.stderr))
  return result.stdout or ''
end

local function write(rel, text)
  local f = assert(io.open(repo .. '/' .. rel, 'w'))
  f:write(text)
  f:close()
end

write('tracked.txt', 'one\ntwo\n')
write('other.txt', 'a\nb\n')
git_run('git', 'init', '-q')
git_run('git', 'config', 'user.email', 'test@example.com')
git_run('git', 'config', 'user.name', 'test')
git_run('git', 'add', '-A')
git_run('git', 'commit', '-qm', 'init')

write('tracked.txt', 'one\nTWO\n')
vim.cmd.cd(repo)

local function paths(buf)
  local out = {}
  for _, b in ipairs(Diff.parse_blocks(buf)) do
    out[#out + 1] = b.path
  end
  return out
end

-- ------------------------------------------------------------------
-- Open :DiffView, then edit the worktree entirely outside nvim (a second
-- process would do the same thing) before any refresh has run.
-- ------------------------------------------------------------------
Diff.open({})
vim.wait(1000)
local tabs_before = vim.fn.tabpagenr('$')
local first_tree_buf = vim.api.nvim_get_current_buf()
local first_src_buf = vim.b[first_tree_buf].diff_tree_src
assert_eq(paths(first_src_buf), { 'tracked.txt' }, 'initial diff has one file')

write('other.txt', 'a\nB\n') -- external edit to an already-tracked file

-- ------------------------------------------------------------------
-- FocusGained, with focus left on the tree sidebar (not the patch buffer
-- itself — the default :DiffView entry point), still refreshes the tab: the
-- handler scans the whole current tab, not just the current buffer.
-- ------------------------------------------------------------------
assert_eq(vim.bo[vim.api.nvim_get_current_buf()].filetype, 'diff-tree', 'focus is on the tree, not the patch buffer')
vim.cmd('doautocmd FocusGained')
vim.wait(1000)

assert_eq(vim.fn.tabpagenr('$'), tabs_before, 'refresh reopens in place: no extra tabs')
local refreshed_tree_buf = vim.api.nvim_get_current_buf()
assert_true(refreshed_tree_buf ~= first_tree_buf, 'refresh replaced the tab with a fresh patch buffer')
assert_eq(vim.bo[refreshed_tree_buf].filetype, 'diff-tree', 'refreshed tab still focuses its tree')
local refreshed_src_buf = vim.b[refreshed_tree_buf].diff_tree_src
assert_eq(paths(refreshed_src_buf), { 'other.txt', 'tracked.txt' }, 'FocusGained picked up the externally-edited file')

-- ------------------------------------------------------------------
-- TabEnter: leave the Diff tab, change the worktree again, come back.
-- ------------------------------------------------------------------
vim.cmd('tabnew')
write('tracked.txt', 'one\nTHREE\n')

vim.cmd('tabprevious')
vim.wait(1000)

assert_eq(vim.fn.tabpagenr('$'), tabs_before + 1, 'still just the one extra scratch tab')
local tabenter_tree_buf = vim.api.nvim_get_current_buf()
assert_true(tabenter_tree_buf ~= refreshed_tree_buf, 'TabEnter refreshed the tab again')
local tabenter_src_buf = vim.b[tabenter_tree_buf].diff_tree_src
local block
for _, b in ipairs(Diff.parse_blocks(tabenter_src_buf)) do
  if b.path == 'tracked.txt' then
    block = b
  end
end
assert_true(block ~= nil, 'tracked.txt still in the refreshed diff')
local lines = vim.api.nvim_buf_get_lines(tabenter_src_buf, 0, -1, false)
local found_three = false
for _, l in ipairs(lines) do
  if l:find('THREE', 1, true) then
    found_three = true
  end
end
assert_true(found_three, 'TabEnter picked up the second external edit')

print('OK: :DiffView refreshes on FocusGained and TabEnter')
vim.cmd('qa!')
