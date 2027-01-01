-- Integration test (real nvim, headless): `:DiffTree` on a plain, no-arg
-- `:Git diff` buffer — the unstaged working tree, backed by a real fugitive
-- temp file (not a hand-built scratch buffer) — detects it as stageable
-- (M.open_tree's working_tree_stageable) and lets `<space>` git-add a row.
-- Untracked files are not part of it either: fugitive's `git diff` never
-- reports them, same as any other `:Git diff` buffer.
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

-- ------------------------------------------------------------------
-- A throwaway repo: one tracked file with an unstaged change, and an
-- untracked file — which must stay out of the no-arg view.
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

write('tracked.txt', 'one\nTWO\n') -- modified tracked, staged below
write('other.txt', 'a\nB\n') -- modified tracked, stays unstaged
write('new.txt', 'brand\nnew\n') -- untracked

vim.cmd.cd(repo)

local function paths(buf)
  local out = {}
  for _, b in ipairs(Diff.parse_blocks(buf)) do
    out[#out + 1] = b.path
  end
  return out
end

-- ------------------------------------------------------------------
-- Plain `:Git diff`, then `:DiffTree` on it.
-- ------------------------------------------------------------------
vim.cmd('Git diff')
local src_buf = vim.api.nvim_get_current_buf()
local result = vim.fn.FugitiveResult(src_buf)
if result.job ~= nil then
  vim.fn['fugitive#Wait'](result, 5000)
end
assert_eq(vim.bo[src_buf].filetype, 'git', 'patch buffer is filetype=git')
assert_eq(result.args, { 'diff' }, 'buffer is a real fugitive `:Git diff` job result')
assert_true(
  result.file ~= nil and vim.fn.filereadable(result.file) == 1,
  'patch buffer is backed by a real file on disk'
)

Diff.open_tree()
local tree_buf = vim.api.nvim_get_current_buf()
assert_eq(vim.bo[tree_buf].filetype, 'diff-tree', ':DiffTree focuses the file tree')
assert_eq(vim.b[tree_buf].diff_tree_src, src_buf, 'tree knows its patch buffer')
assert_eq(vim.b[src_buf].diff_stageable, true, 'working-tree diff is stageable')

assert_eq(paths(src_buf), { 'other.txt', 'tracked.txt' }, 'untracked files are not part of a plain `git diff`')

-- ------------------------------------------------------------------
-- Staging still works: `git apply --cached` creates the index entry, and
-- the refilled patch (another plain `git diff`) drops it.
-- ------------------------------------------------------------------
local idx
for i, r in ipairs(vim.b[tree_buf].diff_tree_rows) do
  if r.kind == 'block' and r.path == 'tracked.txt' then
    idx = i
  end
end
assert_true(idx ~= nil, 'tracked.txt has a tree row')
assert_true(Diff.tree_stage_row(tree_buf, idx) == true, 'staging succeeds')
assert_true(git_run('git', 'diff', '--cached'):find('tracked.txt', 1, true) ~= nil, 'tracked.txt staged')
assert_eq(git_run('git', 'diff', '--', 'tracked.txt'), '', 'tracked.txt fully staged: nothing left unstaged')

local tree_buf2 = vim.api.nvim_get_current_buf()
assert_eq(vim.bo[tree_buf2].filetype, 'diff-tree', 'refilled view still has its tree')
local src_buf2 = vim.b[tree_buf2].diff_tree_src
assert_eq(paths(src_buf2), { 'other.txt' }, 'staged file left the working-tree patch, the other stays')

-- ------------------------------------------------------------------
-- `:Git diff --cached` is a real fugitive buffer too, but not stageable.
-- ------------------------------------------------------------------
vim.cmd('Git diff --cached')
local cached_src = vim.api.nvim_get_current_buf()
local cached_result = vim.fn.FugitiveResult(cached_src)
if cached_result.job ~= nil then
  vim.fn['fugitive#Wait'](cached_result, 5000)
end
assert_eq(cached_result.args, { 'diff', '--cached' }, '--cached is fugitive `:Git diff --cached`')
Diff.open_tree()
assert_eq(vim.b[cached_src].diff_stageable, nil, '--cached is not stageable')

print('OK: :DiffTree on a plain :Git diff buffer (no untracked files, stageable)')
vim.cmd('qa!')
