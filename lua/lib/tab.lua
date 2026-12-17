--- Tab helpers: home-grown tab naming, persisted across sessions.
---@class LibTab
local M = {}

---@type table<number,string> tabpage id -> explicit name
local names = {}

-- specify tab label string or function for specific filetypes, applied when a
-- tab contains a single buffer (analogous to the winbar's SPECIAL_FILETYPES);
-- functions receive the tab's buffer id. Terminal labels are shared with the
-- winbar (after/plugin/winbar.lua) via get_terminal_label.
---@type table<string,string|fun(bufnr: number): string>
local SPECIAL_FILETYPES = {}

---@type string?
local pending_name = nil

---@type boolean
local loaded = false

---The window a tab "shows": its current window, unless that is a floating
---window. While nvim_open_win creates a float Neovim transiently makes it the
---tab's current window (even with enter=false), and autocmds firing inside
---that window (e.g. BufWinEnter → redrawtabline when blink.cmp pops its
---completion menu) would otherwise resolve names from the float's unnamed
---scratch buffer — rendering tabs as `[No Name]` for one redraw, i.e. the
---per-tab flicker when the menu appears. Falls back to the tab's first normal
---window; every tabpage owns at least one, so the loop always matches.
---@param tabid number
---@return integer winid
local function shown_window(tabid)
  local cur = vim.api.nvim_tabpage_get_win(tabid)
  if vim.api.nvim_win_get_config(cur).relative == '' then
    return cur
  end
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tabid)) do
    if vim.api.nvim_win_get_config(win).relative == '' then
      return win
    end
  end
  return cur
end

---Buffer shown by a tab when all its *normal* windows share a single buffer.
---Floating windows are excluded: completion menus etc. add scratch buffers to
---the tabpage while open, which would hide the special label of single-buffer
---(terminal) tabs whenever any float was up.
---@param tabid number
---@return number|nil bufnr, or nil when the tab shows several buffers
local function single_buffer_bufnr(tabid)
  local bufs = {}
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tabid)) do
    if vim.api.nvim_win_get_config(win).relative == '' then
      bufs[vim.api.nvim_win_get_buf(win)] = true
    end
  end
  local keys = vim.tbl_keys(bufs)
  if #keys == 1 then
    return keys[1]
  end
  return nil
end

---Display name for a tab without an explicit one: the basename of the
---buffer shown in the tab's current window, or a filetype-specific label
---when the tab contains a single buffer.
---@param tabid number
---@return string
local function fallback_name(tabid)
  if not vim.api.nvim_tabpage_is_valid(tabid) then
    return ''
  end
  local buf = vim.api.nvim_win_get_buf(shown_window(tabid))

  local sbuf = single_buffer_bufnr(tabid)
  if sbuf ~= nil then
    local special = SPECIAL_FILETYPES[vim.bo[sbuf].filetype]
    if special ~= nil then
      if type(special) == 'function' then
        return special(sbuf)
      end
      return special
    end
  end

  local name = vim.api.nvim_buf_get_name(buf)
  if name == '' then
    return '[No Name]'
  end
  return vim.fn.fnamemodify(name, ':t')
end

---Load names from `state.NamedTabs`, keyed by tab *number* so they survive
---tabpage id changes after a session restore.
local function load()
  local raw = state.NamedTabs
  if type(raw) ~= 'string' or vim.json == nil then
    return
  end
  local ok, decoded = pcall(function()
    return vim.json.decode(raw)
  end)
  if not ok or type(decoded) ~= 'table' then
    return
  end
  names = {}
  for _, tpid in ipairs(vim.api.nvim_list_tabpages()) do
    local name = decoded[tostring(vim.api.nvim_tabpage_get_number(tpid))]
    if name ~= nil then
      names[tpid] = name
    end
  end
end

---Persist names to `state.NamedTabs`.
local function save()
  local by_number = {}
  for tpid, name in pairs(names) do
    local ok, num = pcall(vim.api.nvim_tabpage_get_number, tpid)
    if ok then
      by_number[tostring(num)] = name
    end
  end
  if vim.json ~= nil then
    state.NamedTabs = vim.json.encode(by_number)
  end
end

local function ensure_loaded()
  if not loaded then
    load()
    loaded = true
  end
end

-- Reload names after a session restore remaps tabpage ids.
if vim.api.nvim_create_autocmd ~= nil then
  vim.api.nvim_create_autocmd('SessionLoadPost', {
    callback = function()
      loaded = false
    end,
  })
end

---Tab naming is built in; always available.
---@return boolean
M.available = function()
  return true
end

---Rename a tab. If `name` is nil/empty, prompts via `vim.ui.input`.
---@param name? string
---@param tabid? number tab id, defaults to the current tab
M.rename = function(name, tabid)
  if name and #name > 0 then
    M.set(name, tabid or 0)
    return
  end
  vim.ui.input({ prompt = 'rename Tab: ' }, function(input)
    if not input or #input == 0 then
      return
    end
    M.set(input, tabid or 0)
  end)
end

---Set a tab's name.
---@param name string
---@param tabid number tab id, 0 for current tab
M.set = function(name, tabid)
  ensure_loaded()
  local id = tabid or 0
  if id == 0 then
    id = vim.api.nvim_get_current_tabpage()
  end
  names[id] = name
  save()
  vim.cmd('redrawtabline')
end

---Whether a tab carries an explicit name (set via M.set / M.rename), as
---opposed to a fallback derived from its buffer.
---@param tabid? number tab id, defaults to the current tab
---@return boolean
M.has_name = function(tabid)
  ensure_loaded()
  local id = tabid or 0
  if id == 0 then
    id = vim.api.nvim_get_current_tabpage()
  end
  return names[id] ~= nil
end

---Get a tab's display name: explicit name or the current window's buffer.
---@param tabid? number tab id, defaults to the current tab
---@return string
M.get_name = function(tabid)
  ensure_loaded()
  local id = tabid or 0
  if id == 0 then
    id = vim.api.nvim_get_current_tabpage()
  end
  if names[id] ~= nil then
    return names[id]
  end
  return fallback_name(id)
end

---Find the tab with this exact name. Whole-name rather than substring
---matching: callers name a tab after the command filling it (`hunk`, `hunk
-----cached`, ...), and a substring match would hand the plain `hunk` tab to
---every variant of it.
---@param name string tab name, as `M.get_name` reports it
---@return number? tabid, or nil when no tab carries that name
M.find = function(name)
  ensure_loaded()
  for _, tpid in ipairs(vim.api.nvim_list_tabpages()) do
    if M.get_name(tpid) == name then
      return tpid
    end
  end
  return nil
end

---Focus the tab named `name`, opening and naming one when there is none.
---@param name string tab name, matched with `M.find`
---@return boolean created false when an existing tab was focused; true when a
---new, empty tab is now current and the caller still has to fill it
M.create_or_focus = function(name)
  local tabid = M.find(name)
  if tabid then
    vim.api.nvim_set_current_tabpage(tabid)
    return false
  end
  vim.cmd.tabnew()
  M.set(name, 0)
  return true
end

---Derive a git tab name from a command string, e.g. `tab Git show
---abc123` -> ` git show abc123`.
---@param last string
---@return string? nil when the command is not a Git command
M.name_from_command = function(last)
  if last == '' then
    return nil
  end
  local git_args = last:match('^:?%s*tab%s+Git%s+(.*)$') or last:match('^:?%s*Git%s+(.*)$')
  if git_args and git_args ~= '' then
    return config.icons.git.git .. 'git ' .. vim.trim(git_args)
  end
  return nil
end

---Queue a tab name to be applied by the next tab that opens (tabs that
---appear asynchronously, e.g. git tooling); consumed via `M.consume_next_name`.
---@param name string
M.set_next_name = function(name)
  pending_name = name
end

---Read and clear the queued tab name.
---@return string?
M.consume_next_name = function()
  local name = pending_name
  pending_name = nil
  return name
end

---Render the tabline (install via
---`vim.o.tabline = "%!v:lua.lib.tab.render()"`).
---@return string
M.render = function()
  ensure_loaded()
  local current = vim.api.nvim_get_current_tabpage()
  local parts = {}
  for i, tpid in ipairs(vim.api.nvim_list_tabpages()) do
    local name = M.get_name(tpid)
    local prefix = ''
    if name:find('lazygit') then
      prefix = config.icons.git.git
    end

    if i > 1 then
      table.insert(parts, '%#Normal# ')
    end
    local num = vim.api.nvim_tabpage_get_number(tpid)
    local hl = tpid == current and 'TabLineSel' or 'TabLine'
    table.insert(parts, string.format('%%#%s# %s%s %%%dT', hl, prefix, name, num))
  end
  table.insert(parts, '%#TabLineFill#%=')
  return table.concat(parts)
end

return M
