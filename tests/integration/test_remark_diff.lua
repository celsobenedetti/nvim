-- Integration test (real nvim, headless): `:RemarkComment` resolves a real
-- path/line from inside a `git` patch buffer (:DiffView) and a `zdiff`
-- buffer (:Zdiff), instead of remark.nvim's own "not a file buffer" refusal.
-- See lua/lib/remark_diff.lua and lua/plugins/secondary/remark.lua.
--
-- Run via `make test-integration` (nvim --headless -u NONE -l).

local cwd = vim.fn.getcwd()
local lazy = vim.fn.expand('~/.local/share/nvim/lazy')
for _, dir in ipairs({ 'vim-fugitive', 'zdiff.nvim', 'remark.nvim' }) do
  if vim.fn.isdirectory(lazy .. '/' .. dir) == 0 then
    print('SKIP: ' .. dir .. ' not installed')
    os.exit(0)
  end
end

vim.opt.rtp:prepend(cwd)
vim.opt.rtp:append(cwd .. '/after')
vim.opt.rtp:prepend(lazy .. '/vim-fugitive')
vim.opt.rtp:prepend(lazy .. '/zdiff.nvim')
vim.opt.rtp:prepend(lazy .. '/remark.nvim')
package.path = cwd .. '/lua/?.lua;' .. package.path
vim.cmd('runtime! plugin/fugitive.vim')
vim.cmd('runtime! plugin/zdiff.lua')
vim.cmd('runtime! plugin/remark.lua')

vim.treesitter.language.register('diff', 'git')
_G.config = { icons = { git = { git = '' } } }
_G.lib = require('lib')
local Diff = require('lib.Diff')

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

-- ------------------------------------------------------------------
-- Throwaway repo: a commit, then an unstaged edit on top of it.
-- ------------------------------------------------------------------
local repo = vim.fn.tempname()
vim.fn.mkdir(repo, 'p')

local function git_run(...)
  local result = vim.system({ ... }, { cwd = repo }):wait()
  assert(result.code == 0, table.concat({ ... }, ' ') .. ' failed: ' .. tostring(result.stderr))
  return vim.trim(result.stdout or '')
end

local function write(rel, text)
  local f = assert(io.open(repo .. '/' .. rel, 'w'))
  f:write(text)
  f:close()
end

write('tracked.txt', 'one\ntwo\nthree\n')
git_run('git', 'init', '-q')
git_run('git', 'config', 'user.email', 'test@example.com')
git_run('git', 'config', 'user.name', 'test')
git_run('git', 'add', '-A')
git_run('git', 'commit', '-qm', 'init')
local init_sha = git_run('git', 'rev-parse', '--short', 'HEAD')

write('tracked.txt', 'one\nTWO\nthree\n')
git_run('git', 'add', '-A')
git_run('git', 'commit', '-qm', 'second')
write('tracked.txt', 'one\nTWO\nTHREE\n') -- unstaged, on top of the second commit

vim.cmd.cd(repo)

-- Apply our patches directly (lazy.nvim's `config` runs through the plugin
-- manager, which isn't present under -u NONE); same effect, set up once.
require('lib.remark_diff')
local remark_diff = require('lib.remark_diff')
local locations = require('remark.locations')
local session = require('remark.session')

local original_capture = locations.capture
locations.capture = function(bufnr, line1, line2)
  local loc, err, handled = remark_diff.capture(bufnr, line1, line2)
  if handled then
    return loc, err
  end
  return original_capture(bufnr, line1, line2)
end

local original_attach = locations.attach
locations.attach = function(comment, bufnr)
  local ft = vim.bo[bufnr].filetype
  if ft == 'git' or ft == 'zdiff' then
    return
  end
  return original_attach(comment, bufnr)
end

local original_add = session.add
session.add = function(fields)
  local comment = original_add(fields)
  if comment and fields.rev then
    comment.text = string.format('[%s] %s', fields.rev, comment.text)
  end
  return comment
end

local function comment_at(bufnr, line1, line2, text)
  vim.api.nvim_set_current_buf(bufnr)
  vim.api.nvim_win_set_cursor(0, { line1, 0 })
  local restore = vim.ui.input
  vim.ui.input = function(_, cb)
    cb(text)
  end
  require('remark').comment({ line1 = line1, line2 = line2 })
  vim.ui.input = restore
end

-- ------------------------------------------------------------------
-- `git` patch buffer: `:DiffView <rev>` is a `git show <rev>` buffer, so the
-- line maps to tracked.txt line 2 as of that commit, and the revision is not
-- HEAD/working tree.
-- ------------------------------------------------------------------
session.clear()
Diff.open({ init_sha })
vim.wait(1000)
local tree_buf = vim.api.nvim_get_current_buf()
local git_buf = vim.b[tree_buf].diff_tree_src
assert_eq(vim.bo[git_buf].filetype, 'git', 'patch buffer is filetype=git')

local path, lnum = Diff.file_location(git_buf, vim.fn.line('$', vim.fn.bufwinid(git_buf)))
-- locate the hunk line for "two" by scanning the buffer instead of guessing
-- a row: find the line that file_location maps to tracked.txt line 2.
local target_row
for row = 1, vim.api.nvim_buf_line_count(git_buf) do
  local p, l = Diff.file_location(git_buf, row)
  if p == 'tracked.txt' and l == 2 then
    target_row = row
    break
  end
end
assert_true(target_row ~= nil, 'found the patch row for tracked.txt:2')

comment_at(git_buf, target_row, target_row, 'looks fine')
local comments = session.all()
assert_eq(#comments, 1, 'one remark recorded')
local c = comments[1]
assert_eq(vim.fn.fnamemodify(c.path, ':t'), 'tracked.txt', 'path resolved to the real file')
assert_eq(c.start_line, 2, 'line resolved inside the commit blob')
assert_eq(c.text, '[' .. init_sha .. '] looks fine', 'revision folded into the comment text')
print('OK: git patch buffer (:DiffView <rev>)')

-- ------------------------------------------------------------------
-- `zdiff` buffer: diffing the uncommitted change (base = ""), so the line
-- maps to the live file on disk and carries no revision note.
-- ------------------------------------------------------------------
session.clear()
require('zdiff').open()
local zdiff_buf = vim.api.nvim_get_current_buf()
assert_eq(vim.bo[zdiff_buf].filetype, 'zdiff', 'buffer is filetype=zdiff')
vim.api.nvim_win_set_cursor(0, { 3, 0 }) -- the tracked.txt file row
vim.cmd('ZdiffToggle') -- expand tracked.txt's patch so its lines are in the buffer

local zrow
for row = 1, vim.api.nvim_buf_line_count(zdiff_buf) do
  local line = vim.api.nvim_buf_get_lines(zdiff_buf, row - 1, row, false)[1]
  if line and line:find('THREE', 1, true) then
    zrow = row
    break
  end
end
assert_true(zrow ~= nil, 'found the THREE line in the expanded patch')

comment_at(zdiff_buf, zrow, zrow, 'needs a test')
comments = session.all()
assert_eq(#comments, 1, 'one remark recorded')
c = comments[1]
assert_eq(vim.fn.fnamemodify(c.path, ':t'), 'tracked.txt', 'path resolved to the real file')
assert_eq(c.start_line, 3, 'line resolved against the working tree')
assert_eq(c.text, 'needs a test', 'no revision prefix: zdiff diffs HEAD, which is current')
print('OK: zdiff buffer (uncommitted)')

print('OK: all remark diff-buffer captures resolved correctly')
vim.cmd('qa!')
