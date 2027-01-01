-- Integration test (real nvim, headless): the DiffTree "viewed" marks —
-- `<space>` / lib.Diff.tree_toggle_viewed. Covers the propagation between a
-- file and its directory group, the extmark the mark paints, the fold a
-- viewed file collapses into in the diff buffer, and that the flags survive
-- closing and reopening the sidebar.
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

-- The alias from after/plugin/autocmds.lua (-u NONE sources no config).
vim.treesitter.language.register('diff', 'git')
_G.lib = require('lib')
local Diff = require('lib.Diff')

-- Two files in two directories: `lua/a.lua` and `b.txt`.
local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
  'diff --git a/lua/a.lua b/lua/a.lua', -- 1  block 1
  'index 1111111..2222222 100644', --      2
  '--- a/lua/a.lua', --                    3
  '+++ b/lua/a.lua', --                    4
  '@@ -1,2 +1,2 @@', --                    5  hunk 1
  '-old', --                               6
  '+new', --                               7
  ' context', --                           8
  '@@ -5,1 +5,1 @@ function bar()', --     9  hunk 2
  '-x', --                                10
  '+y', --                                11
  'diff --git a/b.txt b/b.txt', --        12  block 2
  'index 3333333..4444444 100644', --     13
  '--- a/b.txt', --                       14
  '+++ b/b.txt', --                       15
  '@@ -1 +1 @@', --                       16  hunk 3
  '-a', --                                17
  '+b', --                                18
})
vim.bo[buf].filetype = 'git'
vim.api.nvim_win_set_buf(0, buf)

local parsed = false
for _ = 1, 100 do
  if pcall(function()
    return vim.treesitter.get_parser(buf):parse()[1]
  end) then
    parsed = true
    break
  end
  vim.wait(50)
end
assert_true(parsed, 'diff parser parsed buffer')

vim.o.lines = 20
local src_win = vim.api.nvim_get_current_win()
Diff.open_tree()
local tree_win = vim.api.nvim_get_current_win()
local tree_buf = vim.api.nvim_win_get_buf(tree_win)

-- Row layout, one row per file (hunks stay in the diff buffer):
--   1 dir   lua/
--   2 block lua/a.lua (patch line 1)
--   3 dir   ./
--   4 block b.txt     (patch line 12)
assert_eq(vim.api.nvim_buf_get_lines(tree_buf, 0, -1, false), {
  '  lua/',
  '  M a.lua   +2 -2',
  '  ./',
  '  M b.txt   +1 -1',
}, 'fixture rows')

local VIEWED_NS = vim.api.nvim_get_namespaces()['lib.diff.tree.viewed']
assert_true(VIEWED_NS ~= nil, 'the viewed namespace exists')

-- The sidebar's gutter glyph, and the ticked half of the bar's checkbox.
local ICON = Diff.viewed_icon
local EMPTY = Diff.unviewed_icon

---Tree lines (1-based) whose gutter carries the viewed glyph.
---@param buf? integer defaults to the tree buffer
local function marked(buf)
  local out = {}
  for i, line in ipairs(vim.api.nvim_buf_get_lines(buf or tree_buf, 0, -1, false)) do
    if vim.startswith(line, ICON) then
      out[#out + 1] = i
    end
  end
  return out
end

local function feed(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'x', false)
  vim.wait(50)
end

local function toggle(lnum)
  vim.api.nvim_set_current_win(tree_win)
  vim.api.nvim_win_set_cursor(tree_win, { lnum, 0 })
  feed('<space>')
end

local function src_foldclosed(lnum)
  return vim.api.nvim_win_call(src_win, function()
    return vim.fn.foldclosed(lnum)
  end)
end

local function tree_foldclosed(lnum)
  return vim.api.nvim_win_call(tree_win, function()
    return vim.fn.foldclosed(lnum)
  end)
end

-- The treesitter folds after/ftplugin/git.lua puts on patch windows (`-u NONE`
-- sources no ftplugin): what a viewed file collapses into on the diff side.
vim.wo[src_win].foldmethod = 'expr'
vim.wo[src_win].foldexpr = 'v:lua.vim.treesitter.foldexpr()'
vim.wo[src_win].foldlevel = 99

assert_eq(marked(), {}, 'nothing is viewed to begin with')

-- ------------------------------------------------------------------
-- A file row decides itself; its group follows once every file in it is.
-- ------------------------------------------------------------------
toggle(2)
-- Row 1 is the `lua/` header: its only file is viewed, so the group is too.
assert_eq(marked(), { 1, 2 }, 'the file is viewed, and its single-file group with it')
assert_eq(src_foldclosed(1), 1, "and folds the file's section in the diff")
-- The tree owns no fold of its own for a file row (only a directory header
-- does), so nothing there mirrors the fold — pressing `<space>` on `lua/`
-- itself (below) is how the tree's own fold closes.
assert_eq(tree_foldclosed(2), -1, 'the tree row itself has no fold to close')

-- The mark itself: the glyph takes the first of the row's two blank gutter
-- cells (real text, so a closed fold still shows it), keeping the second as
-- the space that holds it off the row's text -- so nothing after it moves.
-- The rest of the line is dimmed.
assert_eq(
  vim.api.nvim_buf_get_lines(tree_buf, 1, 2, false)[1],
  ICON .. ' M a.lua   +2 -2',
  'the gutter cell became the glyph, the rest of the row is untouched'
)
assert_eq(vim.bo[tree_buf].modifiable, false, 'the tree is left unmodifiable')
local details = vim.api.nvim_buf_get_extmarks(tree_buf, VIEWED_NS, { 1, 0 }, { 1, -1 }, { details = true })
local groups = {}
for _, m in ipairs(details) do
  groups[m[4].hl_group] = { m[3], m[4].end_col }
end
assert_eq(groups.DiffViewedSign, { 0, #ICON }, 'the glyph is coloured on its own')
assert_eq(
  -- From past the whole gutter (glyph *and* its trailing space), not from
  -- where the glyph ends.
  groups.DiffViewed,
  { #ICON + 1, #vim.api.nvim_buf_get_lines(tree_buf, 1, 2, false)[1] },
  'and the label after it is dimmed to the end of the row'
)
-- The row colours (TREE_NS) survive the gutter edit, shifted along with it:
-- the status letter still covers exactly its own cell.
local tree_ns = vim.api.nvim_get_namespaces()['lib.diff.tree']
local status = vim.api.nvim_buf_get_extmarks(tree_buf, tree_ns, { 1, 0 }, { 1, -1 }, { details = true })[1]
-- The two-cell gutter (2 bytes) became glyph + space (#ICON + 1), so the
-- letter sits that far in.
assert_eq({ status[3], status[4].end_col }, { #ICON + 1, #ICON + 2 }, 'the status letter mark moved with the text')

-- Unmarking the file clears its group too, and reopens the diff fold.
toggle(2)
assert_eq(marked(), {}, 'unviewing the file unviews its group')
assert_eq(src_foldclosed(1), -1, 'and reopens it')

-- ------------------------------------------------------------------
-- A dir header does its whole group; a group is viewed when its files are.
-- ------------------------------------------------------------------
toggle(1)
assert_eq(marked(), { 1, 2 }, 'the group header marks its (one) file too')
assert_eq(src_foldclosed(1), 1, "the group's file collapsed")
assert_eq(src_foldclosed(12), -1, 'the other group is untouched')

toggle(3)
assert_eq(marked(), { 1, 2, 3, 4 }, "the second group's header marks its only file")
assert_eq(src_foldclosed(12), 12, 'and that file collapsed too')

toggle(1)
assert_eq(marked(), { 3, 4 }, 'toggling a fully viewed group clears it')
assert_eq(src_foldclosed(1), -1, 'and reopens its file')

toggle(3)
assert_eq(marked(), {}, 'clearing the other group too leaves nothing viewed')
assert_eq(src_foldclosed(12), -1, 'and reopens that file')

-- ------------------------------------------------------------------
-- The file flag rides in lib.diff_filepath's bar as one of its chunks.
-- ------------------------------------------------------------------
toggle(2) -- mark lua/a.lua again
local bar_ns = vim.api.nvim_get_namespaces()['nvim.diff_filepath']
local function bar_chunks(row)
  local m = vim.api.nvim_buf_get_extmarks(buf, bar_ns, { row, 0 }, { row, -1 }, { details = true })[1]
  return m and m[4].virt_text or nil
end
-- Row 0 is also the block the tree cursor hovers, so its bar is in the Hover
-- palette — the checkbox follows it like every other chunk does.
assert_eq(bar_chunks(0), {
  { ICON .. ' ', 'DiffFileBarHoverViewed' },
  { 'lua/a.lua', 'DiffFileBarHoverPath' },
  { ' +2', 'DiffFileBarAdd' },
  { ' -2', 'DiffFileBarDel' },
}, "the viewed file's bar leads with a ticked box, the counts on their chips")
assert_eq(bar_chunks(11), {
  { EMPTY .. ' ', 'DiffFileBarUnviewed' },
  { 'b.txt', 'DiffFileBarPath' },
  { ' +1', 'DiffFileBarAdd' },
  { ' -1', 'DiffFileBarDel' },
}, 'an unviewed file leads with an empty box of the same width, and keeps its chips')
assert_eq(Diff.file_viewed(buf, 'lua/a.lua'), true, 'file_viewed reports the flag')
assert_eq(Diff.file_viewed(buf, 'b.txt'), false, 'and its absence')

-- ------------------------------------------------------------------
-- The flags live on the diff buffer: closing the sidebar keeps them.
-- ------------------------------------------------------------------
assert_eq(vim.b[buf].diff_tree_viewed, {
  ['f:lua/a.lua'] = true,
}, 'state stored per file on the diff buffer')

vim.api.nvim_set_current_win(tree_win)
feed('s') -- close
assert_eq(#vim.api.nvim_tabpage_list_wins(0), 1, 'the sidebar closed')

vim.api.nvim_set_current_win(src_win)
Diff.open_tree()
local reopened = vim.api.nvim_get_current_buf()
assert_true(reopened ~= tree_buf, 'a fresh tree buffer')
assert_eq(marked(reopened), { 1, 2 }, 'the marks are repainted when the tree reopens')

-- Clearing a flag clears both surfaces.
vim.api.nvim_win_set_cursor(0, { 2, 0 })
feed('<space>')
assert_eq(bar_chunks(0), {
  { EMPTY .. ' ', 'DiffFileBarHoverUnviewed' },
  { 'lua/a.lua', 'DiffFileBarHoverPath' },
  { ' +2', 'DiffFileBarAdd' },
  { ' -2', 'DiffFileBarDel' },
}, 'and its box goes back to empty')

print('OK: DiffTree viewed marks')
vim.cmd('qa!')
