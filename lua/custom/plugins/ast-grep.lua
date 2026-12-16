-- telescope-ast-grep: `:Telescope AST_grep` (needs the `ast-grep` binary)
-- Loaded after startup so a missing binary/extension cannot break it.
local fn = require 'custom.fn'

vim.pack.add { fn.gh 'ray-x/telescope-ast-grep.nvim' }

vim.keymap.set('n', '<leader>sT', '<cmd>Telescope AST_grep<cr>', { desc = 'search by as[t] grep' })

vim.schedule(function()
  local ok, err = pcall(function() require('telescope').load_extension 'ast_grep' end)
  if not ok then vim.notify('telescope-ast_grep: ' .. tostring(err):gsub('\n.*', ''), vim.log.levels.WARN) end
end)

-- The extension's `dumb_jump` half is not enabled: it requires the `core.global` module
-- (from the unpublished `ray-x/global.nvim`), so `:Telescope dumb_jump` cannot load.
