--- @class LibRemarkDiff
--- Lets `:RemarkComment` (remark.nvim) resolve a real `path`/line from inside
--- a diff buffer instead of refusing to comment there. Two diff filetypes are
--- supported: `git` (fugitive `:Git diff`/`:Git show` patch buffers, as used
--- by this repo's `:DiffView`/`:DiffQf`) and `zdiff` (martindur/zdiff.nvim).
---
--- Wired into remark.nvim from lua/plugins/secondary/remark.lua, which
--- monkey-patches remark.locations.capture/attach and remark.session.add to
--- call into M.capture below -- no vendor file is modified.
---
--- TODO: consider upstreaming this to smnatale/remark.nvim itself (e.g. a
--- `locations.capture` extension point keyed by filetype, so plugins like
--- this can register a resolver instead of monkey-patching), so other users
--- of remark.nvim + diff/review buffers don't need their own copy of this.
local M = {}

---Shorten a revision to its commit sha (`git rev-parse --short`), so a
---branch/tag name becomes the exact snapshot a remark was made against. Falls
---back to the input unchanged when git can't resolve it.
---@param rev string
---@param root? string
---@return string
M.short_sha = function(rev, root)
  local result = vim.system({ 'git', '-C', root or vim.fn.getcwd(), 'rev-parse', '--short', rev }):wait()
  if result.code ~= 0 then
    return rev
  end
  return vim.trim(result.stdout or rev)
end

---Resolve `path` (as a patch/zdiff buffer spells it, root-relative) against
---the work-tree root, same assumption lib.Diff.open_file already makes.
---@param path string
---@param root? string
---@return string
local function abs_path(path, root)
  if vim.startswith(path, '/') then
    return path
  end
  return root and (root .. '/' .. path) or path
end

---The revision a `git` patch buffer was built from, as a short label, or nil
---when it's the working tree / index (no revision to disambiguate from
---HEAD). Read from fugitive's own job result, so it reflects exactly what
---`:Diff`/`:DiffView` ran.
---@param bufnr integer
---@return string?
local function git_revision(bufnr)
  local ok, result = pcall(vim.fn['fugitive#Result'], bufnr)
  if not ok or not result or not result.args or #result.args == 0 then
    return nil
  end
  local args = result.args
  if args[1] == 'show' then
    return args[2] and M.short_sha(args[2])
  end
  if args[1] ~= 'diff' then
    return nil
  end
  if args[2] == '--cached' then
    return 'staged'
  end
  local revs = {}
  for i = 2, #args do
    if args[i] ~= '-p' then
      revs[#revs + 1] = args[i]
    end
  end
  if #revs == 0 then
    return nil -- plain working-tree diff
  end
  if #revs == 1 then
    -- a single arg can be a `rev1..rev2` / `rev1...rev2` range (see
    -- lib.Diff's patch_tab), not one revision
    local a, b = revs[1]:match('^(.-)%.%.%.?(.+)$')
    if a and b then
      return M.short_sha(a ~= '' and a or 'HEAD') .. '..' .. M.short_sha(b)
    end
    return M.short_sha(revs[1])
  end
  return M.short_sha(revs[1]) .. '..' .. M.short_sha(revs[2])
end

---@param bufnr integer git patch buffer
---@param line1? integer 1-based, nil for a file-level comment
---@param line2? integer 1-based, defaults to line1
---@return table? loc {path, start_line?, end_line?, rev?}
---@return string? err
M.capture_git = function(bufnr, line1, line2)
  local Diff = require('lib.Diff')
  local root = require('lib.git').root(vim.fn.getcwd())
  local rev = git_revision(bufnr)

  if not line1 then
    local path = Diff.cursor_block_path(bufnr)
    if not path then
      return nil, 'not inside a diff section'
    end
    return { path = abs_path(path, root), rev = rev }
  end

  line2 = line2 or line1
  local path1, start_line = Diff.file_location(bufnr, line1)
  local path2, end_line = Diff.file_location(bufnr, line2)
  if not path1 then
    return nil, 'not inside a diff section'
  end
  if path1 ~= path2 then
    return nil, 'selection crosses multiple files'
  end
  if start_line > end_line then
    start_line, end_line = end_line, start_line
  end
  return { path = abs_path(path1, root), start_line = start_line, end_line = end_line, rev = rev }
end

---The live zdiff.nvim Session backing `bufnr`, or nil. `_sessions` is the one
---(underscore-prefixed, quasi-private) way zdiff.nvim exposes its registry;
---there's no public "resolve this line" API to call instead.
---@param bufnr integer
---@return table?
local function zdiff_session(bufnr)
  local ok, zdiff = pcall(require, 'zdiff')
  if not ok then
    return nil
  end
  for _, session in pairs(zdiff._sessions or {}) do
    if session.buf == bufnr then
      return session
    end
  end
end

---zdiff always diffs some base against the *working tree*, so its lines are
---already live file lines; `base ~= ""` means that base isn't HEAD itself
---(zdiff.git.comparison_target merge-bases it), worth noting even though the
---line content is still current.
---@param session table zdiff Session
---@return string?
local function zdiff_revision(session)
  local base = session.model.base
  if base == nil or base == '' then
    return nil
  end
  local target = session.model.target
  if not target then
    return 'vs ' .. base
  end
  return 'vs ' .. base .. ' (merge-base ' .. M.short_sha(target, session.model.root) .. ')'
end

---@param bufnr integer zdiff buffer
---@param line1? integer 1-based, nil for a file-level comment
---@param line2? integer 1-based, defaults to line1
---@return table? loc {path, start_line?, end_line?, rev?}
---@return string? err
M.capture_zdiff = function(bufnr, line1, line2)
  local session = zdiff_session(bufnr)
  if not session or not session.rendered then
    return nil, 'zdiff session not found'
  end
  local root = vim.b[bufnr].zdiff and vim.b[bufnr].zdiff.root
  if not root then
    return nil, 'zdiff buffer missing its root'
  end
  local rev = zdiff_revision(session)

  if not line1 then
    local cur = vim.api.nvim_win_get_cursor(0)[1]
    local file_index = session.rendered.file_at_line[cur]
    local file = file_index and session.model.files[file_index]
    if not file then
      return nil, 'not on a file line'
    end
    return { path = root .. '/' .. file.path, rev = rev }
  end

  line2 = line2 or line1
  local source1 = session.rendered.sources[line1]
  local source2 = session.rendered.sources[line2]
  if not source1 or not source2 then
    return nil, 'not on a file or diff line'
  end
  if source1.path ~= source2.path then
    return nil, 'selection crosses multiple files'
  end
  if source1.deleted or source2.deleted then
    return nil, 'selected line was deleted, nothing to comment on in the working tree'
  end
  local start_line, end_line = source1.line, source2.line
  if start_line > end_line then
    start_line, end_line = end_line, start_line
  end
  return { path = root .. '/' .. source1.path, start_line = start_line, end_line = end_line, rev = rev }
end

---Dispatch on the buffer's filetype. `handled=false` means this isn't a diff
---buffer M knows about, so the caller should fall through to remark.nvim's
---own capture.
---@param bufnr integer
---@param line1? integer
---@param line2? integer
---@return table? loc
---@return string? err
---@return boolean handled
M.capture = function(bufnr, line1, line2)
  local ft = vim.bo[bufnr].filetype
  if ft == 'git' then
    local loc, err = M.capture_git(bufnr, line1, line2)
    return loc, err, true
  elseif ft == 'zdiff' then
    local loc, err = M.capture_zdiff(bufnr, line1, line2)
    return loc, err, true
  end
  return nil, nil, false
end

return M
