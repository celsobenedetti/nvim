--- Diff: structure over a fugitive `filetype=git` patch buffer, located with
--- the `diff` treesitter grammar (after/plugin/autocmds.lua aliases it onto
--- `git`, the filetype fugitive hardcodes on its patch buffers — :Git diff,
--- :Git show, :Diff's own tab, :Git log -p, …).
---
--- Three consumers:
--- - `:DiffTree` (after/plugin/DiffTree.lua, M.open_tree) — a left-side tree
---   sidebar grouping the buffer's per-file `block`s and their `hunk`s by
---   parent directory, with hover/fold/stage/viewed-mark interaction
---   (docs/diff-tree.md).
--- - Auto-refresh (M.attach_refresh, M.refresh_patch) — re-runs the buffer's
---   own diff in place when the worktree or index moves, so a patch buffer
---   stays current the way fugitive's status buffer does
---   (docs/diff-refresh.md).
--- - Per-file navigation shared with after/ftplugin/git.lua's patch-buffer
---   keymaps and lib.remark_diff: M.goto_node, M.cursor_block_path,
---   M.hunk_rows, M.file_location, M.open_cursor_file.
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

---What git writes for the absent side of a file that was added or deleted.
---A path equal to it is not a path: it is how the patch says the file is not
---there on that side.
local DEV_NULL = '/dev/null'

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
---glyph + hl, and the `+N -M` change summary. Shared by M.tree_rows and
---the inline filepath bars (lib.diff_filepath).
---@param bufnr number
---@return table[] blocks {row, lnum, path, deleted, icon, icon_hl, adds, dels, summary}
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
      -- `+++ b/x` when present (cleanest), except for a deletion, where git
      -- writes `+++ /dev/null` and the file's name survives only on the
      -- `diff --git` command line -- the same fall-back block_path makes for
      -- the tree, which is why the sidebar has always named these correctly
      -- while the bar read `/dev/null`.
      local new_node = match[new_cap] and match[new_cap][1]
      local path = new_node and new_path(new_node, bufnr) or ''
      local deleted = path == DEV_NULL
      if path == '' or deleted then
        local file_node = match[file_cap] and match[file_cap][1]
        path = file_node and new_path(file_node, bufnr) or ''
      end
      local icon, icon_hl = file_icon(path)
      local s = stats[block:start()]
      local adds = s and s.adds or 0
      local dels = s and s.dels or 0
      blocks[#blocks + 1] = {
        row = block:start(),
        lnum = block:range() + 1,
        path = path,
        deleted = deleted,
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

---How many files a patch buffer touches — the winbar's `Files changed N`
---(after/plugin/winbar.lua, docs/diff-winbar.md).
---
---Counts header lines instead of parsing the buffer, because the winbar is a
---`%!` expression: it is re-evaluated on every redraw, for every window. On a
---200-file patch M.parse_blocks costs ~20.7ms and this costs ~0.34ms, and
---even that is only paid once per edit — the result is cached against
---`b:changedtick`, so a redraw that changed no text costs a variable read.
---(Setting a buffer variable does not bump changedtick; only text does.)
---
---A line starting with `diff ` at column 0 is always a file header: every
---content line in a unified diff carries a ` `, `+` or `-` prefix, and commit
---message bodies are indented. So this also counts `diff --cc` (merge
---commits), which the count from M.parse_blocks includes too.
---@param bufnr number patch buffer
---@return integer files
M.file_count = function(bufnr)
  if not vim.api.nvim_buf_is_loaded(bufnr) then
    return 0
  end
  local tick = vim.b[bufnr].changedtick
  if vim.b[bufnr].diff_file_count_tick == tick then
    return vim.b[bufnr].diff_file_count
  end

  local count = 0
  for _, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
    if line:sub(1, 5) == 'diff ' then
      count = count + 1
    end
  end

  vim.b[bufnr].diff_file_count = count
  vim.b[bufnr].diff_file_count_tick = tick
  return count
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
-- buffer on the left, in two levels — a directory group header per parent dir
-- (`lua/lib/`) and the files changed in it (`  M <icon> Diff.lua   +40 -8`,
-- basename only, summary three spaces behind it). One row per file: hunks
-- stay inside the diff buffer, walked with M.goto_node('hunk', ...)
-- (`]]`/`[[`), never shown in the sidebar.
-- Focus (CursorMoved) parks the section at the top of the diff window (folds
-- are left as they are); <CR> jumps there; J/K scroll the diff from here; the diff buffer's own cursor keeps
-- the tree in sync (bidirectional, painting the matching row while the diff
-- window is focused). Native expr folding matches the levels: a
-- directory folds away its files. `<space>` flags a row as
-- viewed (GitHub's review checkbox) and collapses a file once it is.
-- ---------------------------------------------------------------------------

local TREE_NS = vim.api.nvim_create_namespace('lib.diff.tree')

---True while a `J`/`K` scroll is driving the diff window, so the source->tree
---sync autocmd can sit that tick out (see M.tree_scroll).
local scrolling = false

---Colours the rows flagged as reviewed (`<space>`, M.tree_toggle_viewed). Its
---own namespace, so repainting them never touches TREE_NS's row colours.
local VIEWED_NS = vim.api.nvim_create_namespace('lib.diff.tree.viewed')

---Marks the DiffTree row the *diff buffer's* cursor is in, painted while the
---diff window is focused. Cursorline only draws in the
---focused window, so reading the diff would otherwise leave the sidebar's
---rows visually static even though the tree cursor tracks along. Its own
---namespace, so repainting it never touches TREE_NS's row colours or
---VIEWED_NS's viewed dims.
local ACTIVE_NS = vim.api.nvim_create_namespace('lib.diff.tree.active')

---Sits below the row-colour marks' default (4096) but above nothing else in
---the tree buffer: it only ever paints a background, and a file row's status
---letter and counts keep their colours on top of the wash, exactly as they do
---under the tree's own cursorline while the tree is focused.
local ACTIVE_PRIORITY = 2000

---Gutter glyph for a viewed row. It takes the first of the two blank columns
---every row kind is rendered with (render_row, GUTTER below), so the mark
---costs no width and shifts nothing
---— and it is real buffer text rather than an overlay extmark, because a
---closed fold ('foldtext' empty) draws the line but drops its virtual text,
---which is exactly the state a viewed file collapses into.
local VIEWED_ICON = '󰄵'

---The checkbox a file's bar wears in the patch buffer (lib.diff_filepath):
---the tree's own glyph when ticked, its empty twin when not. Unlike the
---tree's gutter, which stays blank for an unviewed row, the bar
---shows the box either way -- nothing else on that line says the file *can*
---be marked, and a placeholder of the same width means ticking one shifts
---nothing. Both are single cells ('strdisplaywidth' 1).
M.viewed_icon = VIEWED_ICON
M.unviewed_icon = '󰄱'

---The icon a **deleted** file's bar wears in place of a filetype glyph
---(nf-cod-diff_removed, one cell). There is no file left to name a type for,
---and a deletion is the one change worth spotting without reading the
---counts -- so it gets the one icon in the bar that is not about what the
---file is.
M.deleted_icon = ''

---The blank gutter every row is rendered with, and what a viewed row's looks
---like instead. **Two cells, not one**: the glyph needs a space after it or it
---runs into the row's first character, and the blank has to be just as wide or
---ticking a row would shift its text.
local GUTTER = '  '
local VIEWED_GUTTER = VIEWED_ICON .. ' '

---Above the 4096 extmarks default, so a viewed row dims the status letter and
---icon TREE_NS painted (at the default priority) as well as its label.
local VIEWED_PRIORITY = 4200

---Highlight for a block row's status letter. `Changed` is nvim's built-in one
---(foreground-only, and a rename is a change of name, hence `R` too); the
---added/removed pair is ours, because nvim's `Added`/`Removed` are background
---washes and nothing in this sidebar should wear a background it did not ask
---for (after/plugin/diff-colors.lua). They are the same groups the `+N -M`
---counts use: an `A` and a `+N` mean the same thing.
local STATUS_HL = { A = 'DiffTreeAdd', D = 'DiffTreeDel', M = 'Changed', R = 'Changed' }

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
  if new_file_text and new_file_text ~= DEV_NULL then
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
      old_null = new_path(child, bufnr) == DEV_NULL
    elseif t == 'new_file' then
      new_null = new_path(child, bufnr) == DEV_NULL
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

---Every hunk's rows, grouped under the `block` (file) that owns them, for
---lib.diff_syntax's best-effort real-language syntax highlighting: a context
---row belongs to both sides of a change, a deletion only the old side, an
---addition only the new side -- exactly what reconstructing an old/new source
---fragment per hunk needs, and what the caller can't get from M.parse_blocks
---(file-level only, no row detail). Skips blocks with no resolvable path
---(binary/rename-only sections) and hunks with no `changes` node.
---@param bufnr number
---@return table[] { path, hunks: { { kind: 'context'|'addition'|'deletion', row: number }[] }[] }[]
M.hunk_rows = function(bufnr)
  local ok, tree = pcall(function()
    return vim.treesitter.get_parser(bufnr):parse()[1]
  end)
  if not ok or not tree then
    return {}
  end

  local files = {}
  for _, block in ipairs(collect_nodes(tree:root(), 'block')) do
    local path = block_path(block, bufnr)
    if path ~= '' then
      local hunks = {}
      for _, hunk in ipairs(collect_nodes(block, 'hunk')) do
        local changes
        for child in hunk:iter_children() do
          if child:type() == 'changes' then
            changes = child
            break
          end
        end
        if changes then
          local rows = {}
          for child in changes:iter_children() do
            local kind = child:type()
            if kind == 'context' or kind == 'addition' or kind == 'deletion' then
              rows[#rows + 1] = { kind = kind, row = child:start() }
            end
          end
          if #rows > 0 then
            hunks[#hunks + 1] = rows
          end
        end
      end
      if #hunks > 0 then
        files[#files + 1] = { path = path, hunks = hunks }
      end
    end
  end
  return files
end

---`<Tab>` in a patch buffer (after/ftplugin/git.lua): toggle the whole file's
---changes open/closed, wherever the cursor sits inside its section -- a hunk
---body line, context, or the `diff --git` header alike. The `diff` grammar's
---folds (folds.scm: `block`/`hunks`/`hunk`) nest a file's hunks inside its
---block, and a fold's own header line is the only row where it is the
---*innermost* enclosing fold (deeper inside, a hunk's own fold is), so the
---command targets the block's start line specifically -- same trick as
---fold_block() for the DiffTree's viewed toggle. No-op outside every block,
---and when folds are off (`foldlevel` 0 there).
M.toggle_cursor_block_fold = function()
  local bufnr = vim.api.nvim_get_current_buf()
  local block = block_at(bufnr, vim.fn.line('.') - 1)
  if not block then
    return
  end
  local lnum = block:start() + 1
  if vim.fn.foldlevel(lnum) == 0 then
    return
  end
  local cmd = vim.fn.foldclosed(lnum) == -1 and 'foldclose' or 'foldopen'
  pcall(vim.cmd, lnum .. cmd)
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
---(`:Diff`'s dedicated tab has no window to open into: the fugitive summary,
---the patch, and the sidebar when it's open are all spoken for).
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

---Two levels of rows for the diff tree sidebar, in one flat list: a `dir`
---group header per parent directory, and the `block` (file) rows of that
---directory under it. One row per file — hunks stay inside the diff buffer,
---walked with M.goto_node('hunk', ...), never shown here.
---
---Files are grouped by `dir_of(path)` in first-appearance order, and each
---group keeps document order. Grouping by key rather than by consecutive runs
---matters because git's path sort interleaves them: `a/b.txt`, `a/bb/z.txt`,
---`a/c.txt` would otherwise open `a/` twice.
---
---Every row carries:
--- * `lnum` — the 1-based jump target: a block's `diff --git` header, and for
---   a dir its first file's header (hover, `<CR>`).
--- * `range` — the node's 0-based span (its hunks included), used for
---   containment (M.tree_row_containing) and for hover's unfold; a dir
---   borrows its first file's.
--- * `path` — the full path.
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

  -- Pass 1: one entry per file section, in document order.
  local files = {}
  local function walk(node)
    for child in node:iter_children() do
      if child:type() == 'block' then
        local path = block_path(child, bufnr)
        local s = stats[child:start()]
        local icon, icon_hl = file_icon(path)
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
        }
      else
        walk(child)
      end
    end
  end
  walk(root)

  -- Pass 2: group header, then that group's files.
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
      rows[#rows + 1] = f
    end
  end
  return rows
end

---Foldexpr for the tree window (`foldmethod=expr`): two levels mirroring the
---rows. A dir header opens level 1, so `zc` on it hides the whole directory;
---file rows sit at that same level — they own no fold of their own here, a
---file's hunks never being shown in the tree. 'foldlevel' 0/1 is therefore
---dirs / everything.
M.tree_foldexpr = function()
  local rows = vim.b.diff_tree_rows
  local r = rows and rows[vim.v.lnum]
  if not r then
    return '0'
  end
  return r.kind == 'dir' and '>1' or '1'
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
---'columns' rather than summing the other windows' widths, so it stays right
---regardless of how many siblings the sidebar has — one (a plain `:Git diff`
---split), two (`:Diff`'s fugitive summary + patch), or more.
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

---Render a tree row into a display line. Columns 0-1 are left blank on every
---kind: they are the gutter M.tree_toggle_viewed paints its glyph into.
--- * dir — the group's path, trailing slash kept, the gutter in front of it.
--- * block — `<status> <icon> <name>   <+N -M>` after the gutter: the
---   directory being the header above it, and the summary three spaces behind
---   the name. The name is truncated (against `text_width`, so a resized
---   sidebar gives it more room) only when the pair would overflow.
---@param row table
---@param text_width integer cells available (the sidebar minus its last cell)
---@return string
local function render_row(row, text_width)
  if row.kind == 'dir' then
    return GUTTER .. row.dir
  end
  local icon = row.icon ~= '' and (row.icon .. ' ') or ''
  local label = GUTTER .. row.status .. ' ' .. icon .. row.name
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

---Tree row (1-based) whose range contains the given 0-based source row, or
---nil. A file's range covers its hunks too, so a source row anywhere in its
---section (headers or any of its hunks alike) maps to that one file row.
---@param rows table[]
---@param srow integer
---@return integer?
M.tree_row_containing = function(rows, srow)
  for i = #rows, 1, -1 do
    -- Dir headers borrow their first file's range; that file's own row comes
    -- later in the list, so it is the deeper (and only) match this returns.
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
---diff window (not the tree) is focused. Painted only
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
  -- priority below the row-colour marks so a file row's status letter keeps
  -- its colour on top, as it does under the tree's own cursorline.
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
---as `ga` in a normal buffer or in the patch buffer itself). Focus moves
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
---file or dir row on line 1 (their `lnum` is a `diff --git` header). Exposed
---for the headless test.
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
---   hunks' own folds in the diff buffer, which never show as rows here).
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
---row folds its whole `diff --git` block (its hunks included, recursively with
---the bang variants) in the diff buffer, and a directory header every block in
---its group. Only the dir row mirrors the new state onto its own fold here
---(see M.tree_foldexpr): a closed directory hides its files, but a file row
---owns no fold of its own in the tree to mirror onto — the diff buffer is the
---only place its hunks ever fold.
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
    local close = spec.close
    if spec.toggle then
      close = vim.fn.foldclosed(r.lnum) == -1
    end
    -- Already open/closed in that direction is an E490 from :foldopen /
    -- :foldclose; a repeated press is a no-op, not something to report.
    pcall(vim.cmd, string.format('%d%s%s', r.lnum, close and 'foldclose' or 'foldopen', spec.bang and '!' or ''))
    return close
  end)

  -- A file row owns no fold in the tree (see M.tree_foldexpr), so there is
  -- nothing here left to mirror onto: the fold just worked in the diff buffer.
  return closed
end

-- ---------------------------------------------------------------------------
-- Viewed rows: a GitHub-review-style "I have looked at this" flag per file,
-- toggled with `<space>` in the tree. The state lives on the *diff*
-- buffer (`vim.b.diff_tree_viewed`), so closing and reopening the sidebar keeps
-- every mark and a fresh `:Diff` starts clean.
-- ---------------------------------------------------------------------------

---Put a file's `diff --git` block into `closed` in the diff buffer — the pair
---`zc` / `zo` moves on its row (M.tree_fold), with the same guard: a section
---with no fold at all (folds off) is skipped, and one already in the wanted
---state is left alone (`:foldclose` on a closed fold climbs to the *enclosing*
---one). The tree owns no fold of its own for a file row (only a directory
---header does), so there is nothing to mirror back onto it.
---@param src_win integer
---@param block_lnum integer its `diff --git` line in the diff buffer
---@param closed boolean
local function fold_block(src_win, block_lnum, closed)
  local cmd = closed and 'foldclose' or 'foldopen'
  vim.api.nvim_win_call(src_win, function()
    if vim.fn.foldlevel(block_lnum) ~= 0 and (vim.fn.foldclosed(block_lnum) == -1) == closed then
      pcall(vim.cmd, string.format('%d%s', block_lnum, cmd))
    end
  end)
end

---Key a file's viewed flag is stored under: its path (unique for as long as
---the buffer lives, which is exactly how long the flags do), namespaced so
---the state table can grow other kinds of key later.
---@param path string
---@return string
local function path_key(path)
  return 'f:' .. path
end

---Key a tree row's viewed flag is stored under. Only a file row has one: a
---dir header is derived (viewed when every file in its group is), and a hunk
---row carries no flag of its own.
---@param row table
---@return string?
local function viewed_key(row)
  if row.kind == 'block' then
    return path_key(row.path)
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

---Is the row at `idx` viewed? A file row carries its own flag; a dir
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
      -- Byte width of the gutter as it currently stands: the glyph is
      -- multi-byte, the blank is not, and both carry the trailing space.
      local gutter = vim.startswith(line, VIEWED_ICON) and #VIEWED_GUTTER or #GUTTER
      local want = viewed and VIEWED_GUTTER or GUTTER
      if line:sub(1, gutter) ~= want then
        vim.api.nvim_buf_set_text(tree_buf, i - 1, 0, i - 1, gutter, { want })
        line = vim.api.nvim_buf_get_lines(tree_buf, i - 1, i, false)[1]
      end
      if viewed then
        vim.api.nvim_buf_set_extmark(tree_buf, VIEWED_NS, i - 1, #want, {
          end_col = #line,
          hl_group = 'DiffViewed',
          priority = VIEWED_PRIORITY,
        })
        -- The glyph only, not the space behind it: both groups are
        -- foreground-only, so the gap is invisible either way, but the sign
        -- means *the mark* and stops where it does.
        vim.api.nvim_buf_set_extmark(tree_buf, VIEWED_NS, i - 1, 0, {
          end_col = #VIEWED_ICON,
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
  return viewed_state(bufnr)[path_key(path)] == true
end

---Mirror the flags into the diff buffer: the file flags ride in
---lib.diff_filepath's bar, as one of its chunks (M.file_viewed) — its virt_text
---is one overlay extmark that nothing else can restyle after the fact, so this
---re-renders the whole bar rather than layering a mark over it.
---@param src_buf integer patch buffer
local function paint_viewed_src(src_buf)
  if vim.api.nvim_buf_is_loaded(src_buf) then
    filepath_bar().render(src_buf)
  end
end

---Set the viewed flag of `targets` and mirror it onto every surface that
---shows it: the file's bar in the patch buffer, the gutter of its row in the
---sidebar when one is open, and its fold — a file that just became viewed
---folds shut, the same section `zc` closes, and unfolds when the flag is
---cleared, so what is left open is what is left to review.
---
---The one place the flags are written, for both `<space>` keys
---(M.tree_toggle_viewed from the sidebar, M.toggle_viewed from the patch
---buffer); they differ only in how they work out which files a press decides.
---@param src_buf integer patch buffer — the flags live on it, not on the tree
---@param targets { path: string, lnum: integer }[] file blocks, `lnum` its `diff --git` line
---@param viewed boolean
---@param src_win? integer window showing src_buf, for the folds
local function set_viewed(src_buf, targets, viewed, src_win)
  local state = viewed_state(src_buf)

  -- Only the files this press actually moves fold: a dir header decides its
  -- whole group, most of which may already agree with it.
  local moved = {}
  for _, target in ipairs(targets) do
    local key = path_key(target.path)
    if (state[key] == true) ~= viewed then
      moved[#moved + 1] = target
    end
    state[key] = viewed or nil
  end

  -- `vim.b` hands back a copy, so the table has to go back in whole.
  vim.b[src_buf].diff_tree_viewed = state
  paint_viewed_src(src_buf)

  -- The sidebar is optional (`:Review` opens none), so it is repainted if it
  -- happens to be there rather than being the thing that drives this.
  local tree_win = vim.b[src_buf].diff_tree_win
  if tree_win and vim.api.nvim_win_is_valid(tree_win) then
    paint_viewed(vim.api.nvim_win_get_buf(tree_win))
  end

  if src_win and vim.api.nvim_win_is_valid(src_win) then
    for _, target in ipairs(moved) do
      fold_block(src_win, target.lnum, viewed)
    end
  end
end

---`<space>` in the tree: mark the row under the cursor viewed, or clear it
---again. GitHub's review checkbox, with its propagation: a **file** row
---decides itself, a **dir** header its whole group at once.
---
---Returns the new flag of the row (nil when the row under the cursor decides
---no files — none at all, or a hunk row, which has no flag of its own).
---Exposed for the headless test.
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

  local viewed = not row_viewed(rows, viewed_state(src_buf), idx)

  -- The file rows this press decides: the group's for a dir header, itself
  -- for a file row.
  local targets = {}
  for _, i in ipairs(row.kind == 'dir' and group_indices(rows, idx) or { idx }) do
    if rows[i].kind == 'block' then
      targets[#targets + 1] = { path = rows[i].path, lnum = rows[i].lnum }
    end
  end
  if #targets == 0 then
    return nil
  end

  set_viewed(src_buf, targets, viewed, tree_src_win(tree_buf))
  return viewed
end

---`<space>` in the patch buffer itself: toggle the viewed mark of the file
---section the cursor is in — the sidebar-free twin of M.tree_toggle_viewed,
---and the only one `:Review` can use, since it opens no tree. Same flags,
---same surfaces, same fold; it just reads the file off the cursor (the
---`block` treesitter node it sits in) instead of off a tree row.
---
---The cursor is left where it is. A file that folds shut under it lands it on
---the fold's first line, which is the file's own bar — the checkbox that just
---changed.
---@param src_buf integer patch buffer (0 resolves to the current one)
---@return boolean? the new flag, nil when the cursor is in no file section
M.toggle_viewed = function(src_buf)
  src_buf = (not src_buf or src_buf == 0) and vim.api.nvim_get_current_buf() or src_buf
  local block = block_at(src_buf, vim.fn.line('.') - 1)
  local path = block and block_path(block, src_buf) or ''
  if path == '' then
    return nil
  end

  local src_win = vim.fn.bufwinid(src_buf)
  local target = { path = path, lnum = select(1, block:range()) + 1 }
  local viewed = not M.file_viewed(src_buf, path)
  set_viewed(src_buf, { target }, viewed, src_win ~= -1 and src_win or nil)
  return viewed
end

-- ---------------------------------------------------------------------------
-- Staging from the tree: in a no-arg `:Diff` (the *unstaged* working tree,
-- `diff_stageable`), `<space>` git-adds the row's region instead of toggling
-- the reviewed mark. The region is the whole per-file block for a `block`
-- row, and every block in the group for a `dir` header. The patch is fed to
-- `git apply --cached`, the non-interactive equivalent of `git add -p`; `ga`
-- on the same rows still goes through lib.git.add (interactive).
-- ---------------------------------------------------------------------------

---The patch text for the tree row under the cursor, as `git apply --cached`
---wants it: the whole per-file section — its `diff --git` header through the
---end of its last hunk — for a block row, or every block of the group for a
---dir header.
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
  end
  return terminated(block_text(idx))
end

---The `:Git` argument list that regenerates `bufnr`'s patch text, or nil when
---this buffer is not worth replaying. Only a `diff` whose output depends on
---the *worktree or index* can ever change under us:
---
---  `diff`, `diff --cached`, `diff <rev>`, `diff -- <path>`  → replayable
---  `diff <rev1> <rev2>`, `diff <rev1>..<rev2>`, `show <rev>` → immutable
---
---Two revision operands (or the `..` range spelling of them) name two fixed
---commits, so re-running is pure cost. Operands after `--` are pathspecs, not
---revisions, and stop the count.
---@param args string[]
---@return boolean
local function replayable(args)
  if args[1] ~= 'diff' then
    return false
  end
  local revs = 0
  for i = 2, #args do
    local a = args[i]
    if a == '--' then
      break
    end
    if a:sub(1, 1) ~= '-' then
      -- `dev..HEAD` / `dev...HEAD`: a range is two revs in one operand. Valid
      -- refnames never contain `..` (git check-ref-format).
      if a:find('..', 1, true) then
        return false
      end
      revs = revs + 1
    end
  end
  return revs < 2
end

---Re-run the git command behind `bufnr`'s patch text and hand its lines to
---`cb` (nil when there is nothing to replay or git failed).
---
---Preferred source is fugitive's own job record (fugitive#Result): replaying
---through `fugitive#Execute` reuses the same git binary, flags (`--no-literal-
---pathspecs`) and repo resolution as the command that filled the buffer, so
---the output is byte-identical — including the `i/`/`w/` prefixes the tree's
---path parsing reads. A buffer with no fugitive job behind it (the staging
---tests build one by hand) falls back to a plain work-tree `git diff`, which
---is the only form `diff_stageable` can mean.
---@param bufnr integer
---@param sync boolean block on git instead of calling back later
---@param cb fun(lines: string[]?)
local function replay(bufnr, sync, cb)
  ---fugitive returns stdout already split; a trailing empty element is the
  ---final newline, and an empty diff collapses to no lines at all (which
  ---parse to zero blocks).
  local function trimmed(lines)
    if lines and lines[#lines] == '' then
      lines[#lines] = nil
    end
    return lines
  end

  local result = vim.fn.exists('*fugitive#Result') == 1 and vim.fn['fugitive#Result'](bufnr) or {}
  local args = result.args
  if type(args) == 'table' and #args > 0 then
    if not replayable(args) then
      return cb(nil)
    end
    -- A job from the original open (or a previous replay) is still writing;
    -- let it finish and catch up on the next trigger rather than racing it.
    if result.job ~= nil then
      return cb(nil)
    end
    if sync then
      local out = vim.fn['fugitive#Execute'](args)
      return cb(out.exit_status == 0 and trimmed(out.stdout) or nil)
    end
    return vim.fn['fugitive#Execute'](args, function(out)
      cb(out.exit_status == 0 and trimmed(out.stdout) or nil)
    end)
  end

  if not vim.b[bufnr].diff_stageable then
    return cb(nil)
  end
  local root = require('lib.git').root(vim.fn.getcwd())
  if not root then
    return cb(nil)
  end
  local cmd = { 'git', '-C', root, 'diff' }
  ---`vim.system` hands back one string; nvim_buf_set_lines wants lines.
  local function split(out)
    return out.code == 0 and trimmed(vim.split(out.stdout or '', '\n', { plain = true })) or nil
  end
  if sync then
    return cb(split(vim.system(cmd):wait()))
  end
  vim.system(
    cmd,
    { text = true },
    vim.schedule_wrap(function(out)
      cb(split(out))
    end)
  )
end

---Rebuild `src_buf`'s sidebar against its freshly replaced text: close the
---stale one and reopen it (M.open_tree twice, untouched), putting the cursor
---back on `tree_row`. The tree window keeps its width (record_tree_ratio /
---tree_width) and the viewed marks survive on their own — they live on
---`src_buf`, which a refresh rewrites rather than replaces.
---
---Focus ends where it started: in the tree when the call came from there,
---otherwise back in whatever window was current. Tree folds are lost; a
---close/reopen is the simplest rebuild that is still correct.
---@param src_buf integer
---@param tree_row? integer tree row to restore the cursor onto (clamped)
local function rebuild_tree(src_buf, tree_row)
  local stale = vim.b[src_buf].diff_tree_win
  if not stale or not vim.api.nvim_win_is_valid(stale) then
    return
  end
  local src_win = vim.fn.bufwinid(src_buf)
  if src_win == -1 then
    return
  end

  -- The tree window is about to be replaced, so "restore focus" cannot mean
  -- that window id: remember whether we were in it, and land in its successor.
  local from_win = vim.api.nvim_get_current_win()
  local from_tree = from_win == stale

  vim.api.nvim_set_current_win(src_win)
  M.open_tree() -- close the stale sidebar
  M.open_tree() -- reopen it on the fresh text

  local tree_win = vim.api.nvim_get_current_win()
  local rows = vim.b[vim.api.nvim_win_get_buf(tree_win)].diff_tree_rows
  if tree_row and rows and #rows > 0 then
    vim.api.nvim_win_set_cursor(tree_win, { math.min(tree_row, #rows), 0 })
  end

  if from_tree then
    return -- already there: open_tree leaves the new sidebar focused
  end
  vim.api.nvim_set_current_win(vim.api.nvim_win_is_valid(from_win) and from_win or src_win)
end

---Re-run `bufnr`'s diff and swap the result into the buffer *in place* —
---the same buffer, not a fresh `:Git diff` in a new one. That is what keeps
---everything hanging off it alive across a refresh: the treesitter parser,
---the sidebar's buffer-local bookkeeping, the viewed marks, `diff_stageable`
---(read back off fugitive's untouched job record), and the cursor/scroll of
---every window showing it.
---
---Cheap by construction, because the expensive half of a refresh is the
---re-render, not git: the fresh text is compared against what is already in
---the buffer (microseconds over thousands of lines) and an unchanged diff
---returns without touching the buffer at all — no set_lines, no treesitter
---reparse, no tree rebuild. Triggers that fire often and usually change
---nothing (FocusGained) therefore cost one async `git diff` and nothing else.
---@param bufnr integer patch buffer
---@param opts? { sync?: boolean, tree_row?: integer, on_done?: fun(changed: boolean) }
---`sync` blocks on git, for an explicit user action that wants the result now
---(staging); `tree_row` is the sidebar row to leave the cursor on.
M.refresh_patch = function(bufnr, opts)
  opts = opts or {}
  local function done(changed)
    if opts.on_done then
      opts.on_done(changed)
    end
  end

  if not vim.api.nvim_buf_is_loaded(bufnr) then
    return done(false)
  end
  -- One replay at a time. A trigger that lands mid-flight is remembered, not
  -- queued: the job already running will not see the change that fired it, so
  -- exactly one more run is owed however many triggers arrive.
  if vim.b[bufnr].diff_refresh_busy then
    vim.b[bufnr].diff_refresh_pending = true
    return done(false)
  end
  vim.b[bufnr].diff_refresh_busy = true

  replay(bufnr, opts.sync or false, function(lines)
    -- The async path returns to a buffer that may have been closed, replaced
    -- or wiped while git ran (the patch buffer is `bufhidden=delete`).
    if not vim.api.nvim_buf_is_loaded(bufnr) then
      return done(false)
    end
    vim.b[bufnr].diff_refresh_busy = nil

    local changed = lines ~= nil and M.apply_patch(bufnr, lines, opts.tree_row)

    if vim.b[bufnr].diff_refresh_pending then
      vim.b[bufnr].diff_refresh_pending = nil
      return M.refresh_patch(bufnr, opts)
    end
    done(changed or false)
  end)
end

---Swap `lines` into `bufnr` and bring its sidebar back in sync, unless the
---text is byte-identical to what is already there (the short-circuit that
---makes frequent triggers free). Exposed for the headless test.
---@param bufnr integer
---@param lines string[]
---@param tree_row? integer
---@return boolean changed
M.apply_patch = function(bufnr, lines, tree_row)
  local current = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  if #current == #lines then
    local same = true
    for i = 1, #current do
      if current[i] ~= lines[i] then
        same = false
        break
      end
    end
    if same then
      return false
    end
  end

  -- Saved per window, not per buffer: the same patch can be open in more than
  -- one (`:Diff`'s pane and a `:DiffTree` preview split), each with its own
  -- cursor and scroll position.
  local views = {}
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    views[win] = vim.api.nvim_win_call(win, vim.fn.winsaveview)
  end

  local modifiable = vim.bo[bufnr].modifiable
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = modifiable

  -- A shorter diff (things got staged or committed) leaves saved positions
  -- past the end; nvim_win_set_cursor would throw where winrestview silently
  -- misbehaves, so clamp both the cursor line and the viewport.
  local last = math.max(#lines, 1)
  for win, view in pairs(views) do
    if vim.api.nvim_win_is_valid(win) then
      view.lnum = math.min(view.lnum, last)
      view.topline = math.min(view.topline, last)
      vim.api.nvim_win_call(win, function()
        vim.fn.winrestview(view)
      end)
    end
  end

  rebuild_tree(bufnr, tree_row)
  return true
end

---How long to sit on a trigger before replaying, in ms. Long enough to
---collapse a burst into one `git diff` (a `:wa` over twenty buffers is twenty
---BufWritePost; one `:Git add -A` fires FugitiveChanged more than once),
---short enough that a refresh still reads as instant.
local REFRESH_DEBOUNCE_MS = 80

---Keep `bufnr`'s patch text in sync with the repo for as long as the buffer
---lives — the way fugitive keeps its own status buffer current, which a
---`:Git diff` pager buffer otherwise never does: it is a one-shot capture of
---a finished job, and even `:edit` only re-reads the stale temp file behind
---it rather than re-running git.
---
---Fires on the same events fugitive hooks for its status buffer, so the two
---panes of a `:Diff` tab move together. `User FugitiveChanged` is the one
---that matters most (staging from the status pane) but it is nowhere near
---enough on its own — fugitive only broadcasts it after its *own* git-mutating
---commands. Verified against a real repo: a buffer `:write` fires it zero
---times, so does an external write plus FocusGained, so does `:!git add -A`;
---`:Git add -A` fires it once. The low-level triggers call
---`fugitive#DidChange(0)`, which returns before the broadcast.
---
---Work is avoided rather than throttled away:
---* a buffer with no window in the current tabpage only gets a dirty mark,
---  and is replayed when it next comes on screen (BufEnter/WinEnter/TabEnter)
---  — a Diff tab in the background costs nothing,
---* bursts are debounced into one run (REFRESH_DEBOUNCE_MS),
---* and a replay whose output matches the buffer touches nothing at all
---  (M.apply_patch), which is the common case for FocusGained.
---
---Declines buffers whose diff cannot change (see replayable), so attaching it
---to every fugitive pager buffer is safe.
---@param bufnr integer patch buffer
---@return boolean attached
M.attach_refresh = function(bufnr)
  if vim.b[bufnr].diff_refresh_group then
    return true
  end
  if vim.fn.exists('*fugitive#Result') == 0 then
    return false
  end
  local args = vim.fn['fugitive#Result'](bufnr).args
  if type(args) ~= 'table' or #args == 0 or not replayable(args) then
    return false
  end

  local group = vim.api.nvim_create_augroup('lib.diff.refresh.' .. bufnr, { clear = true })
  vim.b[bufnr].diff_refresh_group = group
  local timer = vim.uv.new_timer()
  local dirty = false

  local function teardown()
    if timer and not timer:is_closing() then
      timer:stop()
      timer:close()
    end
    pcall(vim.api.nvim_del_augroup_by_id, group)
  end

  ---Replay now, if the buffer is still alive and someone can see it.
  local function flush()
    if not vim.api.nvim_buf_is_loaded(bufnr) then
      return teardown()
    end
    -- Off screen: keep the dirty mark and let the next enter event spend the
    -- work, when it is worth spending.
    if vim.fn.bufwinid(bufnr) == -1 then
      return
    end
    dirty = false
    M.refresh_patch(bufnr)
  end

  local function mark_dirty()
    dirty = true
    if timer and not timer:is_closing() then
      -- Re-arms an already-running timer: the debounce window restarts with
      -- every trigger, so a burst replays once, after it.
      timer:start(REFRESH_DEBOUNCE_MS, 0, vim.schedule_wrap(flush))
    end
  end

  local function flush_if_dirty()
    if dirty then
      flush()
    end
  end

  vim.api.nvim_create_autocmd('User', {
    group = group,
    pattern = 'FugitiveChanged',
    callback = mark_dirty,
  })
  -- Fugitive's own low-level set, minus FileChmodPost (which this nvim does
  -- not have), plus TermLeave: a `git` run in an `:terminal` fires none of the
  -- others — no focus change, and terminal jobs are not ShellCmdPost.
  vim.api.nvim_create_autocmd({ 'BufWritePost', 'ShellCmdPost', 'FocusGained', 'TermLeave' }, {
    group = group,
    callback = mark_dirty,
  })
  -- Catching up a background tab. TabEnter is not buffer-local, so it checks
  -- visibility itself (via flush).
  vim.api.nvim_create_autocmd({ 'BufEnter', 'WinEnter' }, {
    group = group,
    buffer = bufnr,
    callback = flush_if_dirty,
  })
  vim.api.nvim_create_autocmd('TabEnter', { group = group, callback = flush_if_dirty })
  -- The patch buffer is `bufhidden=delete`, so this is not hypothetical
  -- tidiness: hiding the window is the end of the buffer, and of the timer.
  vim.api.nvim_create_autocmd({ 'BufUnload', 'BufWipeout' }, {
    group = group,
    buffer = bufnr,
    callback = teardown,
  })

  -- `R` forces one, for the changes nothing can tell us about. Free to take:
  -- fugitive binds it only in its status buffer (to "Reloading is automatic",
  -- which is now true here too), and normal-mode `R` is Replace, useless in a
  -- buffer that is `nomodifiable` anyway.
  vim.keymap.set('n', 'R', function()
    M.refresh_patch(bufnr)
  end, { buffer = bufnr, desc = 'Diff: re-run this diff now' })

  return true
end

---`<space>` in the tree of a no-arg `:Diff` (the unstaged working tree):
---stage the region under the cursor — the whole file for a file row, every
---file of the group for a dir header — by feeding that patch to
---`git apply --cached` (the non-interactive equivalent of `git add -p`).
---Success refreshes the diff in place
---(M.refresh_patch, synchronously — an explicit keypress wants the result
---now), so the staged region leaves the tree and the next one lands under
---the cursor. Exposed for the headless test.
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

  -- Dir rows carry no path (see M.tree_rows); block rows name their file.
  local what
  if row then
    what = row.kind == 'dir' and (#group_indices(rows, idx) .. ' files') or ('`' .. row.path .. '`')
  end
  vim.notify('Diff: staged ' .. (what or 'region'), vim.log.levels.INFO)

  M.refresh_patch(src_buf, { sync = true, tree_row = idx })
  return true
end

---`<space>` in the **diff buffer**: the same row action the tree binds, on the
---file section the diff cursor sits in. Stages it in a no-arg `:Diff`
---(`diff_stageable`), toggles its viewed mark otherwise, so the review flow
---works from either window without hopping to the sidebar.
---
---The viewed toggle needs no sidebar (M.toggle_viewed reads the file off the
---cursor), which is what makes `<space>` work in `:Review`, where there is
---none. Staging still does: the region it feeds `git apply --cached` is a
---tree row's range (row_patch). `s` opens the tree from here.
---
---Unlike the tree's `<space>` this leaves the cursor where it is: in the tree
---the press advances a row, here advancing would scroll the diff away from
---what was just marked.
---@param src_buf integer diff buffer (0 resolves to the current one)
---@return boolean? the new viewed flag, or true when staged
M.src_row_action = function(src_buf)
  src_buf = (not src_buf or src_buf == 0) and vim.api.nvim_get_current_buf() or src_buf
  if not vim.b[src_buf].diff_stageable then
    return M.toggle_viewed(src_buf)
  end

  local tree_win = vim.b[src_buf].diff_tree_win
  if not tree_win or not vim.api.nvim_win_is_valid(tree_win) then
    vim.notify('Diff: no file tree open (`s` opens it)', vim.log.levels.WARN)
    return nil
  end
  local tree_buf = vim.api.nvim_win_get_buf(tree_win)
  local rows = vim.b[tree_buf].diff_tree_rows
  local idx = rows and M.tree_row_containing(rows, vim.fn.line('.') - 1)
  if not idx then
    return nil
  end
  return M.tree_stage_row(tree_buf, idx)
end

---Focus the section under the tree cursor in the diff window: park it at the
---top of the window (`zt`, which honours the window's 'scrolloff'). Folds are
---left exactly as they are — hovering is a scroll, not an edit of the fold
---state; `zo`/`zO` on the row is how you open one. Focus stays in the tree, so
---hover still isn't a jump. A block row (and a dir header, which parks its
---first file) also lights up lib.diff_filepath's overlay bar on its hover
---palette — the header line's visible pixels belong to that extmark, whose
---virt_text chunks no second extmark can restyle, so the bar carries its own
---hover palette instead of a mark being layered over it.
---Finally nvim-treesitter-context is refreshed for the diff window
---(refresh_context), so a hovered file keeps its `diff --git` header pinned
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

  filepath_bar().set_hover(src_buf, r.lnum - 1)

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
---its files under it (` <status> <icon> <name>   +N -M`). One row per file;
---its hunks stay in the diff buffer, walked with `]]`/`[[`
---(M.goto_node('hunk', ...)). It opens at the width it had
---when it was last closed for this buffer (tree_width). Focus (CursorMoved)
---parks the section at the top of the diff window; <CR> jumps there; `<space>`
---flags a row as viewed and folds a file that is; the
---diff buffer's own cursor keeps the tree in sync. Native expr folding follows
---the levels (`zc` on a directory hides its files).
---Requires the current buffer to parse
---as `diff` (the git->diff alias in after/plugin/autocmds.lua makes fugitive
---patch buffers qualify).
---A no-arg `git diff` (the *unstaged* working tree against the index, the
---same buffer fugitive's bare `:Git diff` produces) is the only stageable
---form: `--cached`, a `show <rev>`, or a `diff <rev1> <rev2>` all diff
---something other than the index, so `git apply --cached` on their hunks
---would not land where `<space>` implies. Read straight off fugitive's own
---job record rather than tracked separately, so it stays correct across a
---refresh (M.refresh_patch rewrites the buffer text, not this job state).
---@param bufnr integer
---@return boolean
local function working_tree_stageable(bufnr)
  if vim.fn.exists('*fugitive#Result') == 0 then
    return false
  end
  local args = vim.fn['fugitive#Result'](bufnr).args
  return args ~= nil and #args == 1 and args[1] == 'diff'
end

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

  -- A caller may already have flagged the buffer (tests fake a no-arg diff
  -- on a synthetic buffer fugitive never touched); only fall back to
  -- detecting it ourselves when nothing said otherwise.
  if vim.b[src_buf].diff_stageable == nil then
    vim.b[src_buf].diff_stageable = working_tree_stageable(src_buf) or nil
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
  -- Row colours: group headers as directories, and on a file row its status
  -- letter and mini.icons glyph in their own groups (the label and summary
  -- keep the default look). The tree buffer is wiped on close, so these marks
  -- need no explicit teardown.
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
    else
      -- `  M name`: past the two-cell gutter the letter is at col 2, the icon
      -- one space after it.
      mark(#GUTTER, #GUTTER + 1, STATUS_HL[r.status])
      if r.icon ~= '' then
        mark(#GUTTER + 2, #GUTTER + 2 + #r.icon, r.icon_hl)
      end
      -- The ` +N -M` change counts (three spaces behind the name) are coloured
      -- digits: `+N` green, `-M` red, so the counts read like the lines they
      -- count — the same foregrounds the status letter wears, and the same
      -- ones the filepath bar gives its own counts.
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
          mark(s0, s0 + 1 + #adds, 'DiffTreeAdd')
          if dels then
            mark(s0 + 2 + #adds, s0 + #summary, 'DiffTreeDel')
          end
        else
          mark(s0, s0 + #summary, 'DiffTreeDel') -- deletion-only (`-M`)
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
  -- file's row, and paint that row in the tree (ACTIVE_NS) so the sidebar
  -- shows where the diff cursor is while the diff window has focus.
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

  -- Leaving the tree drops the hover mark: the block's bar back to its normal
  -- palette.
  vim.api.nvim_create_autocmd('BufLeave', {
    group = group,
    buffer = tree_buf,
    callback = function()
      if vim.api.nvim_buf_is_loaded(src_buf) then
        filepath_bar().set_hover(src_buf, nil)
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
