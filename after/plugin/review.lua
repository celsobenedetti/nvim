--- `:Review [number]`: PR review in a new tab, tab-named after the PR title —
--- the PR body as a throwaway markdown buffer (left 1/3) and a fugitive
--- `Git diff -p <baseRefOid>...<headRefOid>` (right 2/3). Mirrors `:Diff`'s
--- split proportions (after/plugin/diff-split.lua).
---
--- `:Review`      -> `gh pr view` (PR of the current branch)
--- `:Review 123`  -> `gh pr view 123`
---
--- Diffing is a pure ref-to-ref comparison on commit SHAs
--- (`baseRefOid...headRefOid`, fetched fresh beforehand) — independent of
--- whatever branch happens to be checked out locally, and still resolvable
--- once a merged PR's branch is deleted upstream.

local RATIO = 2.5

---@param pr { title: string, body: string|vim.NIL, baseRefOid: string, headRefOid: string, baseRefName: string, headRefName: string }
local function open_review(pr)
  vim.cmd.tabnew()
  lib.tab.set(pr.title, 0)

  local body = type(pr.body) == 'string' and pr.body or ''
  local path = vim.fn.tempname() .. '.md'
  vim.fn.writefile(vim.split(body, '\n', { plain = true }), path)
  vim.cmd.edit(vim.fn.fnameescape(path))
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].bufhidden = 'wipe'
  vim.api.nvim_create_autocmd('BufWipeout', { buffer = buf, once = true, callback = function() vim.fn.delete(path) end })
  local body_win = vim.api.nvim_get_current_win()
  vim.api.nvim_set_option_value('number', false, { win = body_win })
  lib.markdown.set_reading_mode(true)

  vim.cmd('rightbelow vsplit')
  -- ++curwin: fugitive's `:Git diff` always :splits a temp file for its
  -- pager-style buffer; ++curwin edits it in this window instead of
  -- leaving a stray extra split behind.
  vim.cmd('Git ++curwin diff -p ' .. pr.baseRefOid .. '...' .. pr.headRefOid)
  local diff_win = vim.api.nvim_get_current_win()
  vim.api.nvim_set_option_value('number', false, { win = diff_win })
  -- after/plugin/winbar.lua's `git` special filetype reads this to show
  -- branch names instead of the SHA range actually diffed.
  vim.b[vim.api.nvim_win_get_buf(diff_win)].git_diff_label = pr.baseRefName .. '...' .. pr.headRefName

  vim.api.nvim_win_set_width(body_win, math.max(1, math.floor((vim.o.columns - 1) / RATIO)))
end

vim.api.nvim_create_user_command('Review', function(opts)
  local args = { 'gh', 'pr', 'view' }
  if opts.args ~= '' then
    table.insert(args, opts.args)
  end
  vim.list_extend(args, { '--json', 'title,body,baseRefOid,headRefOid,baseRefName,headRefName' })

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

      -- Fetch both SHAs directly: no branch name involved, so this still
      -- resolves once a merged PR's branch is deleted upstream (GitHub
      -- allows fetching any reachable commit by SHA).
      vim.system({ 'git', 'fetch', 'origin', pr.baseRefOid, pr.headRefOid }, { text = true }, function(fetch_result)
        vim.schedule(function()
          if fetch_result.code ~= 0 then
            Snacks.notify.warn(vim.trim(fetch_result.stderr or ''), { title = 'Review: fetch' })
          end
          open_review(pr)
        end)
      end)
    end)
  end)
end, {
  nargs = '?',
  desc = 'gh: review PR (current branch, or <number>) — diff + body in a new tab',
})
