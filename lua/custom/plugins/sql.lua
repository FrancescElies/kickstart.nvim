local fn = require 'custom.fn'

vim.pack.add {
  fn.gh 'tpope/vim-dadbod',
  fn.gh 'kristijanhusak/vim-dadbod-ui',
  fn.gh 'kristijanhusak/vim-dadbod-completion',
}

vim.g.db_ui_use_nerd_fonts = 1

-- So that K on a word runs :DB EXPLAIN
vim.api.nvim_create_autocmd('FileType', {
  pattern = 'sql',
  callback = function() vim.bo.keywordprg = ':DB' end,
})

-- the `dadbod` completion source is registered in init.lua's blink.cmp setup
