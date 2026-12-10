-- Insert-mode <C-l>: typing `date` right before the cursor then <C-l>
-- replaces that keyword with the output of `date +%F` (e.g. 2025-06-08).
-- Anything else falls back to the <C-l> mapping that existed before this
-- plugin (mini.snippets: expand snippet / jump to next tabstop).
local function expand_date()
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local line = vim.api.nvim_get_current_line()
  -- in insert mode `col` is the byte offset of the char under the cursor, so
  -- the bytes already typed end at `col`.
  local typed = line:sub(1, col)
  if typed:sub(-4) ~= 'date' then
    return false
  end
  -- whole keyword only: do not touch `updated`
  if typed:sub(-5, -5):match('[%w_]') then
    return false
  end
  local out = vim.fn.system({ 'date', '+%F' })
  if vim.v.shell_error ~= 0 then
    return false
  end
  out = out:gsub('%s+$', '')
  vim.api.nvim_buf_set_text(0, row - 1, col - 4, row - 1, col, { out })
  vim.api.nvim_win_set_cursor(0, { row, col - 4 + #out })
  return true
end

-- captured before overriding so the old mapping stays reachable
local previous = vim.fn.maparg('<C-l>', 'i', false, true)

vim.keymap.set('i', '<C-l>', function()
  if expand_date() then
    return
  end
  if previous.callback then
    previous.callback()
  elseif previous.rhs and previous.rhs ~= '' then
    local keys = vim.api.nvim_replace_termcodes(previous.rhs, true, false, true)
    vim.api.nvim_feedkeys(keys, 'n', false)
  end
end, { desc = 'date: expand `date` to today (date +%F)' })
