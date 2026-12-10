return {
  {
    'smnatale/remark.nvim',
    cmd = { 'RemarkComment', 'RemarkDone' },
    keys = {
      { '<leader>rc', ':RemarkComment<CR>', desc = 'remark: comment' },
      { '<leader>rd', ':RemarkDone<CR>', desc = 'remark: done' },
    },
    config = function(_, opts)
      require('remark').setup(opts)

      -- Extend remark.nvim to resolve path/line from inside a `git` or
      -- `zdiff` diff buffer (see lib.remark_diff), instead of its own
      -- "not a file buffer" refusal. Patched at runtime rather than forked,
      -- same approach as tree-sitter-zdiff/ for zdiff.nvim's own buffer.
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

      -- A diff buffer's own lines don't correspond 1:1 with the resolved
      -- source file's lines, so tracking an extmark there would drift
      -- meaninglessly. Leave diff-buffer comments unattached; locations.lua's
      -- BufReadPost autocmd attaches them for live tracking once the real
      -- file is opened (matched by path, which remark_diff.capture already
      -- resolved to an absolute one).
      local original_attach = locations.attach
      locations.attach = function(comment, bufnr)
        local ft = vim.bo[bufnr].filetype
        if ft == 'git' or ft == 'zdiff' then
          return
        end
        return original_attach(comment, bufnr)
      end

      -- remark.session.add only keeps a fixed field set (no room for a `rev`
      -- extra), so fold it into the one field that is guaranteed to persist
      -- through storage, editing and every exporter: the comment text.
      local original_add = session.add
      session.add = function(fields)
        local comment = original_add(fields)
        if comment and fields.rev then
          comment.text = string.format('[%s] %s', fields.rev, comment.text)
        end
        return comment
      end
    end,
  },
}
