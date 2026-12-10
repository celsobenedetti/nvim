-- Insert-mode <C-l>: typing one of these keywords right before the cursor
-- then <C-l> replaces it with the current date/time:
--   `date` -> `date +%F`                  (2025-06-08)
--   `time` -> `date +%H:%M`               (13:45)
--   `day`  -> `date +'%A, %d of %B %Y'`   (Wednesday, 09 of September 2026)
-- Anything else falls back to the <C-l> mapping that existed before this
-- plugin (mini.snippets: expand snippet / jump to next tabstop).
local keywords = {
  date = { 'date', '+%F' },
  time = { 'date', '+%H:%M' },
  day = { 'date', '+%A, %d of %B %Y' },
}

local function expand_keyword()
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local line = vim.api.nvim_get_current_line()
  -- in insert mode `col` is the byte offset of the char under the cursor, so
  -- the bytes already typed end at `col`.
  local typed = line:sub(1, col)
  local keyword, cmd
  for word, spec in pairs(keywords) do
    if typed:sub(-#word) == word then
      -- whole keyword only: do not touch `updated`
      if not typed:sub(-#word - 1, -#word - 1):match('[%w_]') then
        keyword, cmd = word, spec
      end
    end
  end
  if not keyword then
    return false
  end
  local out = vim.fn.system(cmd)
  if vim.v.shell_error ~= 0 then
    return false
  end
  out = out:gsub('%s+$', '')
  local from = col - #keyword
  vim.api.nvim_buf_set_text(0, row - 1, from, row - 1, col, { out })
  vim.api.nvim_win_set_cursor(0, { row, from + #out })
  return true
end

-- captured before overriding so the old mapping stays reachable
local previous = vim.fn.maparg('<C-l>', 'i', false, true)

vim.keymap.set('i', '<C-l>', function()
  if expand_keyword() then
    return
  end
  if previous.callback then
    previous.callback()
  elseif previous.rhs and previous.rhs ~= '' then
    local keys = vim.api.nvim_replace_termcodes(previous.rhs, true, false, true)
    vim.api.nvim_feedkeys(keys, 'n', false)
  end
end, { desc = 'date/time: expand `date`/`time` keyword' })
