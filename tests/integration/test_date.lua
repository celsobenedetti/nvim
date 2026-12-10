-- Integration test (real nvim, headless) for after/plugin/date.lua.
--
-- Insert-mode <C-l> expands a `date` / `time` keyword typed before the cursor
-- into `date +%F` / `date +%H:%M`; every other use delegates to the <C-l>
-- mapping that existed when the plugin loaded (mini.snippets expands a snippet
-- there).
--
-- Run via `make test-integration` (nvim --headless -u NONE -l).

local cwd = vim.fn.getcwd()
vim.opt.rtp:prepend(cwd)
vim.opt.rtp:append(vim.fn.expand('~/.local/share/nvim/lazy/mini.snippets'))

local function assert_eq(got, want, msg)
  if vim.inspect(got) ~= vim.inspect(want) then
    error(string.format('%s: got %s, want %s', msg or 'assert', vim.inspect(got), vim.inspect(want)))
  end
end

-- stand-in for the real config: mini.snippets owns <C-l> before our plugin loads
require('mini.snippets').setup({
  snippets = { { prefix = 'fn', body = 'foo' } },
  mappings = { expand = '<C-l>', jump_next = '<C-l>', jump_prev = '<C-h>', stop = '<esc>' },
})

vim.cmd('luafile after/plugin/date.lua')

local function type_and_read(input)
  vim.api.nvim_buf_set_lines(0, 0, -1, true, { '' })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('i' .. input, true, false, true), 'x', false)
  vim.cmd('stopinsert')
  return vim.api.nvim_get_current_line()
end

local today = vim.fn.system({ 'date', '+%F' }):gsub('%s+$', '')
-- compute the expected time right before typing, minute may roll over otherwise
local function now_hhmm()
  return vim.fn.system({ 'date', '+%H:%M' }):gsub('%s+$', '')
end

-- date keyword expands
assert_eq(type_and_read('date<C-l>'), today, '`date` expands')
-- time keyword expands to HH:MM
assert_eq(type_and_read('time<C-l>'), now_hhmm(), '`time` expands')
-- day keyword expands to `Wednesday, 09 of September 2026`
assert_eq(type_and_read('day<C-l>'), vim.fn.system({ 'date', '+%A, %d of %B %Y' }):gsub('%s+$', ''), '`day` expands')
-- same at the end of existing text, cursor continues after the result
vim.api.nvim_buf_set_lines(0, 0, -1, true, { 'x ' })
vim.api.nvim_win_set_cursor(0, { 1, 2 })
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('adate<C-l>!<esc>', true, false, true), 'x', false)
assert_eq(vim.api.nvim_get_current_line(), 'x ' .. today .. '!', 'expansion keeps typing after result')

-- not a whole keyword / not `date`: untouched, falls through to mini.snippets
assert_eq(type_and_read('updated<C-l>'), 'updated', '`updated` untouched')
assert_eq(type_and_read('da<C-l>'), 'da', 'shorter word untouched')
assert_eq(type_and_read('times<C-l>'), 'times', '`times` untouched')
assert_eq(type_and_read('days<C-l>'), 'days', '`days` untouched')

-- non-date text delegates to the previous <C-l> mapping (snippet expand)
assert_eq(type_and_read('fn<C-l>'), 'foo', 'falls back to snippet expand')

print('OK tests/integration/test_date.lua')
