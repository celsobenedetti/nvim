-- Integration test (real nvim, headless): a fugitive `:Git diff` patch buffer
-- keeps itself in sync with the repo — lib.Diff.attach_refresh /
-- M.refresh_patch, wired from `User FugitivePager` in after/plugin/Diff.lua.
--
-- Covers the refresh actually landing (fugitive's own staging, and an
-- external write), that it lands *in place* (same buffer, same window), the
-- two things that keep it cheap (an unchanged diff touches nothing; an
-- off-screen buffer waits until it is looked at), and that a diff of two
-- fixed commits is never replayed at all.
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

-- The alias from after/plugin/autocmds.lua, mirrored here (-u NONE sources no
-- config). Must precede setting filetype=git.
vim.treesitter.language.register('diff', 'git')
_G.config = { icons = { git = { git = '' } } }
_G.lib = require('lib')
local Diff = require('lib.Diff')

-- The `User FugitivePager` hook under test ships in the `:Diff` plugin file.
vim.cmd('luafile ' .. cwd .. '/after/plugin/Diff.lua')

-- ------------------------------------------------------------------
-- A throwaway repo: two tracked files, each with one unstaged change.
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

write('a.txt', 'a\nb\nc\nd\ne\n')
write('b.txt', '1\n2\n3\n4\n5\n')
git_run('git', 'init', '-q')
git_run('git', 'config', 'user.email', 'test@example.com')
git_run('git', 'config', 'user.name', 'test')
git_run('git', 'add', '-A')
git_run('git', 'commit', '-qm', 'init')

write('a.txt', 'a\nB!CHANGED\nc\nd\ne\n')
write('b.txt', '1\n2!CHANGED\n3\n4\n5\n')

vim.cmd.cd(repo)

-- ------------------------------------------------------------------
-- The patch buffer, through fugitive itself (the refresh replays its job
-- record, so a hand-built scratch buffer would not exercise it).
-- ------------------------------------------------------------------
vim.cmd('edit a.txt')
vim.cmd('Git ++curwin diff')
local patch = vim.api.nvim_get_current_buf()
local win = vim.api.nvim_get_current_win()
local result = vim.fn['fugitive#Result'](patch)
if result.job ~= nil then
  vim.fn['fugitive#Wait'](result, 5000)
end

---The patch text as one string, for substring checks.
local function text()
  return table.concat(vim.api.nvim_buf_get_lines(patch, 0, -1, false), '\n')
end

---Wait (up to 3s) for the debounced, async refresh to land `want`.
---@param want boolean the value `probe` should settle on
---@param probe fun(): boolean
local function settles(want, probe)
  vim.wait(3000, function()
    return probe() == want
  end, 25)
  return probe()
end

assert_true(vim.b[patch].diff_refresh_group ~= nil, 'FugitivePager attached the refresh')
assert_true(text():find('B!CHANGED') ~= nil, 'fixture: a.txt change is in the patch')
assert_true(text():find('2!CHANGED') ~= nil, 'fixture: b.txt change is in the patch')

-- ------------------------------------------------------------------
-- 1. Fugitive's own staging (`User FugitiveChanged`) — the `:Diff` tab case:
--    stage on the left, it leaves the patch on the right. In place: same
--    buffer, still in the same window.
-- ------------------------------------------------------------------
vim.cmd('Git add a.txt')
assert_true(
  settles(true, function()
    return text():find('B!CHANGED') == nil
  end),
  'staged file left the patch'
)
assert_true(text():find('2!CHANGED') ~= nil, 'the unstaged file stayed')
assert_eq(vim.api.nvim_win_get_buf(win), patch, 'refreshed in place: same buffer, same window')

-- ------------------------------------------------------------------
-- 2. A change fugitive knows nothing about: an external write, picked up on
--    FocusGained (nothing else reports it — `User FugitiveChanged` does not
--    fire for writes at all, see docs/diff-refresh.md).
-- ------------------------------------------------------------------
write('b.txt', '1\n2!CHANGED\n3\n4\n5\nAPPENDED\n')
vim.cmd('doautocmd FocusGained')
assert_true(
  settles(true, function()
    return text():find('APPENDED') ~= nil
  end),
  'external write picked up on FocusGained'
)

-- ------------------------------------------------------------------
-- 3. The short-circuit: a trigger that changes nothing must not touch the
--    buffer — no set_lines, so no treesitter reparse and no tree rebuild.
--    This is what makes FocusGained (every alt-tab) free.
-- ------------------------------------------------------------------
local tick = vim.b[patch].changedtick
vim.cmd('doautocmd FocusGained')
vim.wait(800)
assert_eq(vim.b[patch].changedtick, tick, 'unchanged diff left the buffer untouched')

-- ------------------------------------------------------------------
-- 4. Laziness: while the patch is off screen a trigger only marks it dirty;
--    the work happens when it comes back into view.
-- ------------------------------------------------------------------
vim.cmd('tabnew')
write('b.txt', '1\n2!CHANGED\n3\n4\n5\nAPPENDED\nLATER\n')
vim.cmd('doautocmd FocusGained')
vim.wait(800)
assert_true(text():find('LATER') == nil, 'off-screen patch was not replayed')

vim.cmd('tabprevious')
assert_true(
  settles(true, function()
    return text():find('LATER') ~= nil
  end),
  'caught up on returning to the tab'
)

-- ------------------------------------------------------------------
-- 5. A diff of two fixed commits cannot change, so it is never attached —
--    which is what makes hooking every fugitive pager buffer safe.
-- ------------------------------------------------------------------
git_run('git', 'commit', '-qam', 'second')
vim.cmd('tabnew')
vim.cmd('Git ++curwin diff HEAD~1 HEAD')
local frozen = vim.api.nvim_get_current_buf()
local frozen_result = vim.fn['fugitive#Result'](frozen)
if frozen_result.job ~= nil then
  vim.fn['fugitive#Wait'](frozen_result, 5000)
end
assert_eq(vim.b[frozen].diff_refresh_group, nil, 'two-commit diff not attached')
assert_eq(Diff.attach_refresh(frozen), false, 'attach_refresh declines it explicitly')

print('OK: diff patch auto-refresh')
