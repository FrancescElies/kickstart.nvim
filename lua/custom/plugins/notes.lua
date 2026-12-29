-- Notes pickers: the <leader>sn group (<leader>s = search).
-- Always telescope, also when <leader>sf/sg use the fff backend: fff reindexes
-- its root per `cwd`, which is far too heavy for a directory this small.
local builtin = require 'telescope.builtin'

-- override with `vim.g.notes_dir` (e.g. in a local config) or `$NOTES_DIR`
vim.g.notes_dir = vim.g.notes_dir or vim.env.NOTES_DIR or '~/src/notes'
local notes_dir = vim.fs.normalize(vim.fn.expand(vim.g.notes_dir))

--- Run a telescope picker rooted at the notes dir; opts are merged on top.
local function in_notes(picker, opts)
  if vim.fn.isdirectory(notes_dir) ~= 1 then
    return vim.notify('notes dir missing: ' .. notes_dir .. ' (set vim.g.notes_dir)', vim.log.levels.WARN)
  end
  return picker(vim.tbl_extend('force', { cwd = notes_dir, file_ignore_patterns = { '^%.git/' } }, opts or {}))
end

--- live_grep in the notes dir, prompt pre-filled with `text`
local function notes_grep(text) in_notes(builtin.live_grep, { default_text = text }) end

vim.keymap.set('n', '<leader>snh', function() notes_grep 'ONHOLD' end, { desc = '[S]earch [N]otes on[h]old' })
vim.keymap.set('n', '<leader>snt', function() notes_grep 'TODO' end, { desc = '[S]earch [N]otes [t]odos' })
vim.keymap.set('n', '<leader>snx', function() notes_grep 'FIXME' end, { desc = '[S]earch [N]otes fi[x]me' })
vim.keymap.set('n', '<leader>sng', function() notes_grep '' end, { desc = '[S]earch [N]otes [g]rep' })
vim.keymap.set('n', '<leader>snw', function() in_notes(builtin.grep_string) end, { desc = '[S]earch [N]otes [w]ord under cursor' })
vim.keymap.set('n', '<leader>snf', function() in_notes(builtin.find_files) end, { desc = '[S]earch [N]otes [f]iles' })
vim.keymap.set('n', '<leader>sn.', function() builtin.resume() end, { desc = '[S]earch [N]otes resume last picker' })
