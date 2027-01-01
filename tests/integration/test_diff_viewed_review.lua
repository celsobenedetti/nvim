-- Integration test (real nvim, headless): the viewed mark on a `:Review`-shaped
-- patch — a real fugitive `:Git diff <base>...<head>` buffer with **no sidebar
-- open**, which is the shape `:Review` (after/plugin/review.lua) puts on screen
-- and the one the mark was unreachable in until the sidebar stopped owning it.
--
-- Covers the checkbox being drawn in both states, `<space>` ticking the file
-- the cursor is in (not the one under a tree row — there is no tree), the flag
-- surviving the patch auto-refresh, and a two-commit diff still being the
-- immutable kind that never replays (docs/diff-refresh.md).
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

-- Under -u NONE nothing sources ftplugins: turn it on so FileType git loads
-- after/ftplugin/git.lua (the `<space>` mapping under test).
vim.cmd('filetype plugin on')

-- ------------------------------------------------------------------
-- A throwaway repo with a branch to review: two files changed between the
-- base commit and the head commit.
-- ------------------------------------------------------------------
local repo = vim.fn.tempname()
vim.fn.mkdir(repo .. '/lua', 'p')

local function run(...)
  local result = vim.system({ ... }, { cwd = repo }):wait()
  assert(result.code == 0, table.concat({ ... }, ' ') .. ' failed: ' .. tostring(result.stderr))
  return result.stdout or ''
end

local function write(rel, text)
  local f = assert(io.open(repo .. '/' .. rel, 'w'))
  f:write(text)
  f:close()
end

write('lua/a.txt', 'a\nb\nc\n')
write('b.txt', '1\n2\n3\n')
run('git', 'init', '-q')
run('git', 'config', 'user.email', 'test@example.com')
run('git', 'config', 'user.name', 'test')
run('git', 'add', '-A')
run('git', 'commit', '-qm', 'base')
local base = vim.trim(run('git', 'rev-parse', 'HEAD'))

write('lua/a.txt', 'a\nB!CHANGED\nc\n')
write('b.txt', '1\n2!CHANGED\n3\n')
run('git', 'add', '-A')
run('git', 'commit', '-qm', 'head')
local head = vim.trim(run('git', 'rev-parse', 'HEAD'))

vim.cmd.cd(repo)

-- ------------------------------------------------------------------
-- The patch, exactly as `:Review` opens it: a ref-to-ref diff on SHAs, in
-- the current window, with no sidebar.
-- ------------------------------------------------------------------
vim.o.lines = 30
vim.cmd('Git ++curwin diff -p ' .. base .. '...' .. head)
local buf = vim.api.nvim_get_current_buf()
local win = vim.api.nvim_get_current_win()
local result = vim.fn['fugitive#Result'](buf)
if result.job ~= nil then
  vim.fn['fugitive#Wait'](result, 5000)
end
assert_eq(#vim.api.nvim_tabpage_list_wins(0), 1, "no sidebar: one window, like :Review's patch pane")

vim.wait(3000, function()
  local ok, blocks = pcall(Diff.parse_blocks, buf)
  return ok and #blocks == 2
end, 25)
local blocks = Diff.parse_blocks(buf)
assert_eq(#blocks, 2, 'both files parsed out of the patch')

-- By path, not by position: git orders a diff by pathname, so `b.txt` comes
-- before `lua/a.txt`.
local block = {}
for _, b in ipairs(blocks) do
  block[b.path] = b
end
assert_true(block['lua/a.txt'] and block['b.txt'], 'both paths present')

-- `create` rather than a lookup in nvim_get_namespaces(): it is idempotent
-- and returns the same id, and the module may not have been required yet.
local bar_ns = vim.api.nvim_create_namespace('nvim.diff_filepath')
---The checkbox chunk of the bar on `row`, as `{ text, hl }`.
local function checkbox(row)
  require('lib.diff_filepath').render(buf)
  local mark = vim.api.nvim_buf_get_extmarks(buf, bar_ns, { row, 0 }, { row, -1 }, { details = true })[1]
  local chunk = mark and mark[4].virt_text and mark[4].virt_text[1]
  return chunk and { chunk[1], chunk[2] } or nil
end

local function feed(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'x', false)
  vim.wait(80)
end

-- ------------------------------------------------------------------
-- 1. Both files start with an empty box — the affordance is there before
--    anything is marked.
-- ------------------------------------------------------------------
assert_eq(checkbox(block['lua/a.txt'].row), { Diff.unviewed_icon .. ' ', 'DiffFileBarUnviewed' }, 'a.txt: empty box')
assert_eq(checkbox(block['b.txt'].row), { Diff.unviewed_icon .. ' ', 'DiffFileBarUnviewed' }, 'b.txt: empty box')

-- ------------------------------------------------------------------
-- 2. `<space>` inside the first file's section ticks that file, and only it.
--    The cursor is in the hunk body, where a reader of the patch is — the
--    file is resolved from the `block` node it sits in.
-- ------------------------------------------------------------------
vim.api.nvim_win_set_cursor(win, { block['lua/a.txt'].row + 6, 0 })
feed('<space>')

assert_eq(vim.b[buf].diff_tree_viewed, { ['f:lua/a.txt'] = true }, 'the file under the cursor is viewed')
assert_eq(checkbox(block['lua/a.txt'].row), { Diff.viewed_icon .. ' ', 'DiffFileBarViewed' }, 'its box is ticked')
assert_eq(checkbox(block['b.txt'].row), { Diff.unviewed_icon .. ' ', 'DiffFileBarUnviewed' }, 'the other is untouched')
assert_eq(Diff.file_viewed(buf, 'lua/a.txt'), true, 'file_viewed agrees')

-- ------------------------------------------------------------------
-- 3. A second press clears it.
-- ------------------------------------------------------------------
feed('<space>')
assert_eq(next(vim.b[buf].diff_tree_viewed or {}), nil, 'second press cleared the mark')
assert_eq(
  checkbox(block['lua/a.txt'].row),
  { Diff.unviewed_icon .. ' ', 'DiffFileBarUnviewed' },
  'and the box is empty again'
)

-- ------------------------------------------------------------------
-- 4. Marks survive a refresh. The patch buffer is rewritten in place
--    (docs/diff-refresh.md), so the flags — which live on that buffer — come
--    through, and the bar is re-rendered still ticked. Marking files off
--    would be worthless if a refresh wiped the marks.
-- ------------------------------------------------------------------
vim.api.nvim_win_set_cursor(win, { block['b.txt'].row + 6, 0 })
feed('<space>')
assert_eq(vim.b[buf].diff_tree_viewed, { ['f:b.txt'] = true }, 'the other file marked')

local done
Diff.refresh_patch(buf, {
  on_done = function()
    done = true
  end,
})
vim.wait(3000, function()
  return done
end)
assert_eq(vim.b[buf].diff_tree_viewed, { ['f:b.txt'] = true }, 'the mark survived the refresh')
assert_eq(checkbox(block['b.txt'].row), { Diff.viewed_icon .. ' ', 'DiffFileBarViewed' }, 'and its box is still ticked')

-- ------------------------------------------------------------------
-- 5. A `:Review` patch is two fixed commits, so it is never auto-refreshed
--    in the first place — attach_refresh declines it.
-- ------------------------------------------------------------------
assert_eq(Diff.attach_refresh(buf), false, 'a base...head diff is not auto-refreshed')
assert_eq(vim.b[buf].diff_refresh_group, nil, 'and nothing was attached to it')

-- ------------------------------------------------------------------
-- 6. Staging is the branch that still needs the sidebar, and this patch is
--    not stageable anyway — `<space>` must stay the mark here.
-- ------------------------------------------------------------------
assert_eq(vim.b[buf].diff_stageable, nil, 'a ref-to-ref diff is not stageable')
assert_true(vim.b[buf].diff_tree_win == nil, 'and no sidebar was ever opened')

print('OK: viewed marks on a :Review-shaped patch')
vim.cmd('qa!')
