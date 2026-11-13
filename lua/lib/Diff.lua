--- Diff: simple git viewer on top of fugitive.
--- A dedicated tab shows the fugitive raw-output buffer (`filetype=git`)
--- for the requested diff; a quickfix list below has one entry per affected
--- file, pointing at the file's `diff --git` header (the treesitter `block`
--- start) inside the buffer. A buffer-local <CR> in the quickfix window
--- jumps the top window to that line — native nvim <CR> would split a new
--- window instead, because fugitive's `Git` output buffers are
--- `buftype=nowrite` and the native jump only reuses windows whose buffer
--- is a "normal" buffer (see M.install_qf_jump).
---
--- The per-file sections are located with the `diff` treesitter grammar,
--- which after/plugin/autocmds.lua aliases onto the `git` filetype fugitive
--- hardcodes on its patch buffers (:Git diff / :Git show).
---
--- The no-arg form is the unstaged working tree, which git will not report
--- untracked files for: lib builds that patch itself (working_tree_patch),
--- intent-to-adding the untracked paths in a throwaway copy of the index, and
--- puts it in a scratch `filetype=git` buffer of the same shape fugitive's
--- would be. Everything downstream — tree, quickfix, staging — sees the same
--- kind of buffer either way.
---@class LibDiff
local M = {}

--- Query for per-file blocks: capture the `block` node (starts at the
--- `diff --git` line), the `+++ b/x` filename (`new_file`), and the
--- filenames in the `diff --git` command line (the grammar folds both
--- paths into one `filename` node; the `b/` side is its last token).
--- Parsed once; independent of the parser being installed.
local BLOCK_QUERY =
  vim.treesitter.query.parse('diff', '(block (command (filename) @file) (new_file (filename) @new)?) @block')

--- Per-hunk +/- content lines, for per-file change summaries. `addition` /
--- `deletion` are the `+`/`-` body lines (headers, `@@` locations, and
--- context lines are other node types). Two patterns so hunks that contain
--- only additions or only deletions still count.
local STATS_QUERY = vim.treesitter.query.parse(
  'diff',
  [[
(changes (addition) @add)
(changes (deletion) @del)
]]
)

-- `query.captures` is an id -> name list; build the name -> id map for
-- `iter_matches`/`iter_captures` results (ids are per-query).
local CAPTURE_IDS = {}
for _, q in ipairs({ BLOCK_QUERY, STATS_QUERY }) do
  for id, name in ipairs(q.captures) do
    CAPTURE_IDS[name] = id
  end
end

---Start row of the `block` a node belongs to, or nil.
---@param node TSNode
---@return integer?
local function block_start(node)
  local p = node:parent()
  while p do
    if p:type() == 'block' then
      return p:start()
    end
    p = p:parent()
  end
  return nil
end

---Per-block +/- line counts, keyed by block start row (0-based). Blocks
---without hunks (binary, rename, pure metadata) have no entry.
---@param root TSNode
---@param bufnr number
---@return table<integer, {adds:integer, dels:integer}>
local function block_stats(root, bufnr)
  local stats = {}
  local add_cap, del_cap = CAPTURE_IDS.add, CAPTURE_IDS.del
  for id, node in STATS_QUERY:iter_captures(root, bufnr, 0, -1) do
    local sr = block_start(node)
    if sr then
      local s = stats[sr] or { adds = 0, dels = 0 }
      if id == add_cap then
        s.adds = s.adds + 1
      else
        s.dels = s.dels + 1
      end
      stats[sr] = s
    end
  end
  return stats
end

local has_icons, mini_icons = pcall(require, 'mini.icons')

---Filetype glyph and its highlight for a path ('' / nil when mini.icons is
---unavailable).
---@param path string
---@return string glyph
---@return string? hl
local function file_icon(path)
  if not has_icons then
    return '', nil
  end
  local glyph, hl = mini_icons.get('file', path)
  return glyph or '', hl
end

---Delta-style change summary: `+N -M`, zero sides omitted.
---@param adds integer
---@param dels integer
---@return string
local function summary_text(adds, dels)
  local s = ''
  if adds > 0 then
    s = s .. ' +' .. adds
  end
  if dels > 0 then
    s = s .. ' -' .. dels
  end
  return s
end

---New path from a filename node: strip the standard git prefix
---(`a/`, `b/`, `i/`, `w/` — git >= 2.50 uses `i/`/`w/` for index/worktree
---diffs), tolerating git's C-style quoting of paths with special
---characters (`"b/foo bar.txt"`).
---@param node TSNode
---@param bufnr number
---@return string
local function new_path(node, bufnr)
  local text = vim.treesitter.get_node_text(node, bufnr)
  -- command-line fallback: `i/x w/x` is one node; the new path is the last token
  text = text:match('(%S+)$') or text
  return text:gsub('^"', ''):gsub('^[abiw]/', ''):gsub('"$', '')
end

---Parse per-file blocks from a fugitive patch buffer: one entry per
---treesitter `block`, with its 0-based header row, new path, mini.icons
---glyph + hl, and the `+N -M` change summary. Shared by the quickfix list
---(M.parse_items) and the inline filepath bars (lib.diff_filepath).
---@param bufnr number
---@return table[] blocks {row, lnum, path, icon, icon_hl, adds, dels, summary}
M.parse_blocks = function(bufnr)
  local tree = vim.treesitter.get_parser(bufnr):parse()[1]
  local root = tree:root()

  -- Per-block +/- line counts, keyed by block start row.
  local stats = block_stats(root, bufnr)

  local blocks = {}
  local block_cap, file_cap, new_cap = CAPTURE_IDS.block, CAPTURE_IDS.file, CAPTURE_IDS.new
  for _, match in BLOCK_QUERY:iter_matches(root, bufnr, 0, -1) do
    local block = match[block_cap] and match[block_cap][1]
    if block then
      -- `+++ b/x` when present (cleanest); otherwise the last command filename
      local name_node = (match[new_cap] and match[new_cap][1]) or (match[file_cap] and match[file_cap][1])
      local path = name_node and new_path(name_node, bufnr) or ''
      local icon, icon_hl = file_icon(path)
      local s = stats[block:start()]
      local adds = s and s.adds or 0
      local dels = s and s.dels or 0
      blocks[#blocks + 1] = {
        row = block:start(),
        lnum = block:range() + 1,
        path = path,
        icon = icon,
        icon_hl = icon_hl,
        adds = adds,
        dels = dels,
        summary = summary_text(adds, dels),
      }
    end
  end

  return blocks
end

---Collect quickfix items from a fugitive patch buffer: one entry per
---treesitter `block`, `lnum` = the block's header line. `text` is a
---tabular row rendered by M.qf_line (`'quickfixtextfunc'`, which replaces
---the native `file|lnum|text` format — including its leading-whitespace
---stripping): right-aligned lnum column, mini.icons glyph + path padded to
---the widest label, and the `+N -M` summary. Binary/rename sections
---without hunks show just the padded path.
---@param bufnr number
---@return table[] items quickfix items {bufnr, lnum, text}
M.parse_items = function(bufnr)
  -- Collect rows first so the text can be padded to the widest lnum/label.
  local rows = {}
  for _, b in ipairs(M.parse_blocks(bufnr)) do
    rows[#rows + 1] = {
      lnum = b.lnum,
      label = b.icon ~= '' and (b.icon .. ' ' .. b.path) or b.path,
      summary = b.summary,
    }
  end

  local max_lnum_w, max_label_w = 0, 0
  for _, r in ipairs(rows) do
    max_lnum_w = math.max(max_lnum_w, vim.fn.strwidth(tostring(r.lnum)))
    max_label_w = math.max(max_label_w, vim.fn.strwidth(r.label))
  end

  local items = {}
  for _, r in ipairs(rows) do
    local text = string.rep(' ', max_lnum_w - vim.fn.strwidth(tostring(r.lnum)))
      .. r.lnum
      .. ' '
      .. r.label
      .. string.rep(' ', max_label_w - vim.fn.strwidth(r.label) + 1)
      .. r.summary
    items[#items + 1] = { bufnr = bufnr, lnum = r.lnum, text = text }
  end
  return items
end

---`'quickfixtextfunc'` renderer for `:Diff` lists: return each entry's
---precomputed text verbatim. Replacing the native `file|lnum|text` format
---keeps the leading padding (native rendering runs `skipwhite()` on the
---text) and drops the fugitive temp-file path from the display. The jump
---target is unaffected — `bufnr`/`lnum` drive that.
---@param info table {id, start_idx, end_idx}
---@return string[]
M.qf_line = function(info)
  local items = vim.fn.getqflist({ id = info.id, items = 1 }).items or {}
  local lines = {}
  for idx = info.start_idx, info.end_idx do
    lines[#lines + 1] = items[idx] and items[idx].text or ''
  end
  return lines
end

--- Winbar texts for `:Diff` quickfix lists, keyed by qf list id. Looked up
--- at render time by after/plugin/winbar.lua's get_winbar() using the
--- current list id, so the bar is self-cleaning: a new list (:grep, another
--- :Diff) has a new id and simply doesn't match. Old ids stay valid on the
--- quickfix stack (each setqflist pushes), so `:colder` back to a previous
--- :Diff list keeps its bar. Entries are short strings; a session's worth
--- of :Diff calls costs a few KB.
local winbars = {}

---Record the winbar text for a quickfix list (called by M.open).
---@param qfid integer
---@param text string
M.record_winbar = function(qfid, text)
  winbars[qfid] = text
end

---Winbar text for a quickfix list, or nil when this module didn't create
---the list (grep, fugitive Gclog, … render their own or nothing).
---@param qfid integer
---@return string?
M.winbar_text = function(qfid)
  return winbars[qfid]
end

---Install a `<CR>` mapping on the current (quickfix) window's buffer that
---reuses the window showing the diff buffer instead of letting nvim split a
---new one. nvim's native quickfix jump only reuses windows whose buffer is
---a "normal" buffer (`buftype` empty); fugitive's `Git` output buffers are
---`buftype=nowrite`, so the default <CR> always opens a new split above the
---quickfix window. The mapping is scoped to `:Diff` lists via the qf title
---(the qf buffer is shared across lists, e.g. `:grep` reuses it); other
---lists fall through to the native `:cc`.
M.install_qf_jump = function()
  local qf_buf = vim.api.nvim_win_get_buf(vim.api.nvim_get_current_win())
  vim.keymap.set('n', '<CR>', function()
    -- The qf window's line number equals the entry number (native <CR> is
    -- `:.cc`); the list's `idx` does NOT follow the cursor.
    local qf_line = vim.fn.line('.')
    local list = vim.fn.getqflist({ items = 1, title = 1 })
    local item = list.items and list.items[qf_line]
    if not item or item.bufnr == 0 or not (list.title or ''):match('^Diff') then
      vim.cmd('cc ' .. qf_line) -- not ours (or nothing to jump to): native behavior
      return
    end
    -- All :Diff items point into the diff buffer; move to a window already
    -- showing it (never the quickfix window), then let `:cc <nr>` jump there.
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local buf = vim.api.nvim_win_get_buf(win)
      if buf == item.bufnr and vim.bo[buf].buftype ~= 'quickfix' then
        vim.api.nvim_set_current_win(win)
        break
      end
    end
    vim.cmd('cc ' .. qf_line)
  end, { buffer = qf_buf, desc = 'Diff: jump top window to quickfix entry' })
end

---Run git in `root`. `opts.env` / `opts.stdin` are handed to vim.system as
---is; `env` is additive, the child still inherits ours.
---@param root string work-tree root
---@param args string[]
---@param opts? {env: table<string,string>, stdin: string}
---@return vim.SystemCompleted
local function git(root, args, opts)
  local cmd = { 'git', '-C', root }
  vim.list_extend(cmd, args)
  return vim
    .system(cmd, {
      cwd = root,
      env = opts and opts.env or nil,
      stdin = opts and opts.stdin or nil,
    })
    :wait()
end

---`git diff` of the unstaged working tree, untracked files included. Git
---never reports untracked paths in `git diff`, so mark them intent-to-add
---(`git add -N`) in a throwaway *copy* of the index and diff against that:
---the output is an ordinary patch (their whole content as additions, in
---git's path order) and the real index is left alone — a later
---`git apply --cached` of one of their blocks still creates the entry.
---Runs in `dir` (git limits the diff to it, like `:Git diff` would), so
---patch paths stay work-tree-root relative as `git diff` writes them.
---@param dir string directory to diff from (the current one)
---@return vim.SystemCompleted? result (stdout = patch); nil outside a repo
local function working_tree_patch(dir)
  local rev = git(dir, { 'rev-parse', '--git-path', 'index' })
  local index = rev.code == 0 and vim.trim(rev.stdout or '') or ''
  if index == '' then
    return nil -- not a repo: nothing to diff
  end
  if index:sub(1, 1) ~= '/' then
    index = dir .. '/' .. index
  end

  local tmp = vim.fn.tempname()
  local env = { GIT_INDEX_FILE = tmp }
  if not vim.uv.fs_copyfile(index, tmp) then
    -- No index yet: seed the throwaway from HEAD, so only untracked files
    -- come out as new files. When there is nothing to seed (a repo with no
    -- commits) an empty throwaway is already the right base — every path
    -- really is untracked — but an index that exists and that git refuses to
    -- read is not, so keep the plain diff in that case.
    if git(dir, { 'read-tree', 'HEAD' }, { env = env }).code ~= 0 and vim.uv.fs_stat(index) ~= nil then
      return git(dir, { 'diff' })
    end
  end

  -- Untracked, never ignored paths, one NUL-terminated entry each; files
  -- inside an untracked directory are listed individually.
  local listed = git(dir, { 'ls-files', '--others', '--exclude-standard', '-z' }, { env = env }).stdout
  if listed and listed ~= '' then
    -- Failure is tolerated: a path git refuses (an embedded repo, …) must not
    -- cost the whole view, and a partial intent-to-add still shows the rest.
    git(
      dir,
      { 'add', '--intent-to-add', '--pathspec-from-file=-', '--pathspec-file-nul' },
      { env = env, stdin = listed }
    )
  end

  local diff = git(dir, { 'diff' }, { env = env })
  vim.uv.fs_unlink(tmp)
  return diff
end

---A dedicated tab holding `lines` in a scratch `filetype=git` buffer — the
---shape fugitive's `:Git` output buffers have (`buftype=nowrite`,
---`bufhidden=wipe`). Needed for the working-tree patch, which does not come
---from a fugitive job; everything else in the module (treesitter blocks,
---tree, quickfix, staging) sees the same kind of buffer. The filetype goes on
---last so the FileType plugins never render a half-filled buffer.
---@param lines string[]
---@return integer bufnr
local function patch_buffer(lines)
  vim.cmd('tabnew')
  local bufnr = vim.api.nvim_get_current_buf()
  vim.bo[bufnr].buftype = 'nowrite'
  vim.bo[bufnr].bufhidden = 'wipe'
  vim.bo[bufnr].swapfile = false
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.b[bufnr].diff_command = 'diff' -- winbar label, fugitive knows no result job
  vim.bo[bufnr].filetype = 'git'
  return bufnr
end

---Argument normalization shared by M.open / M.open_qf.
---@param args string[]|string 0, 1, or 2 revision arguments; a single
---argument containing `..` (e.g. `dev..HEAD`, `dev...HEAD`) is treated as
---a diff range rather than a `git show` rev. Also accepts the legacy call
---`open(rev1, rev2)` (two strings) — the pre-0913e74 `:Diff`
---command in after/plugin/git.lua called it that way, and a running nvim
---session registered before the fix still does (the lib itself loads
---lazily from disk, so the old command pairs with the new module).
---@return string[]
local function normalize_args(args, ...)
  if type(args) ~= 'table' then
    return { args, ... }
  end
  return args
end

---Open the patch for `args` in a dedicated tab.
---
---A no-arg `:Diff` is the unstaged working tree, which `git diff` will not
---report untracked files for, so it is built here (working_tree_patch) into a
---scratch `filetype=git` buffer. Every other form is fugitive's `:Git`, and
---completion is tracked through its own async job
---(fugitive#Result/fugitive#Wait) — the buffer is empty until the job
---finishes, so the treesitter parse must wait for it (docs/diff-emph.md
---gotcha #3).
---@param args string[]
---@return integer? bufnr the patch buffer, nil when the diff could not be opened
---@return table? result `{exit_status}` for report_empty (fugitive's job
---result, or ours for the working tree)
---@return string? title `Diff <args>`, for the tab name, the quickfix list and
---its winbar
local function patch_tab(args)
  local n = #args
  local git_args, title
  if n == 0 then
    title = 'Diff (working tree)'
  elseif n == 1 then
    if args[1] == '--cached' then
      git_args = 'diff --cached'
    else
      -- A single arg with `..` (two- or three-dot) is a range, not a rev:
      -- `git diff -p dev..HEAD` / `dev...HEAD`. Valid refnames never
      -- contain `..` (git check-ref-format), so the check is unambiguous.
      git_args = (args[1]:find('..', 1, true) and 'diff -p ' or 'show ') .. args[1]
    end
    title = 'Diff ' .. args[1]
  else
    git_args = 'diff -p ' .. args[1] .. ' ' .. args[2]
    title = 'Diff ' .. args[1] .. '..' .. args[2]
  end

  -- The tab shows what was asked for, not the git plumbing that answers it:
  -- `Diff HEAD~5..HEAD`, the same label as the quickfix list's title and
  -- winbar. Consumed by the git-tab rename in after/plugin/autocmds.lua, which
  -- prefers a queued name over deriving one from the `:Git` command line.
  lib.tab.set_next_name(config.icons.git.git .. title)

  local bufnr, result
  if n == 0 then
    -- The tab name no longer derives from a `:Git` command line, so a failure
    -- has to clear the queued name itself.
    local dir = vim.fn.getcwd()
    local patch = working_tree_patch(dir)
    if not patch then
      lib.tab.set_next_name(nil)
      vim.notify('Diff: not in a git repo', vim.log.levels.WARN)
      return nil, nil, nil
    end
    local text = (patch.stdout or '') ~= '' and patch.stdout or (patch.stderr or '')
    local lines = vim.split(text, '\n', { plain = true })
    if lines[#lines] == '' then
      lines[#lines] = nil
    end
    bufnr = patch_buffer(lines)
    vim.b[bufnr].diff_dir = dir -- refill_working_tree diffs from the same place
    result = { exit_status = patch.code }
  else
    local ok, err = pcall(vim.cmd, 'tab Git ' .. git_args)
    if not ok then
      lib.tab.set_next_name(nil)
      vim.notify('Diff: ' .. tostring(err), vim.log.levels.ERROR)
      return nil, nil, nil
    end

    -- fugitive runs `Git ...` as a job writing into the new buffer; ask it
    -- for the job state and wait (fallback covers the entry being reaped
    -- before we look, e.g. fast completion).
    bufnr = vim.api.nvim_win_get_buf(0)
    result = vim.fn['fugitive#Result'](bufnr)
    if next(result) == nil then
      result = vim.fn['fugitive#Result']()
    end
    if result.job ~= nil then
      vim.fn['fugitive#Wait'](result, 5000)
    end
  end

  -- A no-arg `:Diff` is `git diff` against the index (the *unstaged* working
  -- tree): every hunk it shows can move into the index, so the tree's
  -- `<space>` stages the row under the cursor instead of toggling the
  -- reviewed mark (M.tree_stage_row). Any other form (a rev, a range,
  -- `--cached`) is not stageable and keeps the toggle.
  vim.b[bufnr].diff_stageable = (n == 0) or nil
  return bufnr, result, title
end

---A patch with no per-file sections: still rendering (leave the tab alone),
---genuinely empty (close it again), or a git failure worth leaving on screen.
---@param result table fugitive's job result
---@param args string[]
local function report_empty(result, args)
  if result.exit_status == nil then
    -- Wait timed out (huge diff); leave the tab open for it to finish.
    vim.notify('Diff: diff still rendering', vim.log.levels.INFO)
  elseif result.exit_status == 0 then
    vim.cmd('tabclose')
    vim.notify(
      'Diff: no changes' .. (#args > 0 and (' between ' .. table.concat(args, ' ')) or ''),
      vim.log.levels.INFO
    )
  else
    vim.notify('Diff: git exited with ' .. result.exit_status .. '; see the error in the new tab', vim.log.levels.WARN)
  end
end

---`:Diff` — the patch in a dedicated tab with the DiffTree sidebar (per-file
---blocks and their hunks) open on the left and focused, so hovering a row
---previews the section (`docs/diff-tree.md`). M.open_qf is the older
---quickfix-of-files flavour, kept as `:DiffQf`.
---@param args string[]|string see normalize_args
M.open = function(args, ...)
  args = normalize_args(args, ...)
  local bufnr, result = patch_tab(args)
  if not bufnr then
    return
  end

  local ok, rows = pcall(M.tree_rows, bufnr)
  if not ok then
    vim.notify('Diff: treesitter diff parser unavailable: ' .. tostring(rows), vim.log.levels.WARN)
    return
  end

  if #rows > 0 then
    -- The patch window is current, so the tree attaches to it (and its own
    -- parse of the same, already-cached tree yields these rows again).
    M.open_tree()
    return
  end

  report_empty(result, args)
end

---`:DiffQf` — the patch in a dedicated tab with a quickfix list of the changed
---files below it (focused), one entry per `diff --git` block. Was `:Diff`
---until the tree became the default.
---@param args string[]|string see normalize_args
M.open_qf = function(args, ...)
  args = normalize_args(args, ...)
  local bufnr, result, qf_title = patch_tab(args)
  if not bufnr then
    return
  end

  local ok_parse, items = pcall(M.parse_items, bufnr)
  if not ok_parse then
    vim.notify('Diff: treesitter diff parser unavailable: ' .. tostring(items), vim.log.levels.WARN)
    return
  end

  if #items > 0 then
    -- per-list quickfixtextfunc renders the tabular rows (M.qf_line); it
    -- overrides the native file|lnum|text format and survives only while
    -- this list is current.
    vim.fn.setqflist({}, ' ', {
      title = qf_title,
      items = items,
      quickfixtextfunc = 'v:lua.lib.Diff.qf_line',
    })
    -- winbar tail for the qf window: `<icon> Diff <args>`; the
    -- after/plugin/winbar.lua quickfix branch prefixes it with the buffer
    -- name and a ` > ` separator (`[Quickfix List] > <icon> Diff <args>`).
    local args_text = #args > 0 and (' ' .. table.concat(args, ' ')) or ''
    M.record_winbar(vim.fn.getqflist({ id = 0 }).id, config.icons.git.git .. ' Diff' .. args_text)
    vim.cmd('botright copen')
    M.install_qf_jump()
    return
  end

  report_empty(result, args)
end

---Nodes of `kind` in document order (their start rows are ascending:
---blocks/hunks never overlap).
---@param root TSNode
---@param kind string
---@return TSNode[]
local function collect_nodes(root, kind)
  local nodes = {}
  local function walk(node)
    for child in node:iter_children() do
      if child:type() == kind then
        nodes[#nodes + 1] = child
      end
      walk(child)
    end
  end
  walk(root)
  return nodes
end

---Jump the cursor to the `count`-th `kind` section before/after the cursor:
---`'block'` = per-file section (`diff --git` header), `'hunk'` = per-hunk
---section (`@@` header). `dir = 1` goes forward (next), `-1` backward
---(previous); strict, so a repeated press always moves past the current
---section. No-op when nothing matches in that direction (or the buffer has
---no `diff` parse tree). Leaves a jumplist entry so <C-o> returns.
---@param kind 'block' | 'hunk'
---@param dir 1 | -1
M.goto_node = function(kind, dir)
  local bufnr = vim.api.nvim_get_current_buf()
  local ok, tree = pcall(function()
    return vim.treesitter.get_parser(bufnr):parse()[1]
  end)
  if not ok or not tree then
    return
  end

  local cur = vim.fn.line('.') - 1 -- 0-based cursor row
  local rows = {}
  for _, node in ipairs(collect_nodes(tree:root(), kind)) do
    rows[#rows + 1] = node:start()
  end

  local count = vim.v.count1
  local target
  if dir == 1 then
    local i = 1
    while i <= #rows and rows[i] <= cur do
      i = i + 1
    end
    target = rows[i + count - 1]
  else
    local i = #rows
    while i >= 1 and rows[i] >= cur do
      i = i - 1
    end
    target = rows[i - count + 1]
  end
  if not target then
    return
  end

  vim.cmd("normal! m'") -- jumplist entry; <C-o> returns
  vim.api.nvim_win_set_cursor(0, { target + 1, 0 })
end

-- ---------------------------------------------------------------------------
-- Diff tree sidebar: an InspectTree-like outline of a `filetype=git` diff
-- buffer on the left, in three levels — a directory group header per parent
-- dir (`lua/lib/`), the files changed in it (` M <icon> Diff.lua   +40 -8`,
-- basename only, summary three spaces behind it), and each file's `hunk`s
-- (`@@` lines).
-- Focus (CursorMoved) parks the section at the top of the diff window (folds
-- are left as they are); <CR> jumps there; J/K scroll the diff from here; the diff buffer's own cursor keeps
-- the tree in sync (bidirectional, painting the matching row while the diff
-- window is focused). Native expr folding matches the levels: a
-- directory folds away its files, a file its hunks. `<space>` flags a row as
-- viewed (GitHub's review checkbox) and collapses a file once it is.
-- ---------------------------------------------------------------------------

local TREE_NS = vim.api.nvim_create_namespace('lib.diff.tree')

---True while a `J`/`K` scroll is driving the diff window, so the source->tree
---sync autocmd can sit that tick out (see M.tree_scroll).
local scrolling = false

---Marks the hovered row's section in the *diff* buffer — currently a hunk
---row's `@@` header line. Its own namespace, so clearing it can never reach
---TREE_NS's row colours in the tree buffer.
local HOVER_NS = vim.api.nvim_create_namespace('lib.diff.tree.hover')

---Colours the rows flagged as reviewed (`<space>`, M.tree_toggle_viewed). Its
---own namespace, so repainting them never touches TREE_NS's row colours.
local VIEWED_NS = vim.api.nvim_create_namespace('lib.diff.tree.viewed')

---The same flags mirrored into the *diff* buffer: a sign on every viewed
---hunk's `@@` header. The file flags ride in lib.diff_filepath's bar instead
---(M.file_viewed) — no second extmark can restyle that overlay's virt_text.
local SRC_VIEWED_NS = vim.api.nvim_create_namespace('lib.diff.viewed')

---Marks the DiffTree row the *diff buffer's* cursor is in, painted while the
---diff window is focused — the reverse of HOVER_NS (which paints the diff
---buffer's section while the tree is focused). Cursorline only draws in the
---focused window, so reading the diff would otherwise leave the sidebar's
---rows visually static even though the tree cursor tracks along. Its own
---namespace, so repainting it never touches TREE_NS's row colours or
---VIEWED_NS's viewed dims.
local ACTIVE_NS = vim.api.nvim_create_namespace('lib.diff.tree.active')

---Sits below the row-colour marks' default (4096) but above nothing else in
---the tree buffer: it only ever paints a background, and a file row's status
---letter keeps its diff-colour chip on top of the wash, exactly as it does
---under the tree's own cursorline while the tree is focused.
local ACTIVE_PRIORITY = 2000

---Gutter glyph for a viewed row. It replaces the blank column 0 every row kind
---is rendered with (render_row), so the mark costs no width and shifts nothing
---— and it is real buffer text rather than an overlay extmark, because a
---closed fold ('foldtext' empty) draws the line but drops its virtual text,
---which is exactly the state a viewed file collapses into.
local VIEWED_ICON = ''

---The same glyph, for lib.diff_filepath: a viewed file's mark is a chunk of
---its bar (M.file_viewed), so the two surfaces have to agree on it.
M.viewed_icon = VIEWED_ICON

---Above the 4096 extmarks default, so a viewed row dims the status letter and
---icon TREE_NS painted (at the default priority) as well as its label.
local VIEWED_PRIORITY = 4200

---Highlight for a block row's status letter (nvim's built-in diff groups). A
---rename is a change of name, hence `Changed`.
local STATUS_HL = { A = 'Added', D = 'Removed', M = 'Changed', R = 'Changed' }

---lib.diff_filepath handle, required on first use: it requires this module at
---its own load time, so requiring it at the top of the file would be a
---load-order cycle.
local function filepath_bar()
  return require('lib.diff_filepath')
end

---New path for a `block` node: prefer the `+++ b/x` line unless it names
---`/dev/null` (git emits that for deletions), else the last path token of the
---`diff --git` command line (covers binary/rename sections and deletions).
---Returns '' when neither is parseable.
---@param block TSNode
---@param bufnr number
---@return string
local function block_path(block, bufnr)
  local command_text = nil
  local new_file_text = nil
  for child in block:iter_children() do
    local t = child:type()
    if t == 'command' then
      command_text = new_path(child, bufnr)
    elseif t == 'new_file' then
      new_file_text = new_path(child, bufnr)
    end
  end
  if new_file_text and new_file_text ~= '/dev/null' then
    return new_file_text
  end
  return command_text or ''
end

---Change kind of a `block`, as the one-letter flag the tree shows: `A` added,
---`D` deleted, `R` renamed, `M` modified. Read from the `file_change` line git
---puts under the `diff --git` command (`new file mode`, `deleted file mode`,
---`rename from`/`to`), falling back to a `/dev/null` side of the `---`/`+++`
---pair. `git diff` writes no mode line for a plain content change, so `M` is
---the default.
---@param block TSNode
---@param bufnr number
---@return string
local function block_status(block, bufnr)
  local old_null, new_null = false, false
  for child in block:iter_children() do
    local t = child:type()
    if t == 'file_change' then
      local first = child:child(0)
      local kind = first and first:type()
      if kind == 'new' then
        return 'A'
      elseif kind == 'deleted' then
        return 'D'
      elseif kind == 'rename' then
        return 'R'
      end
    elseif t == 'old_file' then
      old_null = new_path(child, bufnr) == '/dev/null'
    elseif t == 'new_file' then
      new_null = new_path(child, bufnr) == '/dev/null'
    end
  end
  if new_null then
    return 'D'
  elseif old_null then
    return 'A'
  end
  return 'M'
end

---Directory group key for a path: everything up to the last `/`, slash kept
---(`./` for repo-root files). Files sharing one are listed under a single
---group header in the tree.
---@param path string
---@return string
local function dir_of(path)
  local dir = path:match('^(.*)/[^/]*$')
  return dir and (dir .. '/') or './'
end

---The per-file `block` containing a row, or nil when the buffer has no `diff`
---parse tree or the row is outside every block (e.g. a `:Git log -p` commit
---header).
---@param bufnr number
---@param row number 0-based
---@return TSNode?
local function block_at(bufnr, row)
  local ok, tree = pcall(function()
    return vim.treesitter.get_parser(bufnr):parse()[1]
  end)
  if not ok or not tree then
    return nil
  end

  -- Last block first: a block's end position is the start of the next block's
  -- first line (end_col 0), so both would match on that row.
  local blocks = collect_nodes(tree:root(), 'block')
  for i = #blocks, 1, -1 do
    local start_row, _, end_row = blocks[i]:range()
    if row >= start_row and row <= end_row then
      return blocks[i]
    end
  end
  return nil
end

---New path of the per-file `block` the cursor sits in, for actions that
---operate on "the file I'm looking at" inside a patch buffer (the `ga`
---staging keymap in after/ftplugin/git.lua). Returns nil when the cursor is in
---no block (see block_at).
---@param bufnr? number defaults to the current buffer
---@return string?
M.cursor_block_path = function(bufnr)
  bufnr = (not bufnr or bufnr == 0) and vim.api.nvim_get_current_buf() or bufnr
  local block = block_at(bufnr, vim.fn.line('.') - 1)
  local path = block and block_path(block, bufnr) or ''
  return path ~= '' and path or nil
end

---The `@@` header of a hunk: its `location` node's text and 0-based range.
---Git appends the enclosing function/class heading after the second `@@` and
---the node covers that too, so the text reads e.g. `@@ -10,3 +10,4 @@ foo()`
---and the range is the whole header line. Hover paints exactly that node (see
---M.tree_focus); the range is nil when the hunk has no parseable header.
---@param hunk TSNode
---@param bufnr number
---@return string text
---@return integer[]? range
local function hunk_location(hunk, bufnr)
  for child in hunk:iter_children() do
    if child:type() == 'location' then
      return vim.treesitter.get_node_text(child, bufnr), { child:range() }
    end
  end
  return '@@', nil
end

---Where a patch-buffer line points in the working tree: the new path of the
---per-file `block` it belongs to, and the line the file itself would be on.
---
---Inside a hunk the line comes from its `@@ -a,b +c,d @@` header: `c`, plus
---the lines between that header and `lnum` which exist on the new side
---(context and `+`; a `-` line and the `\ No newline` marker do not). A `-`
---line therefore maps to the line that replaced it, and a hunk that only
---deletes (`+0,0`) to line 1. Anywhere else in a block
---(`diff --git`, `index`, the `---`/`+++` pair) the file opens at line 1, and
---so does a section with no parseable header (binary, rename).
---@param bufnr number patch buffer (`filetype=git`)
---@param lnum number 1-based line in it
---@return string? path root-relative (as the patch spells it), nil outside
---  every block
---@return number line 1-based
M.file_location = function(bufnr, lnum)
  local row = lnum - 1
  local block = block_at(bufnr, row)
  local path = block and block_path(block, bufnr) or ''
  if path == '' then
    return nil, 1
  end

  -- Last match wins, for the same end-position overlap as blocks above.
  local hunk
  for _, node in ipairs(collect_nodes(block, 'hunk')) do
    local start_row, _, end_row = node:range()
    if row >= start_row and row <= end_row then
      hunk = node
    end
  end
  if not hunk then
    return path, 1
  end

  local start = tonumber((hunk_location(hunk, bufnr):match('%+(%d+)')))
  if not start then
    return path, 1
  end

  local line = start
  local body = vim.api.nvim_buf_get_lines(bufnr, hunk:start() + 1, math.max(row, hunk:start() + 1), false)
  for _, text in ipairs(body) do
    local c = text:sub(1, 1)
    if c ~= '-' and c ~= '\\' then
      line = line + 1
    end
  end
  -- A hunk that only deletes has `+0,0`: nothing of it is left in the file, so
  -- its line 0 becomes the first line instead.
  return path, math.max(line, 1)
end

---Open the file a patch-buffer line belongs to, at the line the patch points
---at (M.file_location) — `gf` from the patch buffer
---(after/ftplugin/git.lua) and from the tree. Patch paths are relative to the
---repo's work-tree root, not to the cwd, so they are resolved through
---lib.git.root. A section whose file is not in the working tree (a deletion,
---or a diff of two old revisions) warns instead.
---
---Where it opens: beside the patch when the patch is a split in the current
---tab (`:Git show` / `:Git diff`), else in the first tab -- the working tab
---(`:Diff`'s dedicated tab, whose only siblings are the sidebar and the patch
---buffer, has no window to open into).
---@param bufnr number patch buffer
---@param lnum number 1-based line in it
local function open_file(bufnr, lnum)
  local path, line = M.file_location(bufnr, lnum)
  if not path then
    vim.notify('Diff: no file section under the cursor', vim.log.levels.WARN)
    return
  end

  local abs = path
  if not vim.startswith(path, '/') then
    local root = require('lib.git').root(vim.fn.getcwd())
    abs = root and (root .. '/' .. path) or path
  end
  if vim.fn.filereadable(abs) == 0 then
    vim.notify('Diff: not in the working tree: ' .. path, vim.log.levels.WARN)
    return
  end

  local fs = require('lib.fs')
  if not fs.open_in_current_tab(abs, line) then
    fs.open_in_first_tab(abs, line)
  end
end

---`gf` in a patch buffer: open the file under the cursor, at the line the
---cursor's hunk points at (see open_file for where it lands).
M.open_cursor_file = function()
  open_file(vim.api.nvim_get_current_buf(), vim.fn.line('.'))
end

---Three levels of rows for the diff tree sidebar, in one flat list: a `dir`
---group header per parent directory, the `block` (file) rows of that
---directory under it, and each block's `hunk` rows under that.
---
---Files are grouped by `dir_of(path)` in first-appearance order, and each
---group keeps document order. Grouping by key rather than by consecutive runs
---matters because git's path sort interleaves them: `a/b.txt`, `a/bb/z.txt`,
---`a/c.txt` would otherwise open `a/` twice.
---
---Every row carries:
--- * `lnum` — the 1-based jump target: a block's `diff --git` header, a hunk's
---   `@@` header, and for a dir its first file's header (hover, `<CR>`).
--- * `range` — the node's 0-based span, used for containment
---   (M.tree_row_containing) and for hover's unfold; a dir borrows its first
---   file's.
--- * `path` — the full path, on hunk rows too, so file-scoped actions (`ga`)
---   work from either row kind.
---
---Block rows add the display bits (`name` basename, `dir`, `status`, `icon` +
---`icon_hl`, `summary`); dir rows add `blocks`, the header line of every file
---in the group, so one fold command can fold all of them (M.tree_fold).
---@param bufnr number
---@return table[]
M.tree_rows = function(bufnr)
  local tree = vim.treesitter.get_parser(bufnr):parse()[1]
  local root = tree:root()
  local stats = block_stats(root, bufnr)

  -- Pass 1: one entry per file section, in document order, carrying its own
  -- hunk rows (emitted right behind it in pass 2).
  local files = {}
  local function walk(node)
    for child in node:iter_children() do
      if child:type() == 'block' then
        local path = block_path(child, bufnr)
        local s = stats[child:start()]
        local icon, icon_hl = file_icon(path)
        local hunks = {}
        for _, hunk in ipairs(collect_nodes(child, 'hunk')) do
          local text, location = hunk_location(hunk, bufnr)
          hunks[#hunks + 1] = {
            kind = 'hunk',
            lnum = hunk:start() + 1,
            text = text,
            -- The `@@` header's own span: what hover highlights.
            location = location,
            -- Its block's path: file actions (`ga`) work from a hunk row too.
            path = path,
            range = { hunk:range() },
          }
        end
        files[#files + 1] = {
          kind = 'block',
          lnum = child:start() + 1,
          path = path,
          name = path:match('[^/]*$'),
          dir = dir_of(path),
          status = block_status(child, bufnr),
          icon = icon,
          icon_hl = icon_hl,
          summary = summary_text(s and s.adds or 0, s and s.dels or 0),
          range = { child:range() },
          hunks = hunks,
        }
      else
        walk(child)
      end
    end
  end
  walk(root)

  -- Pass 2: group header, then that group's files with their hunks.
  local order, groups = {}, {}
  for _, f in ipairs(files) do
    if not groups[f.dir] then
      groups[f.dir] = {}
      order[#order + 1] = f.dir
    end
    table.insert(groups[f.dir], f)
  end

  local rows = {}
  for _, dir in ipairs(order) do
    local members = groups[dir]
    local lnums = {}
    for _, f in ipairs(members) do
      lnums[#lnums + 1] = f.lnum
    end
    rows[#rows + 1] = {
      kind = 'dir',
      dir = dir,
      lnum = members[1].lnum,
      range = members[1].range,
      blocks = lnums,
    }
    for _, f in ipairs(members) do
      local hunks = f.hunks
      -- Dropped once emitted: the rows round-trip through `vim.b` (open_tree),
      -- no need to carry a second copy of every hunk row in there.
      f.hunks = nil
      rows[#rows + 1] = f
      for _, h in ipairs(hunks) do
        rows[#rows + 1] = h
      end
    end
  end
  return rows
end

---Foldexpr for the tree window (`foldmethod=expr`): three levels mirroring the
---rows. A dir header opens level 1, so `zc` on it hides the whole directory; a
---file row opens level 2 when it has hunks, so `zc` on it hides just those;
---hunk rows sit at level 2. A file without hunks (binary/rename) is a plain
---line inside its group. 'foldlevel' 0/1/2 is therefore dirs / dirs+files /
---everything.
M.tree_foldexpr = function()
  local rows = vim.b.diff_tree_rows
  local r = rows and rows[vim.v.lnum]
  if not r then
    return '0'
  end
  if r.kind == 'dir' then
    return '>1'
  end
  if r.kind == 'block' then
    local next = rows[vim.v.lnum + 1]
    return (next and next.kind == 'hunk') and '>2' or '1'
  end
  return '2'
end

---Default sidebar width, for the first open of a buffer. The text column
---inside it is one cell narrower, so a right-aligned summary doesn't touch the
---edge.
local TREE_WIDTH = 30

---Width for a new tree: the share of the editor's width the sidebar had when
---it was last closed for this buffer, so toggling it off and back on (`s`)
---restores what you had, resizes included — and a terminal resized in between
---keeps the proportion rather than the column count. TREE_WIDTH the first
---time, and never so wide that the diff window is left under 10 columns.
---@param src_buf integer
---@param src_win integer
---@return integer
local function tree_width(src_buf, src_win)
  local ratio = vim.b[src_buf].diff_tree_ratio
  local width = TREE_WIDTH
  if type(ratio) == 'number' and ratio > 0 then
    width = math.floor(ratio * vim.o.columns + 0.5)
  end
  return math.max(10, math.min(width, vim.api.nvim_win_get_width(src_win) - 10))
end

---Record that share before the tree goes away (see tree_width). Against
---'columns' rather than the two windows' combined width: in the `:Diff` tab
---they are the same thing, and it stays right when the sidebar is the only
---split of a wider layout.
---@param src_buf integer
---@param tree_win integer
local function record_tree_ratio(src_buf, tree_win)
  if vim.api.nvim_win_is_valid(tree_win) and vim.o.columns > 0 and vim.api.nvim_buf_is_loaded(src_buf) then
    vim.b[src_buf].diff_tree_ratio = vim.api.nvim_win_get_width(tree_win) / vim.o.columns
  end
end

---Truncate to `width` display cells, marking the cut with an ellipsis. Cells,
---not characters: a path can hold a wide glyph, and the summary column has to
---land where it was promised.
---@param s string
---@param width integer
---@return string
local function fit(s, width)
  if width <= 0 then
    return ''
  end
  if vim.fn.strwidth(s) <= width then
    return s
  end
  local out = s
  while out ~= '' and vim.fn.strwidth(out) > width - 1 do
    out = vim.fn.strcharpart(out, 0, vim.fn.strchars(out) - 1)
  end
  return out .. '…'
end

---Render a tree row into a display line. Column 0 is left blank on every kind:
---it is the gutter M.tree_toggle_viewed paints its `` into.
--- * dir — the group's path, trailing slash kept, one space in.
--- * block — ` <status> <icon> <name>   <+N -M>`: the basename only, the
---   directory being the header above it, and the summary three spaces behind
---   the name. The name is truncated (against `text_width`, so a resized
---   sidebar gives it more room) only when the pair would overflow.
--- * hunk — the `@@` line, indented under its file.
---@param row table
---@param text_width integer cells available (the sidebar minus its last cell)
---@return string
local function render_row(row, text_width)
  if row.kind == 'dir' then
    return ' ' .. row.dir
  end
  if row.kind == 'hunk' then
    return '   ' .. row.text
  end
  local icon = row.icon ~= '' and (row.icon .. ' ') or ''
  local label = ' ' .. row.status .. ' ' .. icon .. row.name
  if row.summary == '' then
    return fit(label, text_width)
  end
  -- Three spaces behind the name, not right-aligned at the sidebar's edge: in a
  -- 30-column sidebar that parked the `+N -M` of every short name a screen away
  -- from it. The name is truncated only when the pair doesn't fit, so the
  -- summary stays readable either way.
  local summary = vim.trim(row.summary)
  return fit(label, text_width - 3 - vim.fn.strwidth(summary)) .. '   ' .. summary
end

---Tree row (1-based) whose range contains the given 0-based source row,
---preferring the deepest (a hunk over its enclosing block), or nil.
---@param rows table[]
---@param srow integer
---@return integer?
M.tree_row_containing = function(rows, srow)
  for i = #rows, 1, -1 do
    -- Dir headers borrow their first file's range; that file's own row comes
    -- later in the list, so it is the deeper match this returns.
    if rows[i].kind ~= 'dir' then
      local start_row, _, end_row = unpack(rows[i].range)
      if srow >= start_row and srow <= end_row then
        return i
      end
    end
  end
  return nil
end

---Refresh nvim-treesitter-context's sticky context for a window we are *not*
---focused in — the diff window, while the cursor lives in the tree.
---
---The plugin only ever updates the current window (its CursorMoved /
---WinScrolled handler reads `nvim_get_current_win()`, and `WinScrolled` is not
---one of its multiwindow events), so a hover would leave the diff window's
---context showing whatever section was last focused. Its two internals are
---fully winid-parameterized, so drive them for that window directly.
---
---`multiwindow = true` (lua/plugins/treesitter.lua) is what keeps the result
---alive: with it off, the plugin binds its close handler to `WinLeave`
---(entering the tree would close this context) and every update for the tree
---window garbage-collects the other windows' contexts.
---
---No-op when the plugin isn't installed (`-u NONE` in the tests), when the user
---turned it off with `:TSContextToggle`, and if its internals ever move.
---@param win integer
local function refresh_context(win)
  local ok, tsc = pcall(require, 'treesitter-context')
  if not ok or not tsc.enabled() then
    return
  end
  -- Private modules, so the whole hand-off is guarded: a rename upstream must
  -- degrade to "no context on hover", not throw on every CursorMoved.
  pcall(function()
    local ranges, lines = require('treesitter-context.context').get(win)
    local render = require('treesitter-context.render')
    if ranges and #ranges > 0 and lines then
      render.open(win, ranges, lines)
    else
      render.close(win)
    end
  end)
end

---The tree row under the tree cursor (`vim.b.diff_tree_rows` is 1:1 with the
---tree buffer's lines), or nil.
---@param tree_buf integer
---@return table? row
local function row_under_cursor(tree_buf)
  local rows = vim.b[tree_buf].diff_tree_rows
  return rows and rows[vim.fn.line('.')] or nil
end

---Window in this tabpage showing the tree's source diff buffer (never the
---tree window itself), plus that buffer. The window is cached on the tree
---buffer by open_tree; the scan covers it having been closed since.
---@param tree_buf integer
---@return integer? src_win
---@return integer? src_buf
local function tree_src_win(tree_buf)
  local src_buf = vim.b[tree_buf].diff_tree_src
  if not src_buf or not vim.api.nvim_buf_is_loaded(src_buf) then
    return nil, nil
  end
  local cached = vim.b[tree_buf].diff_tree_src_win
  if cached and vim.api.nvim_win_is_valid(cached) and vim.api.nvim_win_get_buf(cached) == src_buf then
    return cached, src_buf
  end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_buf(win) == src_buf then
      return win, src_buf
    end
  end
  return nil, src_buf
end

---Repaint the DiffTree's active-row mark: the tree row the *diff buffer's*
---cursor is in, so the sidebar shows which section you are on even while the
---diff window (not the tree) is focused — the mirror of hover, which marks the
---diff buffer's section while the tree is focused (HOVER_NS). Painted only
---while the user is actually in the diff window; with the tree focused its own
---cursorline marks the row, so the extmark would only double it up. Cleared
---too when the diff cursor leaves every tree row (e.g. a `:Git log -p` commit
---header).
---@param tree_buf integer
---@param tree_win integer
local function paint_active(tree_buf, tree_win)
  -- Validity first: vim.b on a wiped buffer throws, and the tree can be closed
  -- from either side (BufHidden/BufUnload -> close_tree) while these autocmds
  -- are still registered for the src buffer.
  if not vim.api.nvim_buf_is_valid(tree_buf) then
    return
  end
  local src_buf = vim.b[tree_buf].diff_tree_src
  local rows = vim.b[tree_buf].diff_tree_rows
  if not src_buf or not rows then
    return
  end
  -- Focused tree: its cursorline marks the current row, and hover lights the
  -- diff side — drop the mark so the two surfaces never double up.
  if vim.api.nvim_get_current_win() == tree_win then
    vim.api.nvim_buf_clear_namespace(tree_buf, ACTIVE_NS, 0, -1)
    return
  end
  -- Only mirror while the diff window itself is focused: painting from a
  -- third window (none exists in this tab, but stay safe) would point at a
  -- cursor the tree does not track.
  if vim.api.nvim_get_current_buf() ~= src_buf then
    vim.api.nvim_buf_clear_namespace(tree_buf, ACTIVE_NS, 0, -1)
    return
  end

  local idx = M.tree_row_containing(rows, vim.fn.line('.') - 1)
  -- Already painting that row (cursor moved within the section): leave it.
  local marks = vim.api.nvim_buf_get_extmarks(tree_buf, ACTIVE_NS, 0, -1, {})
  if idx and #marks == 1 and marks[1][2] == idx - 1 then
    return
  end
  vim.api.nvim_buf_clear_namespace(tree_buf, ACTIVE_NS, 0, -1)
  if not idx then
    return
  end
  local line = vim.api.nvim_buf_get_lines(tree_buf, idx - 1, idx, false)[1]
  if not line then
    return
  end
  -- Wash the row's text like the diff-side hover washes a `@@` header: bg-only
  -- (the row's own foregrounds — status letter, icon, Comment — stay), at a
  -- priority below the row-colour marks so a file row's status chip keeps its
  -- colour on top, as it does under the tree's own cursorline.
  vim.api.nvim_buf_set_extmark(tree_buf, ACTIVE_NS, idx - 1, 0, {
    end_col = #line,
    hl_group = 'DiffTreeActive',
    priority = ACTIVE_PRIORITY,
  })
end

---Move the diff buffer's cursor to the tree row under the cursor, reusing a
---window that already shows it (never the tree window itself).
local function jump_to_row(tree_buf)
  local r = row_under_cursor(tree_buf)
  local src_win = tree_src_win(tree_buf)
  if not r or not src_win then
    return
  end
  vim.api.nvim_set_current_win(src_win)
  vim.api.nvim_win_set_cursor(src_win, { r.lnum, 0 })
  vim.cmd.norm('zt')
end

---`ga` in the tree: stage the row's file through lib.git.add (the same flow
---as `ga` in a normal buffer or in the patch buffer itself). Hunk rows carry
---their block's path, so either row kind stages the whole file. Focus moves
---to the diff window first, so fugitive's interactive `Git add -p` split
---opens there rather than inside the 30-column sidebar. Exposed for the
---headless test.
---@param tree_buf integer
M.tree_stage = function(tree_buf)
  local r = row_under_cursor(tree_buf)
  if not r or not r.path or r.path == '' then
    return
  end
  local src_win = tree_src_win(tree_buf)
  if src_win then
    vim.api.nvim_set_current_win(src_win)
  end
  require('lib.git').add(r.path)
end

---`gf` in the tree: open the row's file at the line its section points at — a
---hunk row lands on that hunk's first new line, a file or dir row on line 1
---(their `lnum` is a `diff --git` header). Exposed for the headless test.
---@param tree_buf integer
M.tree_open_file = function(tree_buf)
  local r = row_under_cursor(tree_buf)
  local src_buf = vim.b[tree_buf].diff_tree_src
  if not r or not src_buf or not vim.api.nvim_buf_is_loaded(src_buf) then
    return
  end
  open_file(src_buf, r.lnum)
end

---Fold commands the tree forwards to the diff buffer, keyed by the mapping
---they are bound to. Two families:
---
--- * line-scoped (`za zA zc zC zo zO`) — act on the row's section. `close`
---   picks the direction, `toggle` derives it from the current state, `bang`
---   is `:foldopen!`/`:foldclose!` (recursive, so a file row also folds its
---   hunks' own folds).
--- * window-wide (`zR zM zr zm`) — only move the window's 'foldlevel', so
---   they are cursor-independent and can be forwarded verbatim (with a count:
---   `3zm`).
local TREE_FOLD_ACTIONS = {
  za = { toggle = true },
  zA = { toggle = true, bang = true },
  zc = { close = true },
  zC = { close = true, bang = true },
  zo = { close = false },
  zO = { close = false, bang = true },
  zR = { global = true },
  zM = { global = true },
  zr = { global = true },
  zm = { global = true },
}

---Put the tree's own fold at `lnum` into `closed`, but only when it isn't
---already: `:foldclose` on a closed fold climbs to the *enclosing* one, and
---since the tree has a directory level the diff buffer hasn't, a second `zc`
---on a file row would fold its group away here and nothing there.
---@param lnum integer tree line
---@param closed boolean wanted state
---@param cmd string `foldclose` / `foldopen`, `!` already appended
local function mirror_fold(lnum, closed, cmd)
  if (vim.fn.foldclosed(lnum) == -1) == closed then
    pcall(vim.cmd, string.format('%d%s', lnum, cmd))
  end
end

---Run one of the tree's fold mappings (see TREE_FOLD_ACTIONS) against the diff
---buffer, then mirror the result onto the tree's own folds. The folds are the
---`diff` grammar's (folds.scm captures `block`/`hunks`/`hunk`;
---after/ftplugin/git.lua puts treesitter's foldexpr on patch windows).
---
---Line-scoped commands use the range form (`:{lnum}foldclose`), which acts on
---a line without moving the diff window's cursor — unlike `normal! zc`. A file
---row folds its whole `diff --git` block, a hunk row its `@@` section, and a
---directory header every block in its group. Dir and file rows mirror the new
---state onto their own fold here (see M.tree_foldexpr), so a closed directory
---hides its files and a closed file its hunk rows; hunk rows have no tree fold
---to mirror.
---
---Window-wide commands re-run in the tree window as well: `zM` collapses the
---tree to one row per directory (the diff itself to one line per file — the
---tree simply has the extra level), `zr` from there reveals the file rows, and
---`zR` expands everything again.
---
---Returns the new closed state for line-scoped commands (`true` = closed) —
---the headless test reads it — or nil for window-wide ones and when the row
---has no fold.
---@param tree_buf integer
---@param key string a key of TREE_FOLD_ACTIONS
---@return boolean?
M.tree_fold = function(tree_buf, key)
  local spec = TREE_FOLD_ACTIONS[key]
  local src_win = tree_src_win(tree_buf)
  if not spec or not src_win then
    return nil
  end

  if spec.global then
    local keys = (vim.v.count > 0 and vim.v.count or '') .. key
    vim.api.nvim_win_call(src_win, function()
      vim.cmd('normal! ' .. keys)
    end)
    -- Same command in the tree: its foldlevel tracks the diff's.
    vim.cmd('normal! ' .. keys)
    return nil
  end

  local r = row_under_cursor(tree_buf)
  if not r then
    return nil
  end

  local tree_lnum = vim.fn.line('.')

  -- A group header owns no fold in the diff buffer, so its command goes to
  -- every file in the group (`zc` on `lua/lib/` closes all of its sections)
  -- and its direction comes from the tree's own fold — that is what `za` is
  -- toggling here.
  if r.kind == 'dir' then
    local close = spec.close
    if spec.toggle then
      close = vim.fn.foldclosed(tree_lnum) == -1
    end
    local cmd = (close and 'foldclose' or 'foldopen') .. (spec.bang and '!' or '')
    vim.api.nvim_win_call(src_win, function()
      for _, lnum in ipairs(r.blocks or {}) do
        pcall(vim.cmd, string.format('%d%s', lnum, cmd))
      end
    end)
    mirror_fold(tree_lnum, close, cmd)
    return close
  end

  local closed = vim.api.nvim_win_call(src_win, function()
    if vim.fn.foldlevel(r.lnum) == 0 then
      -- Nothing folds there at all (a binary/rename block, or folds turned
      -- off): worth saying, unlike a `zo` on an already-open fold.
      vim.notify('DiffTree: no fold at that section', vim.log.levels.INFO)
      return nil
    end
    -- foldclosed() reports the *innermost closed* fold's start line, so a hunk
    -- inside an already-closed block reads as closed and toggles that block
    -- open — exactly what `za` on the hunk's line would do.
    local close = spec.close
    if spec.toggle then
      close = vim.fn.foldclosed(r.lnum) == -1
    end
    -- Already open/closed in that direction is an E490 from :foldopen /
    -- :foldclose; a repeated press is a no-op, not something to report.
    pcall(vim.cmd, string.format('%d%s%s', r.lnum, close and 'foldclose' or 'foldopen', spec.bang and '!' or ''))
    return close
  end)

  if closed == nil then
    return nil
  end

  -- Mirror onto the tree (hunk rows have no fold here, see M.tree_foldexpr).
  if r.kind == 'block' then
    mirror_fold(tree_lnum, closed, (closed and 'foldclose' or 'foldopen') .. (spec.bang and '!' or ''))
  end
  return closed
end

-- ---------------------------------------------------------------------------
-- Viewed rows: a GitHub-review-style "I have looked at this" flag per file and
-- per hunk, toggled with `<space>` in the tree. The state lives on the *diff*
-- buffer (`vim.b.diff_tree_viewed`), so closing and reopening the sidebar keeps
-- every mark and a fresh `:Diff` starts clean.
-- ---------------------------------------------------------------------------

---Put a file section into `closed` on both sides at once: its `diff --git`
---block in the diff buffer and its own row in the tree — the pair `zc` / `zo`
---moves on that row (M.tree_fold), with the same guards. A section that has no
---fold at all (folds off) is skipped, and one already in the wanted state is
---left alone: `:foldclose` on a closed fold climbs to the *enclosing* one.
---`mirror` is false for a file with no hunk rows: it starts no fold in the
---tree (M.tree_foldexpr), so folding its line would close its whole directory.
---@param src_win integer
---@param tree_lnum integer the file's row in the tree
---@param block_lnum integer its `diff --git` line in the diff buffer
---@param closed boolean
---@param mirror boolean whether the tree row owns a fold of its own
local function fold_block(src_win, tree_lnum, block_lnum, closed, mirror)
  local cmd = closed and 'foldclose' or 'foldopen'
  vim.api.nvim_win_call(src_win, function()
    if vim.fn.foldlevel(block_lnum) ~= 0 and (vim.fn.foldclosed(block_lnum) == -1) == closed then
      pcall(vim.cmd, string.format('%d%s', block_lnum, cmd))
    end
  end)
  if mirror then
    mirror_fold(tree_lnum, closed, cmd)
  end
end

---Key a row's viewed flag is stored under: a file by its path, a hunk by its
---path plus the patch line of its `@@` header (unique for as long as the
---buffer lives, which is exactly how long the flags do). Dir headers have no
---key — a group is viewed when every file in it is.
---@param row table
---@return string?
local function viewed_key(row)
  if row.kind == 'block' then
    return 'f:' .. row.path
  elseif row.kind == 'hunk' then
    return 'h:' .. row.path .. ':' .. row.lnum
  end
  return nil
end

---The viewed flags of a diff buffer: a plain `key -> true` map, round-tripped
---through `vim.b` (so it survives the sidebar being closed and reopened).
---@param src_buf integer
---@return table<string, boolean>
local function viewed_state(src_buf)
  local state = vim.b[src_buf].diff_tree_viewed
  return type(state) == 'table' and state or {}
end

---Indices of the `hunk` rows belonging to the file row at `idx` — they follow
---it directly (M.tree_rows).
---@param rows table[]
---@param idx integer
---@return integer[]
local function hunk_indices(rows, idx)
  local out = {}
  for i = idx + 1, #rows do
    if rows[i].kind ~= 'hunk' then
      break
    end
    out[#out + 1] = i
  end
  return out
end

---Indices of the `block` rows in the group a dir header opens (up to the next
---header).
---@param rows table[]
---@param idx integer
---@return integer[]
local function group_indices(rows, idx)
  local out = {}
  for i = idx + 1, #rows do
    if rows[i].kind == 'dir' then
      break
    end
    if rows[i].kind == 'block' then
      out[#out + 1] = i
    end
  end
  return out
end

---The file row a row belongs to: itself for a `block`, the file above it for a
---`hunk`.
---@param rows table[]
---@param idx integer
---@return integer?
local function block_index(rows, idx)
  for i = idx, 1, -1 do
    if rows[i].kind == 'block' then
      return i
    end
  end
  return nil
end

---Is the row at `idx` viewed? Files and hunks carry their own flag; a dir
---header is derived — viewed when every file of its group is (and never when
---it has none).
---@param rows table[]
---@param state table<string, boolean>
---@param idx integer
---@return boolean
local function row_viewed(rows, state, idx)
  if rows[idx].kind ~= 'dir' then
    return state[viewed_key(rows[idx])] == true
  end
  local files = group_indices(rows, idx)
  if #files == 0 then
    return false
  end
  for _, i in ipairs(files) do
    if not state[viewed_key(rows[i])] then
      return false
    end
  end
  return true
end

---Repaint every viewed mark from scratch (the flags are few and the tree is
---short): each row's gutter cell becomes the `` or a blank again, and a viewed
---row is coloured — the glyph in `DiffViewedSign`, the rest of the line
---dimmed in `DiffViewed`, both above TREE_NS's row colours. Called after a
---toggle and once when the tree opens, which is what restores the marks of a
---sidebar that was closed and reopened.
---
---Only the gutter cell is rewritten (`nvim_buf_set_text`), never the whole
---line: replacing lines would take TREE_NS's row colours with them, while a
---one-cell edit just shifts the marks behind it along with the text.
---@param tree_buf integer
local function paint_viewed(tree_buf)
  local rows = vim.b[tree_buf].diff_tree_rows
  local src_buf = vim.b[tree_buf].diff_tree_src
  if not rows or not src_buf or not vim.api.nvim_buf_is_loaded(src_buf) then
    return
  end

  local state = viewed_state(src_buf)
  vim.api.nvim_buf_clear_namespace(tree_buf, VIEWED_NS, 0, -1)
  vim.bo[tree_buf].modifiable = true
  for i = 1, #rows do
    local line = vim.api.nvim_buf_get_lines(tree_buf, i - 1, i, false)[1]
    if line then
      local viewed = row_viewed(rows, state, i)
      local gutter = vim.startswith(line, VIEWED_ICON) and VIEWED_ICON or line:sub(1, 1)
      local want = viewed and VIEWED_ICON or ' '
      if gutter ~= want then
        vim.api.nvim_buf_set_text(tree_buf, i - 1, 0, i - 1, #gutter, { want })
        line = vim.api.nvim_buf_get_lines(tree_buf, i - 1, i, false)[1]
      end
      if viewed then
        vim.api.nvim_buf_set_extmark(tree_buf, VIEWED_NS, i - 1, #want, {
          end_col = #line,
          hl_group = 'DiffViewed',
          priority = VIEWED_PRIORITY,
        })
        vim.api.nvim_buf_set_extmark(tree_buf, VIEWED_NS, i - 1, 0, {
          end_col = #want,
          hl_group = 'DiffViewedSign',
          priority = VIEWED_PRIORITY,
        })
      end
    end
  end
  vim.bo[tree_buf].modifiable = false
  vim.bo[tree_buf].modified = false
end

---Is `path`'s file section flagged viewed in this patch buffer? For
---lib.diff_filepath, which renders the flag as a chunk of the file's bar: the
---bar is one overlay extmark, so nothing can be layered over it after the fact
---and the mark has to be baked into its chunks.
---@param bufnr integer patch buffer
---@param path string as the patch spells it (root-relative)
---@return boolean
M.file_viewed = function(bufnr, path)
  return viewed_state(bufnr)['f:' .. path] == true
end

---Mirror the flags into the diff buffer: a `` in the sign column of every
---viewed hunk's `@@` header, and that header line dimmed — the same pair of
---groups the tree row uses, so both surfaces read alike. 'signcolumn' is `yes`
---globally, so the column is already reserved and the sign shifts nothing.
---
---The file flags are not painted here: their header line belongs to
---lib.diff_filepath's bar, whose virt_text no later extmark can restyle, so the
---mark is a chunk of that bar instead (M.file_viewed) and this re-renders it.
---@param src_buf integer patch buffer
---@param rows table[] its tree rows (M.tree_rows)
local function paint_viewed_src(src_buf, rows)
  if not vim.api.nvim_buf_is_loaded(src_buf) then
    return
  end

  local state = viewed_state(src_buf)
  vim.api.nvim_buf_clear_namespace(src_buf, SRC_VIEWED_NS, 0, -1)
  for _, r in ipairs(rows) do
    if r.kind == 'hunk' and state[viewed_key(r)] then
      local line = vim.api.nvim_buf_get_lines(src_buf, r.lnum - 1, r.lnum, false)[1] or ''
      vim.api.nvim_buf_set_extmark(src_buf, SRC_VIEWED_NS, r.lnum - 1, 0, {
        sign_text = VIEWED_ICON,
        sign_hl_group = 'DiffViewedSign',
        -- Only the `@@` line: the hunk's body keeps its diff colours, exactly
        -- as the tree dims the row and not the section it stands for.
        end_col = #line,
        hl_group = 'DiffViewed',
        priority = VIEWED_PRIORITY,
      })
    end
  end

  -- The bars carry the file flags, and a toggle may have changed one.
  filepath_bar().render(src_buf)
end

---`<space>` in the tree: mark the row under the cursor viewed, or clear it
---again. GitHub's review checkbox, with its propagation:
---
--- * a **file** row carries its hunks with it,
--- * marking the last unviewed **hunk** of a file marks the file too (and
---   unmarking any of them clears it),
--- * a **dir** header does its whole group at once.
---
---A file that just became viewed then folds shut — its row in the tree and its
---section in the diff buffer, the same pair `zc` closes — and unfolds when the
---flag is cleared, so what is left open is what is left to review.
---
---Returns the new flag of the row (nil when there is no row under the cursor).
---Exposed for the headless test.
---
---Must run with the tree window current: the fold mirroring (fold_block ->
---mirror_fold) folds the tree by `:foldclose` in the current window. The diff
---buffer's own `<space>` (M.src_row_action) wraps the call in nvim_win_call
---for exactly that.
---@param tree_buf integer
---@param idx? integer tree row (1-based), default the one under the cursor
---@return boolean?
M.tree_toggle_viewed = function(tree_buf, idx)
  local rows = vim.b[tree_buf].diff_tree_rows
  idx = idx or vim.fn.line('.')
  local row = rows and rows[idx]
  local src_buf = vim.b[tree_buf].diff_tree_src
  if not row or not src_buf or not vim.api.nvim_buf_is_loaded(src_buf) then
    return nil
  end

  local state = viewed_state(src_buf)
  local viewed = not row_viewed(rows, state, idx)

  -- The file rows this press decides: the group's for a dir header, itself for
  -- a file row, and for a hunk row the file it belongs to — whose flag follows
  -- from its hunks rather than from `viewed`.
  local files = {}
  if row.kind == 'dir' then
    files = group_indices(rows, idx)
  elseif row.kind == 'block' then
    files = { idx }
  else
    local b = block_index(rows, idx)
    files = b and { b } or {}
  end

  -- Their state before the press, so only a file that actually changed folds.
  local was = {}
  for _, i in ipairs(files) do
    was[i] = state[viewed_key(rows[i])] == true
  end

  if row.kind == 'hunk' then
    state[viewed_key(row)] = viewed or nil
  else
    for _, i in ipairs(files) do
      state[viewed_key(rows[i])] = viewed or nil
      for _, h in ipairs(hunk_indices(rows, i)) do
        state[viewed_key(rows[h])] = viewed or nil
      end
    end
  end

  -- A file with hunks follows them: viewed exactly when every one of them is.
  -- Applied to every touched file, so a `<space>` on a hunk and one on a file
  -- can never disagree. A file without hunks keeps the flag set above.
  for _, i in ipairs(files) do
    local hunks = hunk_indices(rows, i)
    if #hunks > 0 then
      local all = true
      for _, h in ipairs(hunks) do
        all = all and state[viewed_key(rows[h])] == true
      end
      state[viewed_key(rows[i])] = all or nil
    end
  end

  -- `vim.b` hands back a copy, so the table has to go back in whole.
  vim.b[src_buf].diff_tree_viewed = state
  paint_viewed(tree_buf)
  paint_viewed_src(src_buf, rows)

  local src_win = tree_src_win(tree_buf)
  if src_win then
    for _, i in ipairs(files) do
      local now = state[viewed_key(rows[i])] == true
      if now ~= was[i] then
        fold_block(src_win, i, rows[i].lnum, now, #hunk_indices(rows, i) > 0)
      end
    end

    fold_block(src_win, idx, row.lnum, viewed, false)
  end

  return viewed
end

-- ---------------------------------------------------------------------------
-- Staging from the tree: in a no-arg `:Diff` (the *unstaged* working tree,
-- `diff_stageable`), `<space>` git-adds the row's region instead of toggling
-- the reviewed mark. The region is the hunk under the cursor for a `hunk`
-- row — its whole `@@` section (git coalesces nearby changes into one section
-- whether they look like one or not) —, the whole per-file block for a
-- `block` row, and every block in the group for a `dir` header. The patch is
-- fed to `git apply --cached`, the non-interactive equivalent of `git add -p`;
-- `ga` on the same rows still goes through lib.git.add (interactive).
-- ---------------------------------------------------------------------------

---The patch text for the tree row under the cursor, as `git apply --cached`
---wants it: the `diff --git`/`index`/mode/`---`/`+++` header lines through the
---first hunk, then exactly the row's own `@@` section (a hunk row), or the
---whole section (a block row), or every block of the group (a dir header).
---The hunk counts in the `@@` line match its body only when the section is
---taken whole, so a hunk patch is never a sub-slice of an `@@` block — git
---coalesces nearby changes into one section and that whole section is the
---smallest stageable region.
---@param tree_buf integer
---@param idx? integer tree row (1-based), default the one under the cursor
---@return string? patch nil when there is no row under the cursor
local function row_patch(tree_buf, idx)
  local rows = vim.b[tree_buf].diff_tree_rows
  local src_buf = vim.b[tree_buf].diff_tree_src
  idx = idx or vim.fn.line('.')
  local row = rows and rows[idx]
  if not row or not src_buf or not vim.api.nvim_buf_is_loaded(src_buf) then
    return nil
  end

  local lines = vim.api.nvim_buf_get_lines(src_buf, 0, -1, false)

  -- The whole text of the block row at `bi`: its `diff --git` header through
  -- the end of its last hunk. A treesitter `range` is 0-based with an
  -- exclusive end row: the first 1-based line is `range[1] + 1`, and the end
  -- row `range[3]` (0-based exclusive) is the 1-based line the block's last
  -- line sits on.
  local function block_text(bi)
    local b = rows[bi]
    return table.concat(lines, '\n', b.range[1] + 1, b.range[3])
  end

  -- `git apply` rejects a patch that does not end in a newline ("corrupt
  -- patch"); every branch returns one.
  local function terminated(s)
    return s .. '\n'
  end

  if row.kind == 'dir' then
    local parts = {}
    for _, bi in ipairs(group_indices(rows, idx)) do
      parts[#parts + 1] = block_text(bi)
    end
    return #parts > 0 and terminated(table.concat(parts, '\n')) or nil
  elseif row.kind == 'block' then
    return terminated(block_text(idx))
  end

  local b = block_index(rows, idx)
  if not b then
    return nil
  end
  -- Headers through the `+++` line (everything before the block's first
  -- hunk), then exactly the row's own hunk. `rows[b + 1]` is the block's
  -- first hunk row (we are on one of its hunks; tree_rows drops the block's
  -- own `hunks` list once the hunk rows are emitted, so the flat list is the
  -- source of truth). Same exclusive-end arithmetic as block_text.
  local block = rows[b]
  local head_end = rows[b + 1].lnum - 1
  if head_end < block.range[1] + 1 then
    return nil
  end
  local head = table.concat(lines, '\n', block.range[1] + 1, head_end)
  local body = table.concat(lines, '\n', row.lnum, row.range[3])
  return terminated(head .. '\n' .. body)
end

---Refill a no-arg `:Diff`'s source buffer with a fresh working-tree patch
---(untracked files included, working_tree_patch — the same view patch_tab
---opened, from the directory it diffed) and rebuild its sidebar in place, so
---what was just staged leaves the view. The tree window keeps its width
---(record_tree_ratio / tree_width) and the cursor stays on the same row index
---(clamped), so space-staging walks the remaining hunks of a file naturally.
---Focus ends where it started: in the tree when the press came from there,
---back in the diff window when it came from the diff buffer's own `<space>`.
---@param tree_buf integer
---@param root string work-tree root (`git -C root apply`)
---@param idx integer tree row to put the cursor back on (clamped)
local function refill_working_tree(tree_buf, root, idx)
  local src_buf = vim.b[tree_buf].diff_tree_src
  local from_tree = vim.api.nvim_get_current_buf() == tree_buf
  if not src_buf or not vim.api.nvim_buf_is_loaded(src_buf) then
    return
  end
  local result = working_tree_patch(vim.b[src_buf].diff_dir or root)
  if not result or result.code ~= 0 then
    vim.notify(
      'Diff: git diff failed: ' .. tostring(result and result.stderr or 'not in a git repo'),
      vim.log.levels.WARN
    )
    return
  end
  -- git's stdout ends each line with `\n`; nvim_buf_set_lines wants lines
  -- without. An empty diff (everything staged) collapses to no lines, which
  -- parse to zero blocks.
  local lines = vim.split(result.stdout or '', '\n', { plain = true })
  if lines[#lines] == '' then
    lines[#lines] = nil
  end
  local modifiable = vim.bo[src_buf].modifiable
  vim.bo[src_buf].modifiable = true
  vim.api.nvim_buf_set_lines(src_buf, 0, -1, false, lines)
  vim.bo[src_buf].modifiable = modifiable

  -- The tree window must still exist (it does — nothing closed it yet), and
  -- the rebuild needs its source window: grab both before the close wipes the
  -- tree buffer's bookkeeping.
  local src_win = vim.b[tree_buf].diff_tree_src_win
  if not src_win or not vim.api.nvim_win_is_valid(src_win) then
    return
  end
  vim.api.nvim_set_current_win(src_win)
  M.open_tree() -- close the stale sidebar
  M.open_tree() -- reopen it on the fresh text
  local tree_win = vim.api.nvim_get_current_win()
  local rows = vim.b[vim.api.nvim_win_get_buf(tree_win)].diff_tree_rows
  if rows and #rows > 0 then
    vim.api.nvim_win_set_cursor(tree_win, { math.min(idx, #rows), 0 })
  end
  if not from_tree then
    vim.api.nvim_set_current_win(src_win)
  end
end

---`<space>` in the tree of a no-arg `:Diff` (the unstaged working tree):
---stage the region under the cursor — the hunk's `@@` section for a hunk
---row, the whole file for a file row, every file of the group for a dir
---header — by feeding that patch to `git apply --cached` (the non-interactive
---equivalent of `git add -p`). Success refills the diff
---(refill_working_tree), so the staged region leaves the tree and the next
---one lands under the cursor. Exposed for the headless test.
---@param tree_buf integer
---@param idx? integer tree row (1-based), default the one under the cursor
---@return boolean? ok true when staged
M.tree_stage_row = function(tree_buf, idx)
  local src_buf = vim.b[tree_buf].diff_tree_src
  if not src_buf or not vim.b[src_buf].diff_stageable then
    return nil
  end
  idx = idx or vim.fn.line('.')
  local patch = row_patch(tree_buf, idx)
  if not patch then
    return nil
  end

  -- Patch paths are root-relative (git's `i/` / `w/` prefixes are gone from
  -- the tree rows): run apply from the work-tree root, resolved through
  -- lib.git.root like every other path the module turns into a real one.
  local root = require('lib.git').root(vim.fn.getcwd())
  if not root then
    vim.notify('Diff: not in a git repo', vim.log.levels.WARN)
    return nil
  end

  local rows = vim.b[tree_buf].diff_tree_rows
  local row = rows and rows[idx]
  local result = vim.system({ 'git', 'apply', '--cached', '-' }, { cwd = root, stdin = patch }):wait()
  if result.code ~= 0 then
    local err = vim.trim(result.stderr or '')
    vim.notify('Diff: git apply failed' .. (err ~= '' and (': ' .. err) or ''), vim.log.levels.WARN)
    return nil
  end

  -- Dir rows carry no path (see M.tree_rows); the others name their file.
  local what
  if row then
    if row.kind == 'dir' then
      what = #group_indices(rows, idx) .. ' files'
    elseif row.kind == 'hunk' then
      what = 'hunk in `' .. row.path .. '`'
    else
      what = '`' .. row.path .. '`'
    end
  end
  vim.notify('Diff: staged ' .. (what or 'region'), vim.log.levels.INFO)

  refill_working_tree(tree_buf, root, idx)
  return true
end

---`<space>` in the **diff buffer**: the same row action the tree binds, on the
---section the diff cursor sits in (the deepest one — a hunk over its file).
---Stages it in a no-arg `:Diff` (`diff_stageable`), toggles its viewed mark
---otherwise, so the review flow works from either window without hopping to
---the sidebar. The tree holds the rows and the marks, so it has to be open;
---`s` toggles it from here.
---
---Unlike the tree's `<space>` this leaves the cursor where it is: in the tree
---the press advances a row, here advancing would scroll the diff away from
---what was just marked.
---@param src_buf integer diff buffer (0 resolves to the current one)
---@return boolean? the new viewed flag, or true when staged
M.src_row_action = function(src_buf)
  src_buf = src_buf == 0 and vim.api.nvim_get_current_buf() or src_buf
  local tree_win = vim.b[src_buf].diff_tree_win
  if not tree_win or not vim.api.nvim_win_is_valid(tree_win) then
    vim.notify('Diff: no file/hunk tree open (`s` opens it)', vim.log.levels.WARN)
    return nil
  end
  local tree_buf = vim.api.nvim_win_get_buf(tree_win)
  local rows = vim.b[tree_buf].diff_tree_rows
  local idx = rows and M.tree_row_containing(rows, vim.fn.line('.') - 1)
  if not idx then
    return nil
  end
  -- Staging switches windows (refill_working_tree rebuilds the sidebar), which
  -- nvim_win_call forbids; it needs no window context anyway. The viewed
  -- toggle does: its fold mirroring runs `:foldclose` in the current window,
  -- which has to be the tree's.
  if vim.b[src_buf].diff_stageable then
    return M.tree_stage_row(tree_buf, idx)
  end
  return vim.api.nvim_win_call(tree_win, function()
    return M.tree_toggle_viewed(tree_buf, idx)
  end)
end

---Focus the section under the tree cursor in the diff window: park it at the
---top of the window (`zt`, which honours the window's 'scrolloff'). Folds are
---left exactly as they are — hovering is a scroll, not an edit of the fold
---state; `zo`/`zO` on the row is how you open one. Focus stays in the tree, so
---hover still isn't a jump. A block row also lights up
---lib.diff_filepath's overlay bar on its hover palette — the header line's
---visible pixels belong to that extmark, whose virt_text chunks no second
---extmark can restyle; a hunk row highlights its own `@@` header line (the
---`location` node) with a HOVER_NS extmark instead.
---Finally nvim-treesitter-context is refreshed for the diff window
---(refresh_context), so a hovered hunk keeps its `diff --git` header pinned
---above it. Exposed as M.tree_focus for the headless integration test
---(CursorMoved never fires under --headless).
M.tree_focus = function(tree_buf, tree_win)
  local row = vim.fn.line('.')
  local rows = vim.b[tree_buf].diff_tree_rows
  local r = rows and rows[row]
  local src_buf = vim.b[tree_buf].diff_tree_src
  if not r or not src_buf or not vim.api.nvim_buf_is_loaded(src_buf) then
    return
  end

  -- Block rows — and dir headers, which park their first file — light up that
  -- file's bar; a hunk row drops it back to the normal palette and marks its
  -- own `@@` header line instead (the `location` node), so both row kinds show
  -- the same hover surface (`DiffFileBarHover` / `DiffHunkHover` share
  -- Visual's background, see after/plugin/diff-colors.lua). The file bar has
  -- to carry its own hover palette because no extmark can restyle another
  -- extmark's virt_text; a hunk header is plain buffer text, so a bg-only
  -- extmark over it is enough — and keeps the treesitter foreground.
  filepath_bar().set_hover(src_buf, r.kind ~= 'hunk' and r.lnum - 1 or nil)
  vim.api.nvim_buf_clear_namespace(src_buf, HOVER_NS, 0, -1)
  if r.kind == 'hunk' and r.location then
    local lrow, lcol, lerow, lecol = unpack(r.location)
    vim.api.nvim_buf_set_extmark(src_buf, HOVER_NS, lrow, lcol, {
      end_row = lerow,
      end_col = lecol,
      hl_group = 'DiffHunkHover',
    })
  end

  -- The diff window's cursor has to move to the section: nvim keeps a window's
  -- cursor on screen, so a topline that would scroll it out of view is simply
  -- undone — which is why setting topline alone (the previous reveal-if-off-
  -- screen scroll) did nothing for distant sections.
  local src_win = vim.b[tree_buf].diff_tree_src_win
  if not src_win or not vim.api.nvim_win_is_valid(src_win) then
    local wins = vim.fn.win_findbuf(src_buf)
    src_win = wins[1]
    vim.b[tree_buf].diff_tree_src_win = src_win
  end
  if src_win then
    -- Cursor first, and from outside nvim_win_call: moving a non-current
    -- window's cursor fires no CursorMoved, so the source->tree sync autocmd
    -- can't loop back on it.
    vim.api.nvim_win_set_cursor(src_win, { r.lnum, 0 })
    vim.api.nvim_win_call(src_win, function()
      -- Park the section on top, on every hover and not only when it is
      -- off-screen. 'scrolloff' keeps its usual margin of context above it —
      -- which is also the room nvim-treesitter-context's float needs, so its
      -- sticky lines land above the section instead of covering it.
      vim.cmd('normal! zt')
    end)
    -- After the scroll: the context is computed from the window's topline.
    refresh_context(src_win)
  end
end

---`J` / `K` in the tree: scroll the diff window down / up without moving focus
---out of the sidebar. One line per press, `v:count` lines with a count (`5J`),
---and the sticky context is recomputed afterwards like it is on hover — the
---plugin only tracks the current window, which this never is.
---
---`normal! <C-e>` has to run through nvim_win_call, so the diff window is
---briefly current and 'scrolloff' can drag its cursor along. That would fire
---CursorMoved for the patch buffer, sync the tree cursor onto whatever row now
---holds it, and let that row's hover park its section back on top
---(M.tree_focus's `zt`) — undoing the scroll. `scrolling` suppresses the sync
---for the tick the scroll happens in; it is cleared from vim.schedule because
---CursorMoved fires after this returns, not inside nvim_win_call.
---@param tree_buf integer
---@param down boolean
M.tree_scroll = function(tree_buf, down)
  local src_win = tree_src_win(tree_buf)
  if not src_win then
    return
  end
  local keys = vim.v.count1 .. require('lib.keys').termcodes(down and '<C-e>' or '<C-y>')
  scrolling = true
  vim.api.nvim_win_call(src_win, function()
    vim.cmd('normal! ' .. keys)
  end)
  refresh_context(src_win)
  vim.schedule(function()
    scrolling = false
  end)
end

---Toggle the diff tree sidebar for the current buffer: a left-side vertical
---split grouping the patch by parent directory — a `dir` header per directory,
---its files under it (` <status> <icon> <name>   +N -M`), and
---each file's `hunk`s (`@@` lines) under that. It opens at the width it had
---when it was last closed for this buffer (tree_width). Focus (CursorMoved)
---parks the section at the top of the diff window; <CR> jumps there; `<space>`
---flags a row as viewed and folds a file that is; the
---diff buffer's own cursor keeps the tree in sync. Native expr folding follows
---the levels (`zc` on a directory hides its files, on a file its hunks).
---Requires the current buffer to parse
---as `diff` (the git->diff alias in after/plugin/autocmds.lua makes fugitive
---patch buffers qualify).
M.open_tree = function()
  local src_buf = vim.api.nvim_get_current_buf()

  -- Toggle off: close the tree window this buffer already owns.
  local existing = vim.b[src_buf].diff_tree_win
  if existing and vim.api.nvim_win_is_valid(existing) then
    record_tree_ratio(src_buf, existing)
    vim.api.nvim_win_close(existing, true)
    vim.b[src_buf].diff_tree_win = nil
    if vim.b[src_buf].diff_tree_group then
      pcall(vim.api.nvim_del_augroup_by_id, vim.b[src_buf].diff_tree_group)
      vim.b[src_buf].diff_tree_group = nil
    end
    return
  end

  local ok, rows = pcall(M.tree_rows, src_buf)
  if not ok then
    vim.notify('DiffTree: ' .. tostring(rows), vim.log.levels.WARN)
    return
  end
  if #rows == 0 then
    vim.notify('DiffTree: no diff sections in this buffer', vim.log.levels.INFO)
    return
  end

  local src_win = vim.api.nvim_get_current_win()

  local width = tree_width(src_buf, src_win)
  local lines = {}
  for _, r in ipairs(rows) do
    lines[#lines + 1] = render_row(r, width - 1)
  end

  vim.cmd('leftabove ' .. width .. 'vnew')
  local tree_win = vim.api.nvim_get_current_win()
  local tree_buf = vim.api.nvim_get_current_buf()

  vim.bo[tree_buf].buftype = 'nofile'
  vim.bo[tree_buf].buflisted = false
  vim.bo[tree_buf].bufhidden = 'wipe'
  vim.bo[tree_buf].swapfile = false
  vim.bo[tree_buf].filetype = 'diff-tree'
  vim.bo[tree_buf].modifiable = true
  vim.api.nvim_buf_set_lines(tree_buf, 0, -1, false, lines)
  -- Row colours: group headers as directories, hunk rows dimmed, and on a file
  -- row its status letter and mini.icons glyph in their own groups (the label
  -- and summary keep the default look). The tree buffer is wiped on close, so
  -- these marks need no explicit teardown.
  for i, r in ipairs(rows) do
    local line = lines[i]
    local function mark(col, end_col, hl)
      if hl and col < #line then
        vim.api.nvim_buf_set_extmark(tree_buf, TREE_NS, i - 1, col, {
          end_row = i - 1,
          end_col = math.min(end_col, #line),
          hl_group = hl,
        })
      end
    end
    if r.kind == 'dir' then
      mark(0, #line, 'Directory')
    elseif r.kind == 'hunk' then
      mark(0, #line, 'Comment')
    else
      -- ` M name`: the letter is line[2] (1-based col 2), the glyph follows it.
      mark(1, 2, STATUS_HL[r.status])
      if r.icon ~= '' then
        mark(3, 3 + #r.icon, r.icon_hl)
      end
      -- The ` +N -M` change counts (three spaces behind the name) get the
      -- default diff washes: `+N` green, `-M` red, so the counts read like
      -- the lines they count — the same chips the status letter already wears.
      local summary = vim.trim(r.summary)
      if summary ~= '' then
        -- render_row appends the summary whole (only the label is truncated),
        -- so it is always the line's last `#summary` cells.
        local s0 = #line - #summary
        -- Two independent matches (Lua patterns have no non-capturing groups,
        -- and `(...)?` after a capture misbehaves): `+N`, then a trailing `-M`.
        local adds = summary:match('^%+(%d+)')
        local dels = summary:match('%-%d+$')
        if adds then
          mark(s0, s0 + 1 + #adds, 'DiffAdd')
          if dels then
            mark(s0 + 2 + #adds, s0 + #summary, 'DiffDelete')
          end
        else
          mark(s0, s0 + #summary, 'DiffDelete') -- deletion-only (`-M`)
        end
      end
    end
  end
  vim.bo[tree_buf].modifiable = false

  -- Buffer vars first: M.tree_foldexpr reads `diff_tree_rows`, and setting
  -- 'foldmethod' evaluates the foldexpr right away — with the rows still
  -- unset every line came back level 0 and the cached result never got
  -- invalidated (nothing edits this buffer afterwards), so no row folded.
  vim.b[tree_buf].diff_tree_rows = rows
  vim.b[tree_buf].diff_tree_src = src_buf
  vim.b[tree_buf].diff_tree_src_win = src_win
  vim.b[src_buf].diff_tree_win = tree_win

  vim.wo[tree_win].wrap = false
  -- No number column: 30-odd columns are all label, and the rows are their own
  -- index (both 'number' and 'relativenumber', or the latter still paints one).
  vim.wo[tree_win].number = false
  vim.wo[tree_win].relativenumber = false
  vim.wo[tree_win].foldmethod = 'expr'
  vim.wo[tree_win].foldexpr = 'v:lua.lib.Diff.tree_foldexpr()'
  vim.wo[tree_win].foldlevel = 99

  local group = vim.api.nvim_create_augroup('lib.diff.tree.' .. src_buf, { clear = true })
  vim.b[src_buf].diff_tree_group = group

  local function close_tree()
    record_tree_ratio(src_buf, tree_win)
    if vim.api.nvim_win_is_valid(tree_win) then
      vim.api.nvim_win_close(tree_win, true)
    end
    if vim.api.nvim_buf_is_loaded(src_buf) then
      filepath_bar().set_hover(src_buf, nil)
      vim.api.nvim_buf_clear_namespace(src_buf, HOVER_NS, 0, -1)
      vim.b[src_buf].diff_tree_win = nil
      vim.b[src_buf].diff_tree_group = nil
    end
    pcall(vim.api.nvim_del_augroup_by_id, group)
  end

  -- <CR> jumps to the section; q and s close the tree (`s` is the same toggle
  -- as in the diff buffer, see after/ftplugin/git.lua, so one key opens and
  -- closes it from either side); ga stages the row's file; gf opens it (see
  -- open_file); <space> flags the row as viewed; the z fold commands fold the
  -- diff buffer (and mirror onto the tree).
  vim.keymap.set('n', '<CR>', function()
    jump_to_row(tree_buf)
  end, { buffer = tree_buf, desc = 'Diff tree: jump to section' })
  vim.keymap.set('n', 'q', close_tree, { buffer = tree_buf, desc = 'Diff tree: close' })
  vim.keymap.set('n', 's', close_tree, { buffer = tree_buf, desc = 'Diff tree: close (toggle)' })
  vim.keymap.set('n', 'ga', function()
    M.tree_stage(tree_buf)
  end, { buffer = tree_buf, desc = "Diff tree: git add the row's file" })
  vim.keymap.set('n', 'gf', function()
    M.tree_open_file(tree_buf)
  end, { buffer = tree_buf, desc = "Diff tree: open the row's file" })
  -- `<space>` is the leader key, but buffer-locally here it is the row action:
  -- in a no-arg `:Diff` (the *unstaged* working tree, `diff_stageable`) it
  -- git-adds the row's region (M.tree_stage_row); everywhere else it is the
  -- viewed toggle. No `<leader>` mapping is worth having in a nomodifiable
  -- list of sections, and the staging/review flow wants one key under the
  -- thumb. Note the viewed toggle advances with `j`; staging instead refills
  -- the diff, which re-renders the tree with the next region at the cursor.
  vim.keymap.set('n', '<space>', function()
    local src = vim.b[tree_buf].diff_tree_src
    if src and vim.b[src].diff_stageable then
      M.tree_stage_row(tree_buf)
    else
      M.tree_toggle_viewed(tree_buf)
      vim.cmd.norm('j')
    end
  end, { buffer = tree_buf, desc = 'Diff tree: stage the row (unstaged diff) or toggle viewed' })
  -- J/K scroll the diff window from here (`J` joins lines and `K` looks up a
  -- keyword — neither has any use in a nomodifiable list of sections).
  vim.keymap.set('n', 'J', function()
    M.tree_scroll(tree_buf, true)
  end, { buffer = tree_buf, desc = 'Diff tree: scroll the diff down' })
  vim.keymap.set('n', 'K', function()
    M.tree_scroll(tree_buf, false)
  end, { buffer = tree_buf, desc = 'Diff tree: scroll the diff up' })
  for key in pairs(TREE_FOLD_ACTIONS) do
    vim.keymap.set('n', key, function()
      M.tree_fold(tree_buf, key)
    end, { buffer = tree_buf, desc = 'Diff tree: ' .. key .. ' in the diff buffer' })
  end

  -- Hover (tree cursor moves): scroll the source section to the top.
  vim.api.nvim_create_autocmd('CursorMoved', {
    group = group,
    buffer = tree_buf,
    callback = function()
      M.tree_focus(tree_buf, tree_win)
    end,
  })

  -- Bidirectional: source cursor moves -> move tree cursor to the containing
  -- section (deepest first: hunk over block), and paint that row in the tree
  -- (ACTIVE_NS) so the sidebar shows where the diff cursor is while the diff
  -- window has focus.
  vim.api.nvim_create_autocmd('CursorMoved', {
    group = group,
    buffer = src_buf,
    callback = function()
      if not vim.api.nvim_buf_is_loaded(tree_buf) or not vim.api.nvim_win_is_valid(tree_win) then
        pcall(vim.api.nvim_del_augroup_by_id, group)
        return
      end
      -- Only follow a cursor the *user* moved in the diff window. A J/K scroll
      -- from the tree moves it too ('scrolloff' pushes it along), and syncing
      -- the tree onto that row would hover it and scroll right back. Two
      -- checks, for the two orderings: while nvim_win_call runs the diff window
      -- is the current one and `scrolling` is what says why; once it returns,
      -- focus is still in the tree, and a CursorMoved from there isn't ours to
      -- act on either.
      if scrolling or vim.api.nvim_get_current_win() == tree_win then
        return
      end
      local idx = M.tree_row_containing(vim.b[tree_buf].diff_tree_rows, vim.fn.line('.') - 1)
      if idx then
        vim.api.nvim_win_set_cursor(tree_win, { idx, 0 })
      end
      paint_active(tree_buf, tree_win)
    end,
  })

  -- Coming back to the diff window repaints the active row (hover, while the
  -- tree was focused, parked the source cursor somewhere without firing
  -- CursorMoved). Entering the tree clears it: its own cursorline takes over.
  vim.api.nvim_create_autocmd('WinEnter', {
    group = group,
    buffer = src_buf,
    callback = function()
      paint_active(tree_buf, tree_win)
    end,
  })
  vim.api.nvim_create_autocmd('WinEnter', {
    group = group,
    buffer = tree_buf,
    callback = function()
      paint_active(tree_buf, tree_win)
    end,
  })

  -- Leaving the tree drops the hover marks: the block's bar back to its normal
  -- palette, the hunk header's highlight away.
  vim.api.nvim_create_autocmd('BufLeave', {
    group = group,
    buffer = tree_buf,
    callback = function()
      if vim.api.nvim_buf_is_loaded(src_buf) then
        filepath_bar().set_hover(src_buf, nil)
        vim.api.nvim_buf_clear_namespace(src_buf, HOVER_NS, 0, -1)
      end
    end,
  })

  -- Close the tree when the diff buffer is hidden/unloaded.
  vim.api.nvim_create_autocmd({ 'BufHidden', 'BufUnload' }, {
    group = group,
    buffer = src_buf,
    callback = close_tree,
  })

  -- Marks from an earlier open of this diff buffer, restored (and the folds
  -- of the files they viewed are still closed from then).
  paint_viewed(tree_buf)
  paint_viewed_src(src_buf, rows)

  -- Show the first row and focus its section.
  vim.api.nvim_win_set_cursor(tree_win, { 1, 0 })
  M.tree_focus(tree_buf, tree_win)
end

return M
