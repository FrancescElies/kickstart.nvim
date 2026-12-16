-- gqip   Reflow current paragraph to textwidth.
-- gqG    Reflow entire message.
-- gwip   Reflow without moving cursor (useful variant).

-- etiquette
vim.opt_local.textwidth = 72
vim.opt_local.wrap = true

-- wrap while typing, respect comments (">" quoting), auto-format paragraphs
vim.opt_local.formatoptions:append 't' -- auto-wrap text
vim.opt_local.formatoptions:append 'c' -- auto-wrap comments (quoted emails)
vim.opt_local.formatoptions:append 'r' -- insert comment leader on enter
vim.opt_local.formatoptions:append 'o' -- continue comments when using 'o' or 'o'
vim.opt_local.formatoptions:append 'l' -- do not break long lines automatically when editing existing text

-- recognize email quoting
vim.opt_local.comments = 'b:>'

-- Spell check enabled
vim.opt_local.spell = true
vim.opt_local.spelllang = 'en'

-- highlight trailing whitespace
vim.opt_local.list = true
vim.opt_local.listchars = 'trail:·'

vim.opt_local.expandtab = true
vim.opt_local.tabstop = 4
vim.opt_local.shiftwidth = 4
