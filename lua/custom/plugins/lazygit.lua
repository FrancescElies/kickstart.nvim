-- lazygit in a floating terminal; fugitive stays available for `:Git` style work
local fn = require 'custom.fn'

if vim.fn.executable 'lazygit' == 0 then return end

local state = { buf = -1, win = -1 }

local function git_root()
  local out = vim.system({ 'git', 'rev-parse', '--show-toplevel' }, { text = true }):wait()
  local root = out.code == 0 and vim.trim(out.stdout or '') or nil
  return (root and root ~= '') and root or vim.fn.getcwd()
end

local function open()
  if vim.api.nvim_win_is_valid(state.win) and vim.api.nvim_buf_is_valid(state.buf) then
    vim.api.nvim_set_current_win(state.win)
    vim.cmd 'startinsert'
    return
  end

  local width = math.floor(vim.o.columns * 0.9)
  local height = math.floor(vim.o.lines * 0.85)
  local row = math.floor((vim.o.lines - height) / 2)
  local col = math.floor((vim.o.columns - width) / 2)

  state.buf = vim.api.nvim_create_buf(false, true)
  state.win = vim.api.nvim_open_win(state.buf, true, {
    relative = 'editor',
    width = width,
    height = height,
    row = row,
    col = col,
    style = 'minimal',
    border = 'rounded',
  })

  vim.fn.jobstart({ 'lazygit' }, {
    term = true,
    cwd = git_root(),
    on_exit = function()
      vim.schedule(function()
        if vim.api.nvim_win_is_valid(state.win) then vim.api.nvim_win_close(state.win, true) end
        state.buf, state.win = -1, -1
      end)
    end,
  })

  vim.keymap.set('t', 'q', function() vim.api.nvim_win_close(state.win, true) end, { buffer = state.buf, desc = 'Close lazygit' })
  vim.keymap.set('t', '<Esc>', function() vim.api.nvim_win_close(state.win, true) end, { buffer = state.buf, desc = 'Close lazygit' })
  vim.cmd 'startinsert'
end

vim.keymap.set('n', '<leader>gs', open, { desc = '[g]it lazygit' })
vim.api.nvim_create_user_command('Lazygit', open, { desc = 'Open lazygit in a float' })

-- hide the float's own statusline artifacts
vim.api.nvim_create_autocmd('FileType', {
  pattern = 'lazygit',
  callback = function(ev)
    vim.bo[ev.buf].buflisted = false
    vim.keymap.set('n', '<Esc>', function()
      local win = vim.api.nvim_get_current_win()
      if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
    end, { buffer = ev.buf, desc = 'Close lazygit' })
  end,
})
