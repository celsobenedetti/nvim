--- Headless integration test: the winbar of a fugitive `filetype=git` patch
--- buffer (after/plugin/winbar.lua's SPECIAL_FILETYPES.git, docs/diff-winbar.md).
---
--- A plain patch bar names the command it ran; a `:Review` one (b:git_diff_label
--- set) names the PR's ref range under GitHub's glyph instead. Both end with
--- `Files changed N`, which is dropped when there is nothing to count.
---
--- Uses real fugitive buffers rather than scratch ones: the command half of
--- the bar comes from FugitiveResult(), and the count has to hold on output
--- fugitive actually produced (`diff --git i/x w/x`, and `diff --cc` in a
--- merge).
---
--- Run with: nvim --headless -u NONE -l tests/winbar/test_git_winbar.lua
--- (run from the repo root; loads the real after/plugin/winbar.lua)

local repo_root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h')
local fugitive_dir = vim.fn.expand('~/.local/share/nvim/lazy/vim-fugitive')
if vim.fn.isdirectory(fugitive_dir) == 0 then
  print('SKIP: vim-fugitive not installed')
  os.exit(0)
end

vim.opt.rtp:prepend(repo_root)
vim.opt.rtp:prepend(fugitive_dir)
vim.cmd('runtime! plugin/fugitive.vim')
package.path = repo_root .. '/lua/?.lua;' .. package.path

-- The real icon table: this test asserts on the glyphs the bar is built from,
-- so reading them from anywhere else would make it tautological.
_G.config = require('config')
_G.lib = require('lib')
vim.treesitter.language.register('diff', 'git')

dofile(repo_root .. '/after/plugin/winbar.lua')

local ICONS = config.icons.git
local SEP = config.icons.separator.vertical

local tests_run = 0
local tests_passed = 0

local function ok(cond, msg)
  tests_run = tests_run + 1
  if cond then
    tests_passed = tests_passed + 1
    io.write('.')
  else
    io.write(string.format('\nFAIL: %s\n', msg))
  end
end

local function eq(got, want, msg)
  ok(got == want, string.format('%s: got %q, want %q', msg, tostring(got), tostring(want)))
end

-- ------------------------------------------------------------------
-- A throwaway repo: three changed files, plus a merge commit (whose patch
-- fugitive renders with `diff --cc` headers).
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

write('a.txt', 'a\nb\nc\n')
write('b.txt', '1\n2\n3\n')
write('c.txt', 'x\ny\nz\n')
git_run('git', 'init', '-q')
git_run('git', 'config', 'user.email', 'test@example.com')
git_run('git', 'config', 'user.name', 'test')
git_run('git', 'add', '-A')
git_run('git', 'commit', '-qm', 'init')

write('a.txt', 'a\nB!\nc\n')
write('b.txt', '1\n2!\n3\n')
write('c.txt', 'x\nY!\nz\n')

vim.cmd.cd(repo)

---The winbar of `win`, as nvim renders it: get_winbar() resolves the window
---being drawn through g:statusline_winid, not the current window.
---@param win integer
---@return string
local function winbar_of(win)
  vim.g.statusline_winid = win
  local bar = _G.get_winbar()
  vim.g.statusline_winid = nil
  return bar
end

---A fugitive pager buffer for `args`, filled.
---@param args string
---@return integer bufnr
---@return integer winid
local function pager(args)
  vim.cmd('tabnew')
  vim.cmd('Git ++curwin ' .. args)
  local buf = vim.api.nvim_get_current_buf()
  local result = vim.fn['fugitive#Result'](buf)
  if result.job ~= nil then
    vim.fn['fugitive#Wait'](result, 5000)
  end
  return buf, vim.api.nvim_get_current_win()
end

-- ------------------------------------------------------------------
-- 1. A plain patch: the command, then the count.
-- ------------------------------------------------------------------
local buf, win = pager('diff')
eq(
  winbar_of(win),
  '  ' .. ICONS.diff .. 'git diff' .. SEP .. ICONS.changed .. ' Files changed 3',
  'plain `:Git diff` bar'
)

-- The count is the buffer's own truth, and must agree with the file list the
-- tree sidebar builds from the same buffer (lib.Diff.parse_blocks) — two
-- counts of the same thing that must never drift apart.
eq(lib.Diff.file_count(buf), #lib.Diff.parse_blocks(buf), 'file_count agrees with parse_blocks')

-- Cached against b:changedtick: asking again must not recompute, and must not
-- itself mark the buffer as changed.
local tick = vim.b[buf].changedtick
lib.Diff.file_count(buf)
lib.Diff.file_count(buf)
eq(vim.b[buf].changedtick, tick, 'file_count leaves b:changedtick alone')
eq(vim.b[buf].diff_file_count, 3, 'count is cached on the buffer')

-- ------------------------------------------------------------------
-- 2. A `:Review` patch: the PR's ref range under GitHub's glyph, in place of
--    the `diff -p <base>...<head>` it really ran.
-- ------------------------------------------------------------------
local head = vim.trim(git_run('git', 'rev-parse', 'HEAD'))
local review_buf, review_win = pager('diff -p ' .. head .. '...' .. head .. ' -- .')
vim.b[review_buf].git_diff_label = 'dev...feat/VA-4913'
ok(not winbar_of(review_win):find(head, 1, true), 'review bar does not leak the SHA range')
ok(winbar_of(review_win):find('dev...feat/VA-4913', 1, true) ~= nil, 'review bar names the ref range')
ok(winbar_of(review_win):find(ICONS.github, 1, true) ~= nil, 'review bar uses the GitHub glyph')

-- An empty diff of a commit against itself: nothing to count, so no segment.
eq(winbar_of(review_win), '  ' .. ICONS.github .. ' dev...feat/VA-4913', 'empty review bar drops the count')

-- The same buffer, once it has a patch in it.
vim.bo[review_buf].modifiable = true
vim.api.nvim_buf_set_lines(review_buf, 0, -1, false, vim.split(git_run('git', 'diff'), '\n'))
vim.bo[review_buf].modifiable = false
eq(
  winbar_of(review_win),
  '  ' .. ICONS.github .. ' dev...feat/VA-4913' .. SEP .. ICONS.changed .. ' Files changed 3',
  'review bar with a patch in it'
)

-- ------------------------------------------------------------------
-- 3. `diff --cc` headers (a merge commit) count too.
-- ------------------------------------------------------------------
git_run('git', 'stash', '-q')
git_run('git', 'checkout', '-qb', 'side', 'HEAD~0')
write('a.txt', 'a\nside\nc\n')
git_run('git', 'commit', '-qam', 'side')
git_run('git', 'checkout', '-q', '-')
write('a.txt', 'a\nmain\nc\n')
git_run('git', 'commit', '-qam', 'main')
vim.system({ 'git', 'merge', 'side' }, { cwd = repo }):wait() -- conflicts; resolve and commit
write('a.txt', 'a\nboth\nc\n')
git_run('git', 'add', '-A')
git_run('git', 'commit', '-qm', 'merge')

local merge_buf = pager('show HEAD')
local cc = 0
for _, line in ipairs(vim.api.nvim_buf_get_lines(merge_buf, 0, -1, false)) do
  if line:match('^diff %-%-cc') then
    cc = cc + 1
  end
end
ok(cc > 0, 'fixture: the merge really is rendered with `diff --cc`')
eq(lib.Diff.file_count(merge_buf), cc, 'combined-diff headers are counted')

-- ------------------------------------------------------------------
-- 4. A log without patches: nothing to count, and the command still shows.
-- ------------------------------------------------------------------
local _, log_win = pager('log')
eq(winbar_of(log_win), '  ' .. ICONS.diff .. 'git log', '`:Git log` bar has no count')

io.write(string.format('\n%d / %d tests passed\n', tests_passed, tests_run))
os.exit(tests_passed == tests_run and 0 or 1)
