-- Integration test (real nvim, headless): the TabNew git-naming autocmd
-- (after/plugin/autocmds.lua) must not overwrite a tab that was explicitly
-- named while its scheduled callback was pending -- the `:Review` race:
-- `tabnew()` queues the callback, then :Review names the tab with the PR title
-- and opens a `filetype=git` diff in it before the callback runs.
--
-- Run via `make test-integration` (nvim --headless -u NONE -l).

local cwd = vim.fn.getcwd()
vim.opt.rtp:prepend(cwd)
package.path = cwd .. '/lua/?.lua;' .. package.path

local function assert_eq(got, want, msg)
  if vim.inspect(got) ~= vim.inspect(want) then
    error(string.format('%s: got %s, want %s', msg or 'assert', vim.inspect(got), vim.inspect(want)))
  end
end

_G.state = {}
_G.config = {
  icons = { git = { git = '' } },
  filetypes = { close_with_q = {} },
  tabs = { notes = 'notes-tab' },
}
local tab = require('lib.tab')
_G.lib = {
  tab = tab,
  cmd = {
    get_last_command = function()
      return 'Git'
    end,
  },
  overseer = {
    get_active_tasks = function()
      return {}
    end,
  },
}

dofile('after/plugin/autocmds.lua')

-- Explicit name set before the scheduled TabNew callback runs, followed by a
-- git buffer in the new tab.
vim.cmd.tabnew()
local pr_tab = vim.api.nvim_get_current_tabpage()
tab.set('PR #123: title', 0)
local buf = vim.api.nvim_create_buf(false, true)
vim.api.nvim_win_set_buf(0, buf)
vim.bo[buf].filetype = 'git'
vim.wait(150)
assert_eq(tab.get_name(pr_tab), 'PR #123: title', 'explicit PR tab name survives the TabNew git naming callback')
assert_eq(tab.get_name(pr_tab) ~= 'git status', true, 'not overwritten by default git status name')

-- Unnamed git tab still gets named by the callback.
vim.cmd.tabnew()
local git_tab = vim.api.nvim_get_current_tabpage()
local buf2 = vim.api.nvim_create_buf(false, true)
vim.api.nvim_win_set_buf(0, buf2)
vim.bo[buf2].filetype = 'git'
vim.wait(150)
assert_eq(tab.get_name(git_tab), 'git status', 'unnamed git tab still gets the default status name')

print('OK: TabNew git naming respects explicit names')
vim.cmd('qa!')
