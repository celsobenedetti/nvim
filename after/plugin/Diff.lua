--- `:Diff`: one tab, two views of the working tree — fugitive's `:Git`
--- summary on the left, the full `:Git diff` patch on the right.
--- Widths 1/3 and 2/3 of the screen (separator column excluded).
---
--- Both panes keep themselves current (see the FugitivePager hook below):
--- fugitive refreshes its own status buffer, and lib.Diff.attach_refresh does
--- the same for the patch — stage a file on the left and it leaves the right
--- (docs/diff-refresh.md).
---

-- Git fugitive summary ocupies 1/RATIO of the screen on the left
local RATIO = 3

vim.api.nvim_create_user_command('Diff', function()
  -- `:tab Git` puts the summary in a fresh tab; `rightbelow` pins the patch
  -- split to its right whatever 'splitright' is set to.
  vim.cmd('tab Git')
  local git_win = vim.api.nvim_get_current_win()
  vim.api.nvim_set_option_value('number', false, { win = git_win })
  vim.cmd('rightbelow vsplit')
  -- ++curwin: fugitive's `:Git diff` always :splits a temp file for its
  -- pager-style buffer; ++curwin edits it in this window instead of
  -- leaving a stray extra split behind.
  vim.cmd('Git ++curwin diff')
  vim.api.nvim_set_option_value('number', false, { win = vim.api.nvim_get_current_win() })

  vim.api.nvim_win_set_width(git_win, math.max(1, math.floor((vim.o.columns - 1) / RATIO)))
end, { desc = 'git: fugitive status (left) + full diff patch (right) in a new tab' })

--- Auto-refresh every fugitive patch buffer whose diff can actually change,
--- not just the one `:Diff` opens: `User FugitivePager` is fugitive's own
--- "a pager buffer just finished loading" signal (it fires once per `:Git
--- diff`/`show`/`log` buffer, with the job done and its args readable, and
--- never for the status buffer). lib.Diff.attach_refresh declines the ones
--- that name fixed commits, so `:Review`, a bare `:Git diff` and `:Diff`'s
--- own pane all behave the same way without any of them asking.
vim.api.nvim_create_autocmd('User', {
  pattern = 'FugitivePager',
  group = vim.api.nvim_create_augroup('diff.pager.refresh', { clear = true }),
  -- `require`, not the global `lib`: this runs from inside fugitive's
  -- BufReadPost, which is reachable before (or without) the config that sets
  -- that global up.
  callback = function(ev)
    require('lib.Diff').attach_refresh(ev.buf)
  end,
})
