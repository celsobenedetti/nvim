-- Integration test (real nvim, headless): the no-arg `:Diff` view — the
-- unstaged working tree — also lists untracked files. `git diff` never
-- reports them, so lib.Diff's working_tree_patch marks them intent-to-add in
-- a throwaway copy of the index and diffs against that: the patch is an
-- ordinary one (their whole content as additions, in git's path order), the
-- real index stays untouched, and staging one of their blocks with
-- `git apply --cached` still creates the index entry.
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

-- ------------------------------------------------------------------
-- A throwaway repo: one tracked file with an unstaged change, an untracked
-- file at the root, one inside a tracked directory, an untracked
-- `.gitignore` (the worktree diff must show it) and a file that same
-- `.gitignore` excludes (the diff must not).
-- ------------------------------------------------------------------
local repo = vim.fn.tempname()
vim.fn.mkdir(repo .. '/sub', 'p')

local function run(...)
  local result = vim.system({ ... }, { cwd = repo }):wait()
  return result.stdout or ''
end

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
write('sub/keep.txt', 'keep\n')
git_run('git', 'init', '-q')
git_run('git', 'config', 'user.email', 'test@example.com')
git_run('git', 'config', 'user.name', 'test')
git_run('git', 'add', '-A')
git_run('git', 'commit', '-qm', 'init')

write('tracked.txt', 'one\nTWO\n') -- modified tracked
write('new.txt', 'brand\nnew\n') -- untracked, repo root
write('sub/nested.txt', 'n\n') -- untracked, inside a tracked directory
write('.gitignore', 'ignored.txt\n') -- untracked, and it is what excludes the next one
write('ignored.txt', 'nope\n')

vim.cmd.cd(repo)
local index_before = git_run('git', 'ls-files', '-s')

-- ------------------------------------------------------------------
-- `:Diff` (no args) opens the working-tree patch with the tree focused.
-- ------------------------------------------------------------------
Diff.open({})
local tree_buf = vim.api.nvim_get_current_buf()
assert_eq(vim.bo[tree_buf].filetype, 'diff-tree', ':Diff focuses the file/hunk tree')
local src_buf = vim.b[tree_buf].diff_tree_src
assert_true(src_buf ~= nil and vim.api.nvim_buf_is_loaded(src_buf), 'tree knows its patch buffer')
assert_eq(vim.bo[src_buf].filetype, 'git', 'patch buffer is filetype=git')
assert_eq(vim.b[src_buf].diff_stageable, true, 'working-tree diff is stageable')
assert_eq(vim.b[src_buf].diff_dir, repo, 'patch buffer remembers the diffed directory')

local function paths(buf)
  local out = {}
  for _, b in ipairs(Diff.parse_blocks(buf)) do
    out[#out + 1] = b.path
  end
  return out
end

-- git's path order, untracked files interleaved with the tracked change;
-- ignored.txt is missing (excluded by the untracked .gitignore).
assert_eq(paths(src_buf), { '.gitignore', 'new.txt', 'sub/nested.txt', 'tracked.txt' }, 'untracked files in the patch')

local function rows_by_path(buf)
  local out = {}
  for _, r in ipairs(vim.b[buf].diff_tree_rows or {}) do
    if r.kind == 'block' then
      out[r.path] = r
    end
  end
  return out
end

local blocks = rows_by_path(tree_buf)
assert_eq(blocks['new.txt'].status, 'A', 'untracked file reads as an added file')
assert_eq(vim.trim(blocks['new.txt'].summary), '+2', 'all of its lines are additions')
assert_true(blocks['tracked.txt'] ~= nil, 'tracked change still in the patch')

-- ------------------------------------------------------------------
-- The throwaway index is a copy: the real one must be untouched.
-- ------------------------------------------------------------------
assert_eq(git_run('git', 'ls-files', '-s'), index_before, 'real index untouched (no intent-to-add entries)')
assert_eq(git_run('git', 'diff', '--cached'), '', 'nothing staged behind the user’s back')
assert_true(run('git', 'status', '--porcelain', '-uall'):find('?? new.txt', 1, true) ~= nil, 'new.txt still untracked')

-- ------------------------------------------------------------------
-- Its block stages like any other: `git apply --cached` creates the index
-- entry, and the refilled patch drops it (the same untracked-including diff
-- is what refill_working_tree asks for again).
-- ------------------------------------------------------------------
local idx
for i, r in ipairs(vim.b[tree_buf].diff_tree_rows) do
  if r.kind == 'block' and r.path == 'new.txt' then
    idx = i
  end
end
assert_true(idx ~= nil, 'new.txt has a tree row')
assert_true(Diff.tree_stage_row(tree_buf, idx) == true, 'staging the untracked file succeeds')
assert_true(git_run('git', 'diff', '--cached'):find('new.txt', 1, true) ~= nil, 'new.txt created in the index')
assert_eq(git_run('git', 'diff', '--', 'new.txt'), '', 'new.txt fully staged, nothing left unstaged')

local tree_buf2 = vim.api.nvim_get_current_buf()
assert_eq(vim.bo[tree_buf2].filetype, 'diff-tree', 'refilled view still has its tree')
local src_buf2 = vim.b[tree_buf2].diff_tree_src
assert_eq(paths(src_buf2), { '.gitignore', 'sub/nested.txt', 'tracked.txt' }, 'staged file left the working-tree patch')

print('OK: no-arg :Diff includes untracked files')
vim.cmd('qa!')
