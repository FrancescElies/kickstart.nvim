local tele_builtin = require 'telescope.builtin'

local notes_dir = '~/src/notes'
local function notes_live_grep(opts)
  tele_builtin.live_grep { cwd = notes_dir }
  vim.fn.feedkeys(opts.what)
end

vim.keymap.set('n', '<leader>snh', function() notes_live_grep { what = 'ONHOLD' } end, { desc = '[S]earch [N]otes on[h]old' })
vim.keymap.set('n', '<leader>snt', function() notes_live_grep { what = 'TODO' } end, { desc = '[S]earch [N]otes [t]odos' })
vim.keymap.set('n', '<leader>sng', function() notes_live_grep { what = '' } end, { desc = '[S]earch [N]otes [g]rep' })
vim.keymap.set('n', '<leader>snf', function() tele_builtin.find_files { cwd = notes_dir } end, { desc = '[S]earch [N]otes [f]iles' })

-- {
--   -- go install github.com/zyedidia/eget@latest
--   -- eget zk-org/zk
--   'zk-org/zk-nvim',
--   config = function()
--     require('zk').setup {
--       -- See Setup section below
--     }
--   end,
-- },
