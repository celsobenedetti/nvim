--- @class LibDiffSyntax
--- Best-effort real-language syntax foreground for hunk body lines in
--- fugitive patch buffers (`filetype=git`), layered on top of the `diff`
--- grammar's own flat `@diff.plus`/`@diff.minus` wash (diff/highlights.scm;
--- bg-only in every colorscheme this config runs). Each hunk's old/new side
--- is reconstructed as a throwaway source fragment, in the changed file's own
--- language, and parsed standalone with `vim.treesitter.get_string_parser`;
--- its `highlights` query captures are mapped back onto the real buffer rows
--- as `@capture.lang` extmarks -- the same group names the language's own
--- buffer would use, so they pick up the active colorscheme's real syntax fg
--- for free, with no bg of their own to fight the diff wash underneath.
---
--- Ported from martindur/zdiff.nvim's lua/zdiff/syntax.lua (same technique,
--- for its own non-treesitter-git buffers): this module supplies the
--- git-diff-grammar row bookkeeping (lib.Diff.hunk_rows) that stands in for
--- zdiff's own patch model.
local M = {}

local Diff = require('lib.Diff')
local ns = vim.api.nvim_create_namespace('nvim.diff_syntax')

--- Keep synchronous parsing bounded so an unusually large patch degrades to
--- the plain diff wash instead of stalling a replan.
local MAX_PARSE_BYTES = 256 * 1024

---@param path string
---@return string? lang
local function language_for_path(path)
  local filetype = vim.filetype.match({ filename = path })
  return filetype and vim.treesitter.language.get_lang(filetype) or nil
end

---A hunk row's text, the leading diff marker (` `/`+`/`-`, always one byte)
---stripped.
---@param bufnr number
---@param row number 0-based
---@return string
local function line_text(bufnr, row)
  return (vim.api.nvim_buf_get_lines(bufnr, row, row + 1, false)[1] or ''):sub(2)
end

---Reconstruct a hunk's old and new sides as separate source fragments: old
---keeps context + deletions, new keeps context + additions. Only the
---deletion's own rows map back for the old side (`false` otherwise) -- a
---context row is highlighted once, via the new side, so the two fragments
---never paint over each other.
---@param bufnr number
---@param rows table[] from Diff.hunk_rows
---@return string[] old_lines
---@return (number|false)[] old_rows
---@return string[] new_lines
---@return number[] new_rows
---@return number bytes
local function build_fragments(bufnr, rows)
  local old_lines, old_rows, new_lines, new_rows = {}, {}, {}, {}
  local bytes = 0
  for _, r in ipairs(rows) do
    local text = line_text(bufnr, r.row)
    if r.kind ~= 'addition' then
      old_lines[#old_lines + 1] = text
      old_rows[#old_rows + 1] = r.kind == 'deletion' and r.row or false
      bytes = bytes + #text + 1
    end
    if r.kind ~= 'deletion' then
      new_lines[#new_lines + 1] = text
      new_rows[#new_rows + 1] = r.row
      bytes = bytes + #text + 1
    end
  end
  return old_lines, old_rows, new_lines, new_rows, bytes
end

---Parse one fragment and append its captures to `marks`, translated from
---fragment-local rows back onto real buffer rows via `rows` (a fragment row
---mapping to `false` -- the old side's context lines -- is dropped).
---@param lines string[]
---@param rows (number|false)[]
---@param lang string
---@param marks table[]
local function parse_fragment(lines, rows, lang, marks)
  if #lines == 0 then
    return
  end
  local source = table.concat(lines, '\n') .. '\n'
  local ok, parser = pcall(vim.treesitter.get_string_parser, source, lang)
  if not ok or not parser then
    return
  end
  if not pcall(parser.parse, parser, true) then
    return
  end
  pcall(parser.for_each_tree, parser, function(tree, language_tree)
    local lang_name = language_tree:lang()
    local qok, query = pcall(vim.treesitter.query.get, lang_name, 'highlights')
    if not qok or not query then
      return
    end
    pcall(function()
      for id, node in query:iter_captures(tree:root(), source) do
        local capture = query.captures[id]
        if capture and not vim.startswith(capture, '_') then
          local start_row, start_col, end_row, end_col = node:range()
          local last_row = end_col == 0 and end_row - 1 or end_row
          for source_row = start_row, last_row do
            local buf_row = rows[source_row + 1]
            if buf_row then
              -- +1 on both: the fragment line dropped the row's leading
              -- diff marker byte (line_text), so fragment column 0 is real
              -- buffer column 1.
              marks[#marks + 1] = {
                row = buf_row,
                col = (source_row == start_row and start_col or 0) + 1,
                end_col = (source_row == end_row and end_col or #lines[source_row + 1]) + 1,
                group = '@' .. capture .. '.' .. lang_name,
              }
            end
          end
        end
      end
    end)
  end)
end

---Clear and re-paint the syntax overlay for a `filetype=git` buffer.
---@param bufnr integer
M.render = function(bufnr)
  bufnr = bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr
  if not vim.api.nvim_buf_is_valid(bufnr) or vim.bo[bufnr].filetype ~= 'git' then
    return
  end

  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)

  local ok, files = pcall(Diff.hunk_rows, bufnr)
  if not ok then
    return
  end

  local marks = {}
  local parsed_bytes = 0
  for _, file in ipairs(files) do
    local lang = language_for_path(file.path)
    if lang then
      for _, rows in ipairs(file.hunks) do
        local old_lines, old_rows, new_lines, new_rows, bytes = build_fragments(bufnr, rows)
        if parsed_bytes + bytes <= MAX_PARSE_BYTES then
          parsed_bytes = parsed_bytes + bytes
          -- New side first: a context row maps there, never on the old
          -- side, so parse order can't change which fragment paints it.
          parse_fragment(new_lines, new_rows, lang, marks)
          parse_fragment(old_lines, old_rows, lang, marks)
        end
      end
    end
  end

  for _, m in ipairs(marks) do
    pcall(vim.api.nvim_buf_set_extmark, bufnr, ns, m.row, m.col, {
      end_col = m.end_col,
      hl_group = m.group,
      strict = false,
    })
  end
end

return M
