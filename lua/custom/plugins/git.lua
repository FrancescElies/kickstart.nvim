-- https://ofirgall.github.io/learn-nvim/chapters/12-git.html
-- practical.li gitlinker blame.nvim tinygit
--

local fn = require 'custom.fn'
local tele = require 'telescope.builtin'

vim.keymap.set('n', '<leader>gb', tele.git_branches, { desc = '[g]it [b]ranches' })
vim.keymap.set('n', '<leader>gL', tele.git_commits, { desc = '[g]it [l]og (cwd)' })
vim.keymap.set('n', '<leader>gl', tele.git_bcommits, { desc = '[g]it [l]og buffer' })
vim.keymap.set('n', '<leader>gt', tele.git_status, { desc = '[g]it [t]elescope status ' })
vim.keymap.set('n', '<leader>gz', tele.git_stash, { desc = '[g]it [z]stash' })
vim.keymap.set('v', '<leader>gl', tele.git_bcommits_range, { desc = '[g]it [l]og (sel. lines)' })

local function insert_my_commit_msg(buf)
  buf = buf or 0
  local path = 'MY_COMMIT_MSG.md'
  local text = { '', '' }
  if vim.fn.filereadable(path) == 0 then
    vim.list_extend(text, { '# MY_COMMIT_MSG.md missing' })
  else
    vim.list_extend(text, vim.fn.readfile(path))
  end
  vim.api.nvim_buf_set_lines(buf, 0, 0, false, text)
end

vim.api.nvim_create_user_command('MyCommitMsg', function() insert_my_commit_msg() end, { desc = 'insert MY_COMMIT_MSG.md' })

vim.api.nvim_create_autocmd('BufReadPost', {
  pattern = 'COMMIT_EDITMSG',
  callback = function(ev)
    -- defer until git's template/comments are in place
    vim.schedule(function()
      if vim.api.nvim_buf_is_valid(ev.buf) and vim.api.nvim_buf_get_lines(ev.buf, 0, 1, false)[1] == '' then insert_my_commit_msg(ev.buf) end
      if vim.api.nvim_get_current_buf() == ev.buf then vim.api.nvim_win_set_cursor(0, { 1, 0 }) end
    end)
  end,
})

--
-- vimdiff
--
do
  vim.opt.diffopt:append 'context:1000' -- show more context lines in hunks/commits
  vim.keymap.set('n', 'gh', '<cmd>diffget //2<cr>', { desc = 'get left diff' })
  vim.keymap.set('n', 'gl', '<cmd>diffget //3<cr>', { desc = 'get right diff' })
end

--
-- gitsigns
--
do
  vim.pack.add { fn.gh 'lewis6991/gitsigns.nvim' }
  local gitsigns = require 'gitsigns'
  gitsigns.setup {
    -- numhl = true, -- Toggle with `:Gitsigns toggle_numhl`
    linehl = false, -- Toggle with `:Gitsigns toggle_linehl`
    current_line_blame = false, -- Toggle with `:Gitsigns toggle_current_line_blame`
    on_attach = function(bufnr)
      local gitsigns = require 'gitsigns'

      local function map(mode, l, r, opts)
        opts = opts or {}
        opts.buffer = bufnr
        vim.keymap.set(mode, l, r, opts)
      end

      -- Navigation
      map('n', '[c', function()
        if vim.wo.diff then
          vim.cmd.normal { '[c', bang = true }
        else
          gitsigns.nav_hunk 'prev'
        end
        vim.cmd 'normal! zz'
      end, { desc = 'previous hunk' })
      map('n', ']c', function()
        if vim.wo.diff then
          vim.cmd.normal { ']c', bang = true }
        else
          gitsigns.nav_hunk 'next'
        end
        vim.cmd 'normal! zz'
      end, { desc = 'next hunk' })

      map('v', '<leader>hs', function() gitsigns.stage_hunk { vim.fn.line '.', vim.fn.line 'v' } end, { desc = '[s]tage' })
      map('v', '<leader>hr', function() gitsigns.reset_hunk { vim.fn.line '.', vim.fn.line 'v' } end, { desc = '[r]eset' })

      map('n', '<localleader>hb', gitsigns.blame, { desc = '[b]lame buffer' })
      map('n', '<leader>hb', gitsigns.toggle_current_line_blame, { desc = 'toggle [i]nline blame' })
      map('n', '<leader>hd', gitsigns.preview_hunk_inline, { desc = 'toggle [d]eleted' })
      map('n', '<leader>hdh', function() gitsigns.diffthis '@' end, { desc = '[d]iff..HEAD' })
      map('n', '<leader>hdi', gitsigns.diffthis, { desc = '[d]iff..index' })
      map('n', '<leader>hw', gitsigns.toggle_word_diff, { desc = 'toggle [w]ord diff' })
      map('n', '<leader>hl', gitsigns.blame_line, { desc = 'blame [l]ine' })
      map('n', '<leader>hp', gitsigns.preview_hunk, { desc = '[p]review' })
      map('n', '<leader>hq', function() gitsigns.setqflist 'all' end, { desc = '[q]uickfix project' })
      map('n', '<localleader>hq', gitsigns.setqflist, { desc = 'gitsigns [q]uickfix' })
      map('n', '<leader>hR', gitsigns.reset_buffer, { desc = '[R]eset buffer' })
      map('n', '<leader>hr', gitsigns.reset_hunk, { desc = '[r]eset' })
      map('n', '<leader>hS', gitsigns.stage_buffer, { desc = '[S]tage buffer' })
      map('n', '<leader>hs', gitsigns.stage_hunk, { desc = '[s]tage' })
      map('n', '<leader>hu', gitsigns.undo_stage_hunk, { desc = '[u]ndo stage' })
      map('n', '<leader>hw', gitsigns.toggle_word_diff, { desc = 'toggle [w]ord diff' })

      -- [h]unk as a vim text object
      vim.keymap.set({ 'o', 'x' }, 'ih', '<Cmd>Gitsigns select_hunk<CR>')
    end,
  }
end

-- do
--   vim.pack.add { fn.gh 'nvim-lua/plenary.nvim', fn.gh 'NeogitOrg/neogit' }
--   local neogit = require 'neogit'
--   neogit.setup {}
--   vim.keymap.set('n', '<leader>gs', function() neogit.open() end, { desc = '[g]it [s]tatus' })
--   vim.keymap.set('n', '<leader>gP', '<cmd>Neogit pull<cr>', { desc = '[g]it [p]ull' })
--   vim.keymap.set('n', '<leader>gp', '<cmd>Neogit push<cr>', { desc = '[g]it [P]ush' })
--   vim.keymap.set('n', '<leader>gc', '<cmd>Neogit commit<cr>', { desc = '[g]it [c]ommit' })
-- 
--   -- gB: open the commit under cursor (or the header commit) in the browser via az devops
--   local function open_commit(sha)
--     vim.system({ 'git', 'rev-parse', '--verify', sha .. '^{commit}' }, { text = true }, function(r)
--       local full = vim.trim(r.stdout or '')
--       if r.code ~= 0 or full == '' then return vim.schedule(function() vim.notify('git rev-parse failed for ' .. sha, vim.log.levels.ERROR) end) end
--       vim.system({ 'git', 'remote', 'get-url', 'origin' }, { text = true }, function(o1)
--         local origin = vim.trim(o1.stdout or '')
--         local repo = (origin:match '([^/]+)$' or ''):gsub('%.git$', '')
--         vim.system({ 'az', 'repos', 'show', '--repository', repo, '--query', 'webUrl', '-o', 'tsv' }, { text = true }, function(o2)
--           vim.schedule(function()
--             local base = vim.trim(o2.stdout or '')
--             if o2.code ~= 0 or base == '' then return vim.notify('az repos show failed: ' .. vim.trim(o2.stderr or ''), vim.log.levels.ERROR) end
--             vim.ui.open(base .. '/commit/' .. full)
--           end)
--         end)
--       end)
--     end)
--   end
-- 
--   vim.api.nvim_create_autocmd('FileType', {
--     pattern = 'Neogit*',
--     callback = function(ev)
--       vim.keymap.set('n', 'gB', function()
--         local sha = vim.fn.matchstr(vim.api.nvim_get_current_line(), '\\<[0-9a-f]\\{7,40}\\>')
--         if sha == '' then sha = vim.fn.matchstr(vim.fn.getline(1), '[0-9a-f]\\{7,40}') end
--         if sha == '' then return vim.notify('No commit hash found', vim.log.levels.WARN) end
--         open_commit(sha)
--       end, { buffer = ev.buf, desc = 'Open commit in browser' })
--     end,
--   })
-- end
-- fugitive (kept for easy switch back)
do
  vim.pack.add { fn.gh 'tpope/vim-fugitive' }
  vim.keymap.set('n', '<leader>gs', '<cmd>Git<cr>', { desc = '[g]it [s]tatus' })
  vim.keymap.set('n', '<leader>gP', '<cmd>Git pull<cr>', { desc = '[g]it [p]ull' })
  vim.keymap.set('n', '<leader>gp', '<cmd>Git push<cr>', { desc = '[g]it [P]ush' })
  vim.keymap.set('n', '<leader>gc', '<cmd>Git commit<cr>', { desc = '[g]it [c]ommit' })
  local fugitive_group = vim.api.nvim_create_augroup('my-fugitive', {})
  vim.api.nvim_create_autocmd('BufWinEnter', {
    group = fugitive_group,
    pattern = '*',
    callback = function(event)
      if vim.bo.ft ~= 'fugitive' then return end
      local opts = { buffer = event.buf }
      vim.keymap.set('n', '<localleader>p', '<cmd>Git push<cr>', opts)
      vim.keymap.set('n', '<localleader>f', '<cmd>Git push --force-with-lease<cr>', opts)
      vim.keymap.set('n', '<localleader>P', '<cmd>Git pull --rebase<cr>', opts)
      vim.keymap.set('n', '<localleader>t', ':Git push -u origin ', opts)
    end,
  })
  -- gB: open the commit under cursor (or the header commit) in the browser via az devops
  local function open_commit(sha)
    vim.system({ 'git', 'rev-parse', '--verify', sha .. '^{commit}' }, { text = true }, function(r)
      local full = vim.trim(r.stdout or '')
      if r.code ~= 0 or full == '' then return vim.schedule(function() vim.notify('git rev-parse failed for ' .. sha, vim.log.levels.ERROR) end) end
      vim.system({ 'git', 'remote', 'get-url', 'origin' }, { text = true }, function(o1)
        local origin = vim.trim(o1.stdout or '')
        local repo = (origin:match '([^/]+)$' or ''):gsub('%.git$', '')
        vim.system({ 'az', 'repos', 'show', '--repository', repo, '--query', 'webUrl', '-o', 'tsv' }, { text = true }, function(o2)
          vim.schedule(function()
            local base = vim.trim(o2.stdout or '')
            if o2.code ~= 0 or base == '' then return vim.notify('az repos show failed: ' .. vim.trim(o2.stderr or ''), vim.log.levels.ERROR) end
            vim.ui.open(base .. '/commit/' .. full)
          end)
        end)
      end)
    end)
  end
  vim.api.nvim_create_autocmd('FileType', {
    pattern = 'fugitive',
    callback = function(ev)
      vim.keymap.set('n', 'gB', function()
        local sha = vim.fn.matchstr(vim.api.nvim_get_current_line(), '\\<[0-9a-f]\\{7,40}\\>')
        if sha == '' then sha = vim.fn.matchstr(vim.fn.getline(1), '[0-9a-f]\\{7,40}') end
        if sha == '' then return vim.notify('No commit hash found', vim.log.levels.WARN) end
        open_commit(sha)
      end, { buffer = ev.buf, desc = 'Open commit in browser' })
    end,
  })
end
--
-- diffs
--
do
  vim.pack.add { fn.gh 'sindrets/diffview.nvim' }

  -- ]c/[c: next/prev change; past the last/first change of a file, go to the next/prev file
  local function change_or_file(key, select, start)
    return function()
      local before = vim.api.nvim_win_get_cursor(0)
      pcall(vim.cmd, 'normal! ' .. key)
      if vim.deep_equal(before, vim.api.nvim_win_get_cursor(0)) then
        require('diffview.actions')[select]()
        vim.schedule(function() pcall(vim.cmd, 'normal! ' .. start .. key) end) -- shortcut: misses a change on the first/last line
      end
    end
  end
  require('diffview').setup {
    keymaps = {
      view = {
        { 'n', ']c', change_or_file(']c', 'select_next_entry', 'gg'), { desc = 'Next change / next file' } },
        { 'n', '[c', change_or_file('[c', 'select_prev_entry', 'G'), { desc = 'Prev change / prev file' } },
      },
    },
  }

  local function diff_orig() vim.cmd [[vert new | set buftype=nofile | read ++edit # | 0d_  | diffthis | wincmd p | diffthis]] end
  vim.api.nvim_create_user_command('DiffOrig', diff_orig, {})
end

--
-- Advanced git search
--
do
  vim.pack.add { fn.gh 'aaronhallaert/advanced-git-search.nvim' }
  require('telescope').setup {
    extensions = {
      advanced_git_search = {
        git_flags = { '-c', 'delta.side-by-side=false' },
        git_diff_flags = {},
        git_log_flags = {},
        show_builtin_git_pickers = false,
        diff_plugin = 'diffview',
      },
    },
  }
  require('telescope').load_extension 'advanced_git_search'
  vim.keymap.set('n', '<leader>g/', '<cmd>AdvancedGitSearch<cr>', { desc = '[g]it [/] advanced search (menu)' })
end
