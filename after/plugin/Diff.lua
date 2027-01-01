--- `:Diff`: one tab, two views of the working tree — fugitive's `:Git`
--- summary on the left, the full `:Git diff` patch on the right.
--- Widths 1/3 and 2/3 of the screen (separator column excluded).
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
