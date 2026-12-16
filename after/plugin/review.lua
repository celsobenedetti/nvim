--- `:Review [number]`: PR review in a new tab, tab-named after the PR title —
--- the PR body as a throwaway markdown buffer (left 1/3) and `Zdiff
--- <baseRefName>` (working tree vs. the PR's base, right 2/3). Mirrors
--- `:Diff`'s split proportions (after/plugin/diff-split.lua).
---
--- `:Review`      -> `gh pr view` (PR of the current branch)
--- `:Review 123`  -> `gh pr view 123`
---
--- Diffing is local (`Zdiff` runs `git merge-base <base> HEAD` against the
--- working tree), so reviewing a PR by number still requires its branch
--- checked out.

local RATIO = 2.5

---@param pr { title: string, body: string|vim.NIL, baseRefName: string }
local function open_review(pr)
  vim.cmd.tabnew()
  lib.tab.set(pr.title, 0)

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'wipe'
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = 'markdown'
  local body = type(pr.body) == 'string' and pr.body or ''
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(body, '\n', { plain = true }))
  vim.bo[buf].modified = false
  vim.api.nvim_win_set_buf(0, buf)
  local body_win = vim.api.nvim_get_current_win()
  vim.api.nvim_set_option_value('number', false, { win = body_win })
  lib.markdown.set_reading_mode(true)

  vim.cmd('rightbelow vsplit')
  vim.cmd({ cmd = 'Zdiff', args = { pr.baseRefName } })

  vim.api.nvim_win_set_width(body_win, math.max(1, math.floor((vim.o.columns - 1) / RATIO)))
end

vim.api.nvim_create_user_command('Review', function(opts)
  local args = { 'gh', 'pr', 'view' }
  if opts.args ~= '' then
    table.insert(args, opts.args)
  end
  vim.list_extend(args, { '--json', 'title,body,baseRefName' })

  vim.system(args, { text = true }, function(result)
    vim.schedule(function()
      if result.code ~= 0 then
        Snacks.notify.error(vim.trim(result.stderr or ''), { title = 'Review' })
        return
      end
      local ok, pr = pcall(vim.json.decode, result.stdout)
      if not ok or type(pr) ~= 'table' then
        Snacks.notify.error('failed to parse `gh pr view` output', { title = 'Review' })
        return
      end
      open_review(pr)
    end)
  end)
end, {
  nargs = '?',
  desc = 'gh: review PR (current branch, or <number>) — diff + body in a new tab',
})
