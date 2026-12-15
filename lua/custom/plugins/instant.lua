-- Collaborative editing, see nushell `nvim-share-host` / `nvim-share-join`.
local fn = require 'custom.fn'

vim.pack.add { fn.gh 'jbyuki/instant.nvim' }

vim.g.instant_username = vim.env.USERNAME or 'anon'
