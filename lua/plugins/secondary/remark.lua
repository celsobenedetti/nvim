return {
  {
    'smnatale/remark.nvim',
    opts = {},
    cmd = { 'RemarkComment', 'RemarkDone' },
    keys = {
      { '<leader>rc', ':RemarkComment<CR>', desc = 'remark: comment' },
      { '<leader>rd', ':RemarkDone<CR>', desc = 'remark: done' },
    },
  },
}
