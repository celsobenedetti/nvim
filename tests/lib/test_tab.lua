--- Tests for lib.tab tab helpers
--- Run with: luajit tests/lib/test_tab.lua
---
--- Mocks the neovim globals the module depends on (no tabby.nvim).

package.path = './lua/?.lua;' .. package.path

local mock = {}

function mock.setup(tbl)
  for k, v in pairs(tbl) do
    rawset(_G, k, v)
  end
end

function mock.teardown(keys)
  for _, k in ipairs(keys) do
    rawset(_G, k, nil)
  end
end

local tests_run = 0
local tests_passed = 0

local function assert_eq(got, expected, msg)
  tests_run = tests_run + 1
  if got == expected then
    tests_passed = tests_passed + 1
    io.write('.')
  else
    io.write(string.format('\nFAIL: %s\n  expected: %q\n  got:      %q\n', msg, expected, got))
  end
end

local function describe(label)
  io.write('\n--- ' .. label .. '\n')
end

-- Mutable nvim state the mock reads from.
local tabpages = { ids = {}, current = nil }
local buf_names = {}
local input_callback = nil
local vim_g = {}
local buf_ft = {}
-- windows shown per tabpage id; defaults to { id } (one window per tab)
local tab_wins = {}
-- floating windows: win id -> relative kind ('win'/'cursor'/...); every other
-- window counts as a normal (non-floating) one
local win_rel = {}

-- `:tabnew` opens a tab after the current one and makes it current. The mock
-- mirrors that so create_or_focus names the tab it just opened, not the one it
-- was called from.
local next_tab_id = 100
local function open_tab()
  next_tab_id = next_tab_id + 1
  local pos = #tabpages.ids
  for i, t in ipairs(tabpages.ids) do
    if t == tabpages.current then
      pos = i
    end
  end
  table.insert(tabpages.ids, pos + 1, next_tab_id)
  tabpages.current = next_tab_id
  return next_tab_id
end
local vim_config = {
  icons = {
    term = '<term>',
    agent = '<agent>',
    git = { git = '', diff = '' },
    separator = { right = '|' },
  },
}

-- stub the shared terminal label (defined in after/plugin/winbar.lua): tabs
-- delegate terminal naming to it instead of building their own label.
_G.get_terminal_label = function(bufnr)
  if buf_ft[bufnr] == 'terminal' then
    return '<term>terminal'
  end
  return ''
end

local vim_mock = {
  api = {
    nvim_list_tabpages = function()
      return tabpages.ids
    end,
    nvim_get_current_tabpage = function()
      return tabpages.current
    end,
    nvim_tabpage_get_number = function(id)
      for i, t in ipairs(tabpages.ids) do
        if t == id then
          return i
        end
      end
      return 0
    end,
    nvim_tabpage_is_valid = function()
      return true
    end,
    nvim_tabpage_list_wins = function(id)
      return tab_wins[id] or { id }
    end,
    nvim_tabpage_get_win = function(id)
      return id
    end,
    nvim_win_get_config = function(win)
      return { relative = win_rel[win] or '' }
    end,
    nvim_win_get_buf = function(win)
      return win
    end,
    nvim_buf_get_name = function(buf)
      return buf_names[buf] or ''
    end,
    nvim_create_autocmd = function() end,
    nvim_set_current_tabpage = function(id)
      tabpages.current = id
    end,
  },
  fn = {
    fnamemodify = function(name, mod)
      if mod ~= ':t' then
        return name
      end
      return name:match('[^/]+$') or name
    end,
  },
  ui = {
    input = function(_, cb)
      input_callback = cb
    end,
  },
  bo = setmetatable({}, {
    __index = function(_, buf)
      return {
        filetype = buf_ft[buf] or '',
      }
    end,
  }),
  tbl_keys = function(t)
    local keys = {}
    for k in pairs(t) do
      keys[#keys + 1] = k
    end
    return keys
  end,
  cmd = setmetatable({ tabnew = open_tab }, {
    __call = function() end,
  }),
  trim = function(s)
    return s:gsub('^%s+', ''):gsub('%s+$', '')
  end,
  g = vim_g,
  json = {
    encode = function(t)
      local parts = {}
      for k, v in pairs(t) do
        parts[#parts + 1] = k .. '|' .. v:gsub('|', '%%')
      end
      table.sort(parts)
      return table.concat(parts, '\n')
    end,
    decode = function(s)
      local t = {}
      for line in (s or ''):gmatch('[^\n]+') do
        local k, v = line:match('^([^|]+)|(.*)$')
        if k then
          t[k] = v
        end
      end
      return t
    end,
  },
}

mock.setup({ vim = vim_mock, state = vim_g, config = vim_config })

---Point the mock at a fresh set of tabpages (ids are arbitrary numbers; the
---tab *number* is their 1-based position). Optionally pre-seed saved names
---as the JSON string stored in vim.g.
local function reset(tabs, names_json)
  tabpages.ids = tabs or {}
  tabpages.current = (tabs and tabs[1]) or nil
  buf_names = {}
  buf_ft = {}
  tab_wins = {}
  win_rel = {}
  vim_g.NamedTabs = names_json
  input_callback = nil
end

local function reload_tab()
  package.loaded['lib.tab'] = nil
  return require('lib.tab')
end

-- ============================================================
describe('lib.tab: available')

reset({ 0, 3, 5 })
local tab = reload_tab()
assert_eq(tab.available(), true, 'always available (home-grown)')

-- ============================================================
describe('lib.tab: rename')

reset({ 0, 3, 5 })
tab = reload_tab()
tab.rename('my tab')
assert_eq(tab.get_name(0), 'my tab', 'renames current tab')

-- specific tabid
reset({ 0, 3, 5 })
tab = reload_tab()
tab.rename('foo')
tab.rename('my tab', 5)
assert_eq(tab.get_name(5), 'my tab', 'renames given tab')
assert_eq(tab.get_name(0), 'foo', 'current tab untouched')

-- empty name prompts via vim.ui.input
reset({ 0, 3, 5 })
tab = reload_tab()
tab.rename('')
assert_eq(type(input_callback), 'function', 'prompts when name empty')
input_callback('prompted name')
assert_eq(tab.get_name(0), 'prompted name', 'prompt result renames tab')

-- prompt cancelled (nil) does not rename
reset({ 0, 3, 5 })
tab = reload_tab()
tab.rename('')
input_callback(nil)
assert_eq(vim_g.NamedTabs, nil, 'cancelled prompt does not rename')

-- ============================================================
describe('lib.tab: get_name')

reset({ 0, 3, 5 })
tab = reload_tab()
tab.rename('foo')
tab.rename('bar', 3)
assert_eq(tab.get_name(3), 'bar', 'named tab')
assert_eq(tab.get_name(), 'foo', 'defaults to current tab')

-- unnamed tab falls back to the current buffer name
reset({ 0, 3, 5 })
tab = reload_tab()
tab.rename('foo')
buf_names[5] = '/work/project/main.lua'
assert_eq(tab.get_name(5), 'main.lua', 'fallback to buffer basename')
assert_eq(tab.get_name(3), '[No Name]', 'fallback for unnamed buffer')

-- ============================================================
describe('lib.tab: special filetypes (single-buffer tabs)')

-- terminal label comes from the shared get_terminal_label
reset({ 0, 3, 5 })
tab = reload_tab()
buf_ft[5] = 'terminal'
assert_eq(tab.get_name(5), '<term>terminal', 'special label for plain terminal')

-- delegation is proven by a distinctive shared label
reset({ 0, 3, 5 })
tab = reload_tab()
buf_ft[5] = 'terminal'
local shared_label = _G.get_terminal_label
_G.get_terminal_label = function(bufnr)
  return 'shared:' .. bufnr
end
assert_eq(tab.get_name(5), 'shared:5', 'tab terminal label delegates to get_terminal_label')
_G.get_terminal_label = shared_label

-- special label beats explicit name only for unnamed tabs? explicit wins
reset({ 0, 3, 5 })
tab = reload_tab()
buf_ft[5] = 'terminal'
tab.rename('my term', 5)
assert_eq(tab.get_name(5), 'my term', 'explicit name beats special label')

-- multi-buffer tab (two windows, different buffers) -> normal fallback
reset({ 0, 3, 5 })
tab = reload_tab()
buf_ft[3] = 'git'
buf_names[3] = '/work/foo.lua' -- current window buffer (tab get_win returns id)
tab_wins[3] = { 3, 4 } -- two windows: buffer 3 (git) and buffer 4 (lua)
assert_eq(tab.get_name(3), 'foo.lua', 'multi-buffer tab ignores special handling')

-- ============================================================
describe('lib.tab: has_name')

reset({ 0, 3, 5 })
tab = reload_tab()
assert_eq(tab.has_name(0), false, 'unnamed tab has no explicit name')
tab.rename('foo')
assert_eq(tab.has_name(0), true, 'renamed tab has an explicit name')
assert_eq(tab.has_name(3), false, 'other tab remains unnamed')

-- ============================================================
describe('lib.tab: find')

-- tab numbers: id 0 -> tab 1, id 3 -> tab 2, id 5 -> tab 3
reset({ 0, 3, 5 }, vim_mock.json.encode({ ['1'] = 'git status', ['2'] = 'notes', ['3'] = 'git log' }))
tab = reload_tab()
assert_eq(tab.find('notes'), 3, 'finds tab by name')
assert_eq(tab.find('git status'), 0, 'returns the tab carrying the name')
assert_eq(tab.find('nothing'), nil, 'nil when no match')
assert_eq(tab.find('git'), nil, 'whole-name match: a prefix of a name is not a match')
assert_eq(tab.find('git lo'), nil, 'whole-name match: a substring of a name is not a match')

-- ============================================================
describe('lib.tab: create_or_focus')

-- non-zero ids: `M.set`/`M.get_name` read 0 as "the current tab", which real
-- nvim never hands out as a tabpage handle
reset({ 1, 3, 5 }, vim_mock.json.encode({ ['1'] = 'git status', ['2'] = 'notes', ['3'] = 'git log' }))
tab = reload_tab()
assert_eq(tab.create_or_focus('notes'), false, 'existing tab: reports no tab was created')
assert_eq(tabpages.current, 3, 'existing tab: focuses it')
assert_eq(#tabpages.ids, 3, 'existing tab: opens nothing')

local created = tab.create_or_focus('hunk --cached')
assert_eq(created, true, 'missing tab: reports the caller still has to fill it')
assert_eq(#tabpages.ids, 4, 'missing tab: opens one')
assert_eq(tab.get_name(tabpages.current), 'hunk --cached', 'missing tab: names the new tab')
assert_eq(tab.find('hunk --cached'), tabpages.current, 'missing tab: findable afterwards')
assert_eq(tab.create_or_focus('hunk --cached'), false, 'second call focuses the tab it opened')
assert_eq(#tabpages.ids, 4, 'second call opens nothing')

-- `hunk` must not be handed the `hunk --cached` tab: each invocation gets its own
assert_eq(tab.create_or_focus('hunk'), true, 'a name that is a prefix of another opens its own tab')
assert_eq(#tabpages.ids, 5, 'prefix name opened a separate tab')

-- ============================================================
describe('lib.tab: set_next_name / consume_next_name')

reset({ 0 })
tab = reload_tab()
assert_eq(tab.consume_next_name(), nil, 'empty before set')
tab.set_next_name('git diff main HEAD')
assert_eq(tab.consume_next_name(), 'git diff main HEAD', 'roundtrip')
assert_eq(tab.consume_next_name(), nil, 'cleared after consume')

-- ============================================================
describe('lib.tab: name_from_command')

reset({ 0 })
tab = reload_tab()

assert_eq(tab.name_from_command('Git show abc123'), 'git show abc123', 'Git with args')
assert_eq(tab.name_from_command('tab Git show abc123'), 'git show abc123', 'tab Git with args')
assert_eq(tab.name_from_command(':Git show abc123'), 'git show abc123', 'leading colon')
assert_eq(tab.name_from_command('tab Git diff abc123..def456'), 'git diff abc123..def456', 'hash range')
assert_eq(tab.name_from_command('tab Git'), nil, 'bare Git -> nil (defaults)')
assert_eq(tab.name_from_command('Git'), nil, 'bare Git no space -> nil')
assert_eq(tab.name_from_command('e foo.lua'), nil, 'unrelated command -> nil')
assert_eq(tab.name_from_command(''), nil, 'empty command -> nil')

-- ============================================================
describe('lib.tab: persistence')

reset({ 0, 3, 5 })
tab = reload_tab()
tab.rename('hello')
assert_eq(type(vim_g.NamedTabs), 'string', 'saves to state.NamedTabs')
assert_eq(vim_g.NamedTabs, '1|hello', 'keyed by tab number')
tab = reload_tab()
assert_eq(tab.get_name(0), 'hello', 'name survives module reload')

-- ============================================================
describe('lib.tab: render')

reset({ 0, 3, 5 })
tab = reload_tab()
tab.rename('alpha')
local line = tab.render()
assert_eq(type(line), 'string', 'render returns a string')
assert_eq(line:find('alpha', 1, true) ~= nil, true, 'render includes tab name')
assert_eq(line:find('%1T', 1, true) ~= nil, true, 'render emits native tabpage labels')
assert_eq(line:find('%#Normal# ', 1, true) ~= nil, true, 'render spaces tabs apart with Normal hl')

-- ============================================================
describe('lib.tab: get_name ignores floating windows')

-- Regression: while nvim_open_win creates a float (e.g. blink.cmp's completion
-- menu), the float is transiently the tab's current window and its unnamed
-- scratch buffer leaks into labels ([No Name] flicker). Float windows must be
-- skipped both when counting a tab's buffers and when resolving its current one.
reset({ 0 })
tab = reload_tab()
tab_wins[0] = { 0, 99 } -- main window + a completion-menu float
win_rel[99] = 'cursor' -- blink-style float anchored to the cursor
buf_ft[0] = 'terminal'
assert_eq(tab.get_name(0), '<term>terminal', 'special label survives an open float')

-- same, with the float as the tab's current window (mid-open transient state)
local real_tabpage_get_win = vim.api.nvim_tabpage_get_win
vim.api.nvim_tabpage_get_win = function()
  return 99
end
local name_during_transient = tab.get_name(0)
vim.api.nvim_tabpage_get_win = real_tabpage_get_win
assert_eq(name_during_transient, '<term>terminal', 'label ignores the transiently-current float')

-- ============================================================
io.write(string.format('\n\n%d / %d tests passed\n', tests_passed, tests_run))

if tests_passed ~= tests_run then
  os.exit(1)
end
