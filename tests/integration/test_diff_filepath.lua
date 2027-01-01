-- Integration test (real nvim, headless): lib.diff_filepath conceals each
-- `diff --git` header line and stands a winbar-like filepath bar in its place,
-- without touching the buffer text. The extmark namespace is `nvim.*` so
-- nvim-treesitter-context mirrors it into its context window (verified
-- separately against the plugin's render.copy_extmarks; see the module
-- comment in lib/diff_filepath.lua).
--
-- Run via `make test-integration` (nvim --headless -u NONE -l).

vim.opt.rtp:prepend(vim.fn.getcwd())
package.path = vim.fn.getcwd() .. '/lua/?.lua;' .. package.path

local function assert_eq(got, want, msg)
  if vim.inspect(got) ~= vim.inspect(want) then
    error(string.format('%s: got %s, want %s', msg or 'assert', vim.inspect(got), vim.inspect(want)))
  end
end

-- The alias from after/plugin/autocmds.lua, mirrored here (under -u NONE
-- nothing sources the live config).
vim.treesitter.language.register('diff', 'git')

-- Every bar leads with the review checkbox; nothing here is viewed, so both
-- are empty. Sourced from the module rather than spelled out, so changing the
-- glyph is not a test edit.
local Diff = require('lib.Diff')
local EMPTY = Diff.unviewed_icon

local lines = {
  'diff --git a/foo.txt b/foo.txt',
  'index 1111111..2222222 100644',
  '--- a/foo.txt',
  '+++ b/foo.txt',
  '@@ -1,2 +1,2 @@',
  '-old line',
  '+new line',
  ' context',
  'diff --git a/logo.png b/logo.png',
  'Binary files a/logo.png and b/logo.png differ',
}
local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
vim.bo[buf].filetype = 'git'

-- Wait for the parser to become available / parse successfully.
local parsed = false
for _ = 1, 100 do
  local ok = pcall(function()
    return vim.treesitter.get_parser(buf):parse()[1]
  end)
  if ok then
    parsed = true
    break
  end
  vim.wait(50)
end
assert(parsed, 'diff parser parsed buffer')

require('lib.diff_filepath').render(buf)

-- The buffer text must be untouched: the bar is pure extmarks.
assert_eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), lines, 'buffer text unchanged')

local ns = vim.api.nvim_create_namespace('nvim.diff_filepath')
local marks = vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })

-- No mini.icons under -u NONE, so the icon chunk is absent and paths render
-- bare. Blocks: foo.txt (1 add, 1 del) on row 0; logo.png (binary, no hunks)
-- on row 8.
assert_eq(marks, {
  {
    1,
    0,
    0,
    {
      conceal = '',
      end_col = #lines[1],
      end_right_gravity = false,
      end_row = 0,
      hl_eol = true,
      hl_group = 'DiffFileBar',
      ns_id = ns,
      priority = 4096,
      right_gravity = true,
      virt_text = {
        { EMPTY .. ' ', 'DiffFileBarUnviewed' },
        { 'foo.txt', 'DiffFileBarPath' },
        { ' +1', 'DiffFileBarAdd' },
        { ' -1', 'DiffFileBarDel' },
      },
      virt_text_hide = false,
      virt_text_pos = 'inline',
      virt_text_repeat_linebreak = false,
    },
  },
  {
    2,
    8,
    0,
    {
      conceal = '',
      end_col = #lines[9],
      end_right_gravity = false,
      end_row = 8,
      hl_eol = true,
      hl_group = 'DiffFileBar',
      ns_id = ns,
      priority = 4096,
      right_gravity = true,
      virt_text = {
        { EMPTY .. ' ', 'DiffFileBarUnviewed' },
        { 'logo.png', 'DiffFileBarPath' },
      },
      virt_text_hide = false,
      virt_text_pos = 'inline',
      virt_text_repeat_linebreak = false,
    },
  },
}, 'header bars conceal each block header and stand a checkbox + path + summary bar in its place')

-- ------------------------------------------------------------------
-- A **deleted** file: git writes `+++ /dev/null`, so the new side names no
-- file and the bar used to read `/dev/null` with a generic file glyph. The
-- name survives on the `diff --git` command line -- the fall-back
-- M.parse_blocks now makes, and the sidebar always did -- and the filetype
-- icon gives way to the diff-removed one, since there is no file left for a
-- type to describe.
-- ------------------------------------------------------------------
local del_lines = {
  'diff --git a/backend/types/index.ts b/backend/types/index.ts',
  'deleted file mode 100644',
  'index 91cd78e..0000000',
  '--- a/backend/types/index.ts',
  '+++ /dev/null',
  '@@ -1,2 +0,0 @@',
  '-one',
  '-two',
}
local del_buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(del_buf, 0, -1, false, del_lines)
vim.bo[del_buf].filetype = 'git'
vim.wait(3000, function()
  local ok, blocks = pcall(Diff.parse_blocks, del_buf)
  return ok and #blocks == 1
end, 25)

local del_block = Diff.parse_blocks(del_buf)[1]
assert_eq(del_block.path, 'backend/types/index.ts', 'the deleted file keeps its name, not /dev/null')
assert_eq(del_block.deleted, true, 'and is flagged as a deletion')

require('lib.diff_filepath').render(del_buf)
local del_mark = vim.api.nvim_buf_get_extmarks(del_buf, ns, 0, -1, { details = true })[1]
assert_eq(del_mark[4].virt_text, {
  { EMPTY .. ' ', 'DiffFileBarUnviewed' },
  { Diff.deleted_icon .. ' ', 'DiffFileBarDeleted' },
  { 'backend/types/index.ts', 'DiffFileBarPath' },
  { ' -2', 'DiffFileBarDel' },
}, 'a deleted file: the removed icon in red, the real path, and the count')

-- The added side is a plain filetype icon: only deletions take the override,
-- and `--- /dev/null` must not be mistaken for one.
local add_lines = {
  'diff --git a/new.txt b/new.txt',
  'new file mode 100644',
  'index 0000000..91cd78e',
  '--- /dev/null',
  '+++ b/new.txt',
  '@@ -0,0 +1,2 @@',
  '+one',
  '+two',
}
local add_buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_buf_set_lines(add_buf, 0, -1, false, add_lines)
vim.bo[add_buf].filetype = 'git'
vim.wait(3000, function()
  local ok, blocks = pcall(Diff.parse_blocks, add_buf)
  return ok and #blocks == 1
end, 25)

local add_block = Diff.parse_blocks(add_buf)[1]
assert_eq(add_block.path, 'new.txt', 'an added file takes its name from the new side')
assert_eq(add_block.deleted, false, 'and is not a deletion')

print('OK: lib.diff_filepath header bars')
vim.cmd('qa!')
