-- lazygit in a floating terminal; fugitive stays available for `:Git` style work
if vim.fn.executable 'lazygit' == 0 then return end

local state = { buf = -1, win = -1 }
local group = vim.api.nvim_create_augroup('custom-lazygit', { clear = true })
local is_windows = vim.fn.has 'win32' == 1

--- Repo root + git dir for `dir` (works for worktrees/submodules, avoids -p guessing).
---@param dir string
---@return { root: string, gitdir: string }|nil
local function repo_of(dir)
  local out = vim.system({ 'git', '-C', dir, 'rev-parse', '--show-toplevel', '--absolute-git-dir' }, { text = true }):wait()
  if out.code ~= 0 then return end
  local lines = vim.split(vim.trim(out.stdout or ''), '\n')
  local root, gitdir = lines[1], lines[2]
  if root == nil or root == '' or gitdir == nil or gitdir == '' then return end
  return { root = root, gitdir = gitdir }
end

--- Open the repo of the current buffer (so lazygit works from any subdir/other repo).
local function target_dir()
  if vim.bo.buftype == '' then
    local name = vim.api.nvim_buf_get_name(0)
    if name ~= '' then return vim.fn.fnamemodify(name, ':h') end
  end
  return vim.fn.getcwd()
end

--- Socket of this nvim; lazygit's edit commands talk to it. `$NVIM` is only set
--- when nvim was started with a server, so make sure one exists.
local sock_addr

---@return string? server address
local function socket()
  if sock_addr then return sock_addr end
  if vim.v.servername ~= '' then
    sock_addr = vim.v.servername
  else
    local ok, addr = pcall(vim.fn.serverstart)
    if ok and type(addr) == 'string' and addr ~= '' then sock_addr = addr end
  end
  return sock_addr
end

--- `e` must open the file in *this* nvim (not a nested one) and hide the float,
--- `q` must hide instead of quitting. Written to an override config that lazygit
--- layers on top of config.yml, so only the keys below are overridden.
--- (lazygit >= 0.66 renamed `os.editCommand` to `os.edit`/`os.editAtLine`.)
local override_supported -- nil until probed
local override_file -- ours alone; removed on exit so the cache doesn't fill up

local function supports_override()
  if override_supported == nil then
    local usage = vim.system({ 'lazygit', '--help' }, { text = true }):wait()
    local help = (usage.stdout or '') .. (usage.stderr or '') -- lazygit prints usage on stderr
    override_supported = help:find('%-%-override%-config%-file') ~= nil
  end
  return override_supported
end

--- Rewritten on every open, and per nvim instance: the socket is per-instance,
--- so a single shared file would let one nvim point another at a dead address.
---@return string? path to the generated override config, nil when unsupported
local function edit_config()
  local addr = socket()
  if addr == nil or not supports_override() then return end

  local function yaml(s) return "'" .. s:gsub("'", "''") .. "'" end
  -- bake in the socket: `$NVIM` is a POSIX shell expansion, `%NVIM%` a cmd one.
  local server = is_windows and ('"%s"'):format(addr) or ("'%s'"):format(addr)
  local hide_cmd = ('nvim --server %s --remote-expr "execute(\'LazygitHide\')"'):format(server)
  local edit, at_line
  if is_windows then
    -- --remote-send needs quotes that cmd/PowerShell mangle; --remote-tab needs none.
    edit = ('nvim --server %s --remote-tab {{filename}}'):format(server) .. ' && ' .. hide_cmd
    at_line = edit
  else
    -- one command line only: a 2nd remote-send races nvim's typeahead and gets dropped.
    -- <C-\><C-n> leaves terminal-mode, `wincmd p` leaves the float, then edit.
    -- lazygit shell-quotes {{filename}}, so it must go through fnameescape(), not `:edit`.
    -- LazygitHide hides the float once the file is open: keep lazygit's state.
    local send = [[--remote-send '<C-\><C-n>:wincmd p|execute "edit%s" . fnameescape({{filename}})|LazygitHide<CR>']]
    local prefix = ('nvim --server %s '):format(server)
    edit = prefix .. send:format ' '
    at_line = prefix .. send:format(' +" . {{line}} . " ')
  end
  -- one file per nvim instance: the socket address is what makes it unique
  local path = ('%s/lazygit-nvim-%s.yml'):format(vim.fn.stdpath 'cache', addr:gsub('[^%w._-]', '_'))
  vim.fn.writefile({
    'os:',
    '  edit: ' .. yaml(edit),
    '  editAtLine: ' .. yaml(at_line),
    '  editInTerminal: false', -- the editor is the running nvim, nothing to suspend
    -- `q` hides instead of quitting. A lazygit custom command (not an nvim
    -- terminal map) is what keeps `q` typable inside lazygit's own prompts.
    'customCommands:',
    "  - key: 'q'",
    "    context: 'global'",
    '    command: ' .. yaml(hide_cmd),
    "    description: 'hide the lazygit float'",
    '    output: none',
  }, path)
  override_file = path
  return path
end

--- Commit/rebase edits need a *blocking* editor; only neovim-remote can wait.
--- (vanilla `nvim --server` cannot: `--remote-wait` is unimplemented, E5600)
--- Unix only: the command below relies on POSIX quoting.
---@return table<string,string>?
local function editor_env()
  local sock = socket()
  if is_windows or vim.fn.executable 'nvr' == 0 or sock == nil then return end
  local cmd = "nvr -cc split --remote-wait +'setlocal bufhidden=wipe'"
  return { NVIM = sock, EDITOR = cmd, VISUAL = cmd, GIT_EDITOR = cmd, GIT_SEQUENCE_EDITOR = cmd }
end

local function float_config()
  local width = math.floor(vim.o.columns * 0.9)
  local height = math.floor(vim.o.lines * 0.85)
  return {
    relative = 'editor',
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    style = 'minimal',
    border = 'rounded',
  }
end

--- lazygit may have checked out/discarded/amended files behind our buffers
local function refresh()
  vim.cmd 'silent! checktime'
  vim.cmd 'redraw!'
  local ok, gitsigns = pcall(require, 'gitsigns')
  if ok and type(gitsigns.refresh) == 'function' then pcall(gitsigns.refresh) end
end

--- Hide the float but keep lazygit running (toggling back shows the same state).
local function hide()
  if vim.api.nvim_win_is_valid(state.win) then vim.api.nvim_win_close(state.win, true) end
  state.win = -1
  refresh()
end

local function destroy()
  if vim.api.nvim_win_is_valid(state.win) then vim.api.nvim_win_close(state.win, true) end
  state.win = -1
  if vim.api.nvim_buf_is_valid(state.buf) then vim.api.nvim_buf_delete(state.buf, { force = true }) end
  state.buf = -1
  refresh()
end

local function on_exit()
  destroy()
end

local function open(dir)
  if vim.api.nvim_buf_is_valid(state.buf) then
    if vim.api.nvim_win_is_valid(state.win) then
      vim.api.nvim_set_current_win(state.win)
    else
      state.win = vim.api.nvim_open_win(state.buf, true, float_config())
    end
    vim.cmd 'startinsert'
    return
  end

  local repo = repo_of(dir or target_dir())
  if not repo then
    vim.notify('lazygit: not a git repository', vim.log.levels.WARN)
    return
  end

  state.buf = vim.api.nvim_create_buf(false, true)
  state.win = vim.api.nvim_open_win(state.buf, true, float_config())
  vim.bo[state.buf].filetype = 'lazygit'
  vim.bo[state.buf].bufhidden = 'hide' -- keep the terminal alive when toggled off
  vim.bo[state.buf].swapfile = false

  -- `q` hides instead of quitting lazygit, so its place in the UI is not lost
  for _, lhs in ipairs { 'q', '<Esc>' } do
    vim.keymap.set('n', lhs, hide, { buffer = state.buf, desc = 'Hide lazygit' })
  end
  -- `q` is handled by a lazygit custom command (see edit_config), so a literal
  -- `q` still works in lazygit's prompts. <leader> can't reach us while inserting.
  vim.keymap.set('t', '<C-q>', hide, { buffer = state.buf, desc = 'Hide lazygit' })

  local cmd = { 'lazygit', '-w', repo.root, '-g', repo.gitdir }
  local config = edit_config()
  if config then vim.list_extend(cmd, { '--override-config-file', config }) end

  local job_env = editor_env() or {}
  if job_env.NVIM == nil then job_env.NVIM = socket() end

  state.job = vim.fn.jobstart(cmd, {
    term = true,
    cwd = repo.root,
    env = job_env,
    on_exit = function() vim.schedule(on_exit) end,
  })

  refresh()
  vim.cmd 'startinsert'
end

local function toggle()
  if vim.api.nvim_win_is_valid(state.win) then hide() else open() end
end

vim.api.nvim_create_autocmd('VimLeavePre', {
  group = group,
  callback = function()
    if override_file then pcall(vim.fn.delete, override_file) end
  end,
})

vim.api.nvim_create_autocmd('VimResized', {
  group = group,
  callback = function()
    if vim.api.nvim_win_is_valid(state.win) then vim.api.nvim_win_set_config(state.win, float_config()) end
  end,
})

vim.keymap.set('n', '<leader>gs', toggle, { desc = '[g]it lazygit toggle' })
vim.api.nvim_create_user_command('Lazygit', function(cmd)
  open(cmd.args ~= '' and vim.fn.expand(cmd.args) or nil)
end, { nargs = '?', complete = 'dir', desc = 'Open lazygit in a float' })
vim.api.nvim_create_user_command('LazygitHide', hide, { desc = 'Hide the lazygit float, keep it running' })
vim.api.nvim_create_user_command('LazygitQuit', function()
  if state.job and state.job > 0 then vim.fn.jobstop(state.job) end
  state.job = nil
  destroy()
end, { desc = 'Stop lazygit and drop the float' })
