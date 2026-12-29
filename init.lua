-- ============================================================
-- SECTION 1: FOUNDATION
-- options, leaders, basic keymaps, basic autocmds
-- ============================================================
do
  vim.loader.enable()

  -- must be set before plugins load
  vim.g.mapleader = ' '
  vim.g.maplocalleader = ','

  vim.g.have_nerd_font = true

  vim.o.number = true
  vim.o.relativenumber = true
  vim.o.mouse = 'a'
  vim.o.showmode = false

  -- deferred: setting it at startup costs startup time
  vim.schedule(function() vim.o.clipboard = 'unnamedplus' end)

  vim.o.breakindent = true
  vim.o.undofile = true

  vim.o.ignorecase = true
  vim.o.smartcase = true
  vim.o.signcolumn = 'yes'
  vim.o.updatetime = 250
  vim.o.timeoutlen = 300
  vim.o.splitright = true
  vim.o.splitbelow = true

  -- show tab/trailing/nbsp whitespace
  vim.o.list = true
  vim.opt.listchars = { tab = '» ', trail = '·', nbsp = '␣' }

  vim.o.inccommand = 'split'
  vim.o.cursorline = true
  vim.o.scrolloff = 5
  vim.o.confirm = true

  vim.keymap.set('n', '<Esc>', '<cmd>nohlsearch<CR>')

  vim.diagnostic.config {
    update_in_insert = false,
    severity_sort = true,
    float = { border = 'rounded', source = true },
    underline = { severity = { min = vim.diagnostic.severity.WARN } },
    virtual_text = false,
    virtual_lines = false,
    -- open the float when jumping with ]d / [d
    jump = {
      on_jump = function(_, bufnr) vim.diagnostic.open_float { bufnr = bufnr, scope = 'cursor', focus = false } end,
    },
  }

  vim.keymap.set('t', '<Esc><Esc>', '<C-\\><C-n>', { desc = 'Exit terminal mode' })

  -- split resize
  vim.keymap.set('n', '<M-,>', '<c-w>5<', { desc = 'narrow window' })
  vim.keymap.set('n', '<M-.>', '<c-w>5>', { desc = 'wider window' })
  vim.keymap.set('n', '<M-t>', '<C-W>+', { desc = 'taller window' })
  vim.keymap.set('n', '<M-s>', '<C-W>-', { desc = 'shorter window' })

  vim.api.nvim_create_autocmd('TextYankPost', {
    desc = 'Highlight on yank',
    group = vim.api.nvim_create_augroup('highlight-yank', { clear = true }),
    callback = function() vim.hl.on_yank() end,
  })
end

local fn = require 'custom.fn'
local gh = fn.gh

local is_win32 = vim.fn.has 'win32' == 1
local is_unix = not is_win32

-- ============================================================
-- SECTION 2: PLUGIN MANAGER INTRO
-- vim.pack intro, build hooks
-- ============================================================
do
  -- `:lua vim.pack.update()` to update, add `{ offline = true }` to only inspect

  -- run build steps after install/update
  vim.api.nvim_create_autocmd('PackChanged', {
    callback = function(ev)
      local name = ev.data.spec.name
      local kind = ev.data.kind
      if kind ~= 'install' and kind ~= 'update' then return end

      if name == 'telescope-fzf-native.nvim' then
        -- zig is what upstream recommends; fall back to make when it is missing
        if vim.fn.executable 'zig' == 0 then
          if vim.fn.executable 'make' == 1 then fn.run_build(name, { 'make' }, ev.data.path) end
          return
        end
        vim.system({ 'mkdir', 'build' }, { cwd = ev.data.path }):wait()
        local outfile = is_win32 and 'build/libfzf.dll' or 'build/libfzf.so'
        local cmd = {
          'zig',
          'cc',
          '-shared',
          '-O3',
          '-march=native',
          '-mtune=native',
          '-funroll-loops',
          '-fomit-frame-pointer',
          '-finline-functions',
          '-o',
          outfile,
          'src/fzf.c',
        }
        fn.run_build(name, cmd, ev.data.path)
        return
      end

      if name == 'LuaSnip' then
        if is_unix and vim.fn.executable 'make' == 1 then fn.run_build(name, { 'make', 'install_jsregexp' }, ev.data.path) end
        return
      end

      if name == 'nvim-treesitter' then
        if not ev.data.active then vim.cmd.packadd 'nvim-treesitter' end
        vim.cmd 'TSUpdate'
        return
      end

      if name == 'markdown-preview' then
        if vim.fn.executable 'npm' == 1 then fn.run_build(name, { 'npm', 'install' }, ev.data.path) end
        return
      end
    end,
  })
end

-- ============================================================
-- SECTION 3: UI / CORE UX PLUGINS
-- guess-indent, which-key, colorscheme, mini modules
-- ============================================================
do
  vim.pack.add { gh 'NMAC427/guess-indent.nvim' }
  require('guess-indent').setup {}

  if vim.g.have_nerd_font then vim.pack.add { gh 'nvim-tree/nvim-web-devicons' } end

  -- the single gitsigns setup lives in lua/custom/plugins/git.lua

  -- pending keybinds popup
  vim.pack.add { gh 'folke/which-key.nvim' }
  require('which-key').setup {
    preset = 'helix',
    -- Delay between pressing a key and opening which-key (milliseconds)
    delay = 0,
    icons = { mappings = vim.g.have_nerd_font },
    -- Document existing key chains
    spec = {

      { '<leader>C', group = 'Chat' },
      { '<leader>c', group = 'Chat' },
      { '<leader>g', group = 'Git', mode = { 'n', 'v' } },
      { '<leader>g/', group = 'Git search', mode = { 'n', 'v' } },
      { '<localleader>h', group = 'Git Hunk' },
      { '<leader>h', group = 'Git Hunk', mode = { 'n', 'v' } },
      { '<leader>l', group = 'Lua' },
      { '<leader>q', group = 'Quickfix' },
      { '<leader>s', group = 'Search' },
      { '<leader>sn', group = 'Notes' },
      { '<leader>t', group = 'Term' },
      { '<localleader>y', group = 'Yank' },
      { 'Z', group = 'Session', mode = { 'n' } },
      { 'gr', group = 'LSP Actions', mode = { 'n' } },
    },
  }

  vim.pack.add { gh 'folke/tokyonight.nvim' }
  ---@diagnostic disable-next-line: missing-fields
  require('tokyonight').setup {
    on_colors = function(color) color.comment = '#92b2d4' end,
    on_highlights = function(hl, color)
      hl.LineNr = { fg = color.green }
      hl.Comment = { fg = '#bb9af7', italic = true }
      hl.LineNrAbove = { fg = color.comment }
      hl.LineNrBelow = { fg = color.comment }
      hl.StatusLineNC = { fg = color.comment }
      hl.StatusLine = { fg = color.yellow }
      hl.DiagnosticUnnecessary = { fg = color.comment }
    end,
  }

  vim.cmd.colorscheme 'tokyonight-night'

  vim.pack.add { gh 'nvim-mini/mini.nvim' }

  require('mini.ai').setup {
    -- avoid conflicts with the built-in incremental selection mappings (0.12+)
    mappings = {
      around_next = 'aa',
      inside_next = 'ii',
    },
    n_lines = 500,
  }

  require('mini.surround').setup {}
  -- markdown link surrounding: saiwL / sdL / srLL
  vim.b.minisurround_config = {
    custom_surroundings = {
      L = {
        input = { '%[().-()%]%(.-%)' },
        output = function()
          local link = require('mini.surround').user_input 'Link: '
          return { left = '[', right = '](' .. link .. ')' }
        end,
      },
    },
  }

  local mini_misc = require 'mini.misc'
  mini_misc.setup()

  local zoom_backdrop
  local zoom = function()
    local w = math.min(100 + 8, vim.o.columns - 4) -- 100 text cols + gutter, never wider than the screen
    local zoomed = mini_misc.zoom(0, {
      width = w,
      col = math.floor((vim.o.columns - w) / 2), -- center it
    })

    if zoomed then
      local buf = vim.api.nvim_create_buf(false, true)
      zoom_backdrop = vim.api.nvim_open_win(buf, false, {
        relative = 'editor',
        row = 0,
        col = 0,
        width = vim.o.columns,
        height = vim.o.lines,
        style = 'minimal',
        focusable = false,
        zindex = 49, -- just below the zoom float (50)
      })
      vim.api.nvim_set_hl(0, 'ZoomBackdrop', { bg = '#000000' })
      vim.wo[zoom_backdrop].winhighlight = 'Normal:ZoomBackdrop'
      vim.wo[zoom_backdrop].winblend = 40
      -- also remove the backdrop when the zoom float closes some other way (e.g. :q)
      vim.api.nvim_create_autocmd('WinClosed', {
        pattern = tostring(vim.api.nvim_get_current_win()),
        once = true,
        callback = function() pcall(vim.api.nvim_win_close, zoom_backdrop, true) end,
      })
    else
      pcall(vim.api.nvim_win_close, zoom_backdrop, true)
    end
  end
  vim.keymap.set('n', '<leader>z', zoom, { desc = 'Zoom buffer' })
  vim.keymap.set('n', '<localleader>z', zoom, { desc = 'Zoom buffer' })

  local statusline = require 'mini.statusline'

  require('mini.statusline').setup {
    use_icons = vim.g.have_nerd_font,
    content = {
      active = function()
        local mode, mode_hl = statusline.section_mode { trunc_width = 120 }
        local git = statusline.section_git { trunc_width = 40 }
        local diff = statusline.section_diff { trunc_width = 75 }
        local diagnostics = statusline.section_diagnostics { trunc_width = 75 }
        local lsp = statusline.section_lsp { trunc_width = 75 }
        local filename = statusline.section_filename { trunc_width = 140 }
        local fileinfo = statusline.section_fileinfo { trunc_width = 120 }
        local location = statusline.section_location { trunc_width = 75 }
        -- local location = function() return '%2l:%-2v' end
        local search = statusline.section_searchcount { trunc_width = 75 }
        local pid = tostring(vim.fn.getpid())

        return statusline.combine_groups {
          { hl = mode_hl, strings = { mode } },
          { hl = 'MiniStatuslineDevinfo', strings = { git, diagnostics } },
          '%<',
          { hl = 'MiniStatuslineFilename', strings = { filename } },
          '%=',
          { hl = 'MiniStatuslineFileinfo', strings = { fileinfo } },
          { hl = mode_hl, strings = { location } },
          { hl = 'StatuslinePid', strings = { 'pid:' .. pid } },
        }
      end,
    },
  }

  -- close quickfix first, otherwise it is restored as an empty buffer
  require('mini.sessions').setup { hooks = { pre = { write = function() vim.cmd 'cclose' end } } }
  vim.o.sessionoptions = 'blank,buffers,curdir,folds,help,tabpages,winsize,winpos,terminal,localoptions'
  vim.keymap.set('n', 'ZW', ':lua MiniSessions.write()<cr>', { desc = '[s]ession [w]rite' })
  vim.keymap.set('n', 'ZD', ':lua MiniSessions.delete()<cr>', { desc = '[s]ession [d]elete' })
  vim.keymap.set('n', 'ZS', ':lua MiniSessions.select()<cr>', { desc = '[s]ession [s]elect' })
  vim.keymap.set('n', 'ZR', ':lua MiniSessions.restart()<cr>', { desc = '[s]ession [r]estart' })

  require 'custom.mini-files'

  local mini_trailspace = require 'mini.trailspace'
  mini_trailspace.setup()
  vim.keymap.set('n', '<localleader>W', function() mini_trailspace.trim() end, { desc = 'trailing [W]hitespaces' })
  vim.keymap.set('n', '<localleader><space>', '<cmd>g/^$/,/./-j<cr>', { desc = 'clean consecutive empty lines' })

  local mini_align = require 'mini.align'
  mini_align.setup()

  local hipatterns = require 'mini.hipatterns'

  hipatterns.setup {
    highlighters = {
      fixme = { pattern = 'FIXME', group = 'MiniHipatternsFixme' },
      hack = { pattern = 'HACK', group = 'MiniHipatternsHack' },
      todo = { pattern = 'TODO', group = 'MiniHipatternsTodo' },
      note = { pattern = 'NOTE', group = 'MiniHipatternsNote' },
      done = { pattern = 'DONE', group = hipatterns.compute_hex_color_group('#caffbf', 'bg') },
      delegated = { pattern = 'DELEGATED', group = hipatterns.compute_hex_color_group('#a0c4ff', 'bg') },
      waiting = { pattern = 'WAITING', group = hipatterns.compute_hex_color_group('#a0a4dd', 'bg') },
      onhold = { pattern = 'ONHOLD', group = hipatterns.compute_hex_color_group('#ddbe0b', 'bg') },
      inprogress = { pattern = 'INPROGRESS', group = hipatterns.compute_hex_color_group('#fdffb6', 'bg') },
      wont = { pattern = 'WONT', group = hipatterns.compute_hex_color_group('#ababab', 'bg') },
      hex_color = hipatterns.gen_highlighter.hex_color(),
      censor = {
        pattern = 'password: ()%S+()',
        group = '',
        extmark_opts = function(_, match, _)
          -- censors certain sensitive information
          local mask = string.rep('x', vim.fn.strchars(match))
          return {
            virt_text = { { mask, 'Comment' } },
            virt_text_pos = 'overlay',
            priority = 200,
            right_gravity = false,
          }
        end,
      },
    },
  }
end

-- ============================================================
-- SECTION 4: SEARCH & NAVIGATION
-- Telescope setup, keymaps, LSP picker mappings
-- ============================================================
do
  -- <c-/> in insert mode or ? in normal mode shows the picker keymaps
  ---@type (string|vim.pack.Spec)[]
  local telescope_plugins = {
    gh 'nvim-lua/plenary.nvim',
    gh 'nvim-telescope/telescope.nvim',
    -- routes `vim.ui.select` through telescope
    gh 'nvim-telescope/telescope-ui-select.nvim',
  }
  if vim.fn.executable 'make' == 1 then table.insert(telescope_plugins, gh 'nvim-telescope/telescope-fzf-native.nvim') end

  -- NOTE: vim.pack.add accepts a list
  vim.pack.add(telescope_plugins)

  local function switch_to_grep(prompt_bufnr)
    local opts = {}
    local current_input = require('telescope.actions.state').get_current_line()
    local selected_entry = require('telescope.actions.state').get_selected_entry()
    local cwd = getmetatable(selected_entry).cwd
    require('telescope.actions').close(prompt_bufnr)
    require('telescope.builtin').live_grep { default_text = current_input, cwd = cwd }
  end

  local function cd_buffer_dir(prompt_bufnr)
    local selection = require('telescope.actions.state').get_selected_entry()
    local dir = vim.fn.fnamemodify(selection.path, ':p:h')
    require('telescope.actions').close(prompt_bufnr)
    vim.cmd(string.format('silent lcd %s', dir))
  end

  local function insert_path(prompt_bufnr)
    local entry = require('telescope.actions.state').get_selected_entry()
    require('telescope.actions').close(prompt_bufnr)
    local path = entry.path or entry.filename or entry[1] -- absolute path
    path = vim.fn.fnamemodify(path, ':.') -- relative to cwd
    vim.api.nvim_put({ path }, 'c', true, true)
  end

  require('telescope').setup {
    -- see `:help telescope.setup()`
    defaults = {
      layout_strategy = 'vertical',
      mappings = {
        i = {
          ['<M-?>'] = 'which_key', -- alacritty on Windows doesn't send <c-/>
          ['<M-/>'] = 'to_fuzzy_refine', -- alacritty on Windows doesn't send <c-enter>
          ['<c-enter>'] = 'to_fuzzy_refine',
          ['<c-space>'] = 'to_fuzzy_refine',
          ['<c-s>'] = switch_to_grep,
          ['<c-i>'] = insert_path,
        },
        n = {
          ['gh'] = require('telescope.actions').cycle_previewers_prev,
          ['gl'] = require('telescope.actions').cycle_previewers_next,
          ['gc'] = cd_buffer_dir,
          ['gi'] = insert_path,
          ['gt'] = require('telescope.actions.layout').toggle_preview,
        },
      },
    },
    pickers = {
      buffers = {
        show_all_buffers = true,
        sort_lastused = true,
        mappings = {
          n = {
            ['D'] = require('telescope.actions').delete_buffer,
          },
        },
      },
      git_status = {
        mappings = {
          i = { ['c-c'] = { '<cmd>Git commit<cr>', type = 'command' } },
          n = { ['c'] = { '<cmd>Git commit<cr>', type = 'command' } },
        },
      },
    },
    extensions = {
      ['ui-select'] = {
        require('telescope.themes').get_dropdown(),
      },
      repo = {
        list = {
          fd_opts = { '--no-ignore-vcs' },
          search_dirs = { vim.fn.expand '~/src' },
        },
      },
      -- telescope-fzf-native.nvim calls its extension 'fzf'
      fzf = {
        fuzzy = true, -- false = exact matching only
        override_generic_sorter = true,
        override_file_sorter = true,
        case_mode = 'smart_case', -- 'ignore_case' | 'respect_case'
      },
    },
  }

  ---@param name string
  local function telescope_load_extension(name)
    if not pcall(require('telescope').load_extension, name) then vim.notify('telescope extension loading failed: ' .. name, vim.log.levels.WARN) end
  end

  -- the native sorter pulls in telescope early, so keep it off the startup path
  vim.schedule(function() telescope_load_extension 'fzf' end)
  telescope_load_extension 'live-multi-grep'
  telescope_load_extension 'ui-select'

  local builtin = require 'telescope.builtin'
  local function tele_find_all_files() builtin.find_files { no_ignore = true, no_ignore_parent = true, hidden = true } end
  local function find_files_buf_dir() builtin.find_files { cwd = vim.fn.expand '%:p:h' } end
  vim.keymap.set('n', '<leader>sd', builtin.diagnostics, { desc = '[S]earch [d]iagnostics' })
  vim.keymap.set('n', '<leader>sm', builtin.marks, { desc = '[S]earch [M]arks' })
  vim.keymap.set('n', '<leader>sM', builtin.man_pages, { desc = '[S]earch [M]an pages' })
  vim.keymap.set('n', '<leader>sh', builtin.help_tags, { desc = '[S]earch [H]elp' })
  vim.keymap.set('n', '<leader>sk', builtin.keymaps, { desc = '[S]earch [K]eymaps' })
  -- <leader>sf / <leader>sg / <leader>sw backend: 'telescope' or 'fff'
  vim.g.search_backend = vim.g.search_backend or 'fff'
  local function use_fff() return vim.g.search_backend == 'fff' end
  local function toggle_search_backend()
    vim.g.search_backend = use_fff() and 'telescope' or 'fff'
    vim.notify('Search backend: ' .. vim.g.search_backend)
  end
  vim.api.nvim_create_user_command('SearchBackendToggle', toggle_search_backend, { desc = 'Toggle sf/sg/sr picker between telescope and fff' })
  vim.keymap.set('n', '<leader>sx', toggle_search_backend, { desc = '[S]earch e[x]change picker (telescope/fff)' })
  vim.keymap.set('n', '<leader>sf', function()
    if use_fff() then
      require('fff').find_files()
    else
      builtin.find_files()
    end
  end, { desc = '[S]earch [F]iles' })
  vim.keymap.set('n', '<leader>sF', find_files_buf_dir, { desc = "[S]earch [F]iles in buf's dir" })
  vim.keymap.set('n', '<leader>sa', tele_find_all_files, { desc = '[S]earch [A]ll files' })
  vim.keymap.set('n', '<leader>ss', builtin.builtin, { desc = '[S]earch [S]elect Telescope' })
  vim.keymap.set({ 'n', 'v' }, '<leader>sw', function()
    if use_fff() then
      require('fff').live_grep_under_cursor()
    else
      builtin.grep_string()
    end
  end, { desc = '[S]earch current [W]ord' })
  vim.keymap.set('n', '<leader>sg', function()
    if use_fff() then
      require('fff').live_grep()
    else
      vim.cmd 'Telescope live-multi-grep'
    end
  end, { desc = '[S]earch by [G]rep' })
  vim.keymap.set('n', '<leader>sp', require('custom.repo-select').project_file_picker, { desc = '[S]earch [P]roject files' })
  vim.keymap.set('n', '<leader>sr', function()
    if use_fff() then
      vim.cmd 'FFFResume'
    else
      builtin.resume()
    end
  end, { desc = '[S]earch [R]esume' })
  vim.keymap.set('n', '<leader>s.', builtin.oldfiles, { desc = '[S]earch Recent Files ("." for repeat)' })
  vim.keymap.set('n', '<leader>st', builtin.treesitter, { desc = '[S]earch [T]reesitter' })
  vim.keymap.set('n', '<leader><leader>', builtin.buffers, { desc = '[ ] Find existing buffers' })
  vim.keymap.set('n', '<leader>sc', builtin.commands, { desc = '[S]earch [C]ommands' })
  vim.keymap.set('n', 'ls', builtin.buffers, { desc = '[ ] Find existing buffers' })
  vim.keymap.set('n', '<leader>se', function()
    if vim.fn.executable 'semble' == 0 then
      return vim.notify('semble not installed: `uv tool install semble`', vim.log.levels.WARN)
    end
    require('custom.semble').picker()
  end, { desc = '[S]earch [e]verything (semble semantic)' })
  vim.keymap.set('n', '<leader>sE', function()
    require('custom.semble').related_picker()
  end, { desc = '[S]earch r[E]lated code (semble)' })
  vim.keymap.set(
    'n',
    '<leader>sl',
    function() require('telescope.builtin').find_files { cwd = vim.fs.joinpath(vim.fn.stdpath 'config') } end,
    { desc = '[S]earch [l]ua config' }
  )
  vim.keymap.set(
    'n',
    '<leader>su',
    function() require('telescope.builtin').find_files { cwd = vim.fs.joinpath(vim.fn.stdpath 'data') } end,
    { desc = '[S]earch l[u]a packages' }
  )
  vim.keymap.set('n', '<leader>sz', builtin.spell_suggest, { desc = 'Spell suggest (Telescope)' })

  vim.api.nvim_create_autocmd('LspAttach', {
    group = vim.api.nvim_create_augroup('telescope-lsp-attach', { clear = true }),
    callback = function(event)
      local buf = event.buf
      vim.keymap.set('n', 'grr', builtin.lsp_references, { buffer = buf, desc = '[G]oto [R]eferences' })
      vim.keymap.set('n', 'gri', builtin.lsp_implementations, { buffer = buf, desc = '[G]oto [I]mplementation' })
      vim.keymap.set('n', 'grd', builtin.lsp_definitions, { buffer = buf, desc = '[G]oto [D]efinition' })
      vim.keymap.set('n', 'gO', builtin.lsp_document_symbols, { buffer = buf, desc = 'Open Document Symbols' })
      vim.keymap.set('n', 'gW', builtin.lsp_dynamic_workspace_symbols, { buffer = buf, desc = 'Open Workspace Symbols' })
      vim.keymap.set('n', 'grt', builtin.lsp_type_definitions, { buffer = buf, desc = '[G]oto [T]ype Definition' })
    end,
  })

  vim.keymap.set(
    'n',
    '<leader>/',
    function()
      builtin.current_buffer_fuzzy_find(require('telescope.themes').get_dropdown {
        winblend = 10,
        previewer = false,
      })
    end,
    { desc = '[/] Fuzzily search in current buffer' }
  )

  vim.keymap.set(
    'n',
    '<leader>s/',
    function()
      builtin.live_grep {
        grep_open_files = true,
        prompt_title = 'Live Grep in Open Files',
      }
    end,
    { desc = '[S]earch [/] in Open Files' }
  )

  -- <leader>sN: this config; <leader>sn is the notes group (lua/custom/plugins/notes.lua)
  vim.keymap.set('n', '<leader>sN', function() builtin.find_files { cwd = vim.fn.stdpath 'config' } end, { desc = '[S]earch [N]eovim files' })
end

-- ============================================================
-- SECTION 5: LSP
-- LSP keymaps, server configuration, Mason tools installations
-- ============================================================
do
  vim.pack.add { gh 'j-hui/fidget.nvim' }
  require('fidget').setup {}

  vim.api.nvim_create_autocmd('LspAttach', {
    group = vim.api.nvim_create_augroup('kickstart-lsp-attach', { clear = true }),
    callback = function(event)
      local map = function(keys, func, desc, mode)
        mode = mode or 'n'
        vim.keymap.set(mode, keys, func, { buffer = event.buf, desc = 'LSP: ' .. desc })
      end

      map('grn', vim.lsp.buf.rename, '[R]e[n]ame')

      map('gra', vim.lsp.buf.code_action, '[G]oto Code [A]ction', { 'n', 'x' })

      -- declaration, not definition (e.g. the C header)
      map('grD', vim.lsp.buf.declaration, '[G]oto [D]eclaration')

      -- highlight references of the word under the cursor while it rests there
      local client = vim.lsp.get_client_by_id(event.data.client_id)
      if client and client:supports_method('textDocument/documentHighlight', event.buf) then
        local highlight_augroup = vim.api.nvim_create_augroup('kickstart-lsp-highlight', { clear = false })
        vim.api.nvim_create_autocmd({ 'CursorHold', 'CursorHoldI' }, {
          buffer = event.buf,
          group = highlight_augroup,
          callback = vim.lsp.buf.document_highlight,
        })

        vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI' }, {
          buffer = event.buf,
          group = highlight_augroup,
          callback = vim.lsp.buf.clear_references,
        })

        vim.api.nvim_create_autocmd('LspDetach', {
          group = vim.api.nvim_create_augroup('kickstart-lsp-detach', { clear = true }),
          callback = function(event2)
            vim.lsp.buf.clear_references()
            vim.api.nvim_clear_autocmds { group = 'kickstart-lsp-highlight', buffer = event2.buf }
          end,
        })
      end

      -- inlay hints displace code, so keep this opt-in
      if client and client:supports_method('textDocument/inlayHint', event.buf) then
        map('coh', function() vim.lsp.inlay_hint.enable(not vim.lsp.inlay_hint.is_enabled { bufnr = event.buf }) end, 'Inlay [H]ints')
      end
    end,
  })

  local servers = require 'custom.lsp-servers'

  vim.pack.add {
    gh 'neovim/nvim-lspconfig',
    gh 'mason-org/mason.nvim',
    gh 'mason-org/mason-lspconfig.nvim',
    gh 'WhoIsSethDaniel/mason-tool-installer.nvim',
  }

  require('mason').setup {}

  -- `:Mason` to inspect/install tools manually
  local ensure_installed = vim.tbl_keys(servers or {})
  vim.list_extend(ensure_installed, {
    -- You can add other tools here that you want Mason to install
  })

  require('mason-tool-installer').setup { ensure_installed = ensure_installed }

  for name, server in pairs(servers) do
    vim.lsp.config(name, server)
    vim.lsp.enable(name)
  end
end

-- ============================================================
-- SECTION 6: FORMATTING
-- conform.nvim setup and keymap
-- ============================================================
do
  -- [[ Formatting ]]
  vim.pack.add { gh 'stevearc/conform.nvim' }
  require('conform').setup {
    notify_on_error = true,
    format_on_save = false,
    default_format_opts = {
      lsp_format = 'fallback', -- Use external formatters if configured below, otherwise use LSP formatting. Set to `false` to disable LSP formatting entirely.
    },
    -- You can also specify external formatters in here.
    formatters_by_ft = {
      xml = { 'xmlformatter' },
      sh = { 'shfmt' },
      lua = { 'stylua' },
      -- nushell: not in the mason registry, install with `cargo install nufmt`
      nu = { 'nufmt' },
      go = { 'goimports', 'gofmt' },
      rust = { 'rustfmt', lsp_format = 'fallback' },
      toml = { 'taplo', lsp_format = 'fallback' },
      python = function(bufnr)
        ---@param formatter string The name of the formatter
        ---@param buf? integer
        local finfo = function(formatter, buf) return require('conform').get_formatter_info(formatter, buf).available and formatter or nil end
        local formatters = {
          finfo('ruff_format', bufnr),
          finfo('ruff_fix', bufnr),
          finfo('ruff_organize_imports', bufnr),
          finfo('black', bufnr),
        }
        local available = vim.tbl_filter(function(x) return x ~= nil end, formatters)
        return available
      end,
      typescript = { 'prettierd', 'prettier', stop_after_first = true, lsp_format = 'fallback' },
      json = { 'prettierd', 'prettier', stop_after_first = true, lsp_format = 'fallback' },
      -- stop_after_first: use the first formatter that is actually installed
      javascript = { 'prettierd', 'prettier', stop_after_first = true, lsp_format = 'fallback' },
      typst = { 'typstyle', 'prettypst', stop_after_first = true, lsp_format = 'fallback' },
      -- '_': only for filetypes without a configured formatter
      ['_'] = { 'trim_whitespace' },
    },
  }

  vim.keymap.set({ 'n', 'v' }, '<localleader>f', function() require('conform').format { async = true } end, { desc = '[F]ormat buffer' })
end

-- ============================================================
-- SECTION 7: AUTOCOMPLETE & SNIPPETS
-- blink.cmp and luasnip setup
-- ============================================================
do
  vim.pack.add { { src = gh 'L3MON4D3/LuaSnip', version = vim.version.range '2.*' } }
  require('luasnip').setup {}

  local ls = require 'luasnip'
  -- in cpp, fall back to the c snippets
  ls.filetype_set('cpp', { 'c' })
  for _, ft_path in ipairs(vim.api.nvim_get_runtime_file('lua/custom/snippets/*.lua', true)) do
    loadfile(ft_path)()
  end
  require('luasnip.loaders.from_lua').lazy_load { include = { 'all', 'cpp', 'c' } }

  -- append the visual selection to lua/custom/snippets/<filetype>.lua
  vim.keymap.set('v', '<localleader>S', function() require('custom.snippet_from_selection').create() end, { desc = '[S]nippet from selection' })

  vim.pack.add { gh 'rafamadriz/friendly-snippets' }
  require('luasnip.loaders.from_vscode').lazy_load()

  vim.pack.add { { src = gh 'saghen/blink.cmp', version = vim.version.range '1.*' } }
  require('blink.cmp').setup {
    keymap = {
      -- presets: 'default', 'super-tab', 'enter', 'none' (`:help blink-cmp-config-keymap`)
      preset = 'default',
    },

    appearance = {
      -- 'mono' (Nerd Font Mono) or 'normal' (Nerd Font)
      nerd_font_variant = 'mono',
    },

    completion = {
      documentation = { auto_show = false, auto_show_delay_ms = 500 },
    },

    sources = {
      default = { 'lsp', 'path', 'snippets', 'buffer' },
      per_filetype = {
        markdown = { 'lsp', 'path', 'snippets' },
      },
    },
    snippets = { preset = 'luasnip' },

    -- 'prefer_rust_with_warning' downloads a prebuilt binary; 'lua' is the pure-lua fallback
    fuzzy = { implementation = 'prefer_rust_with_warning' },

    signature = { enabled = true },
  }
end

-- ============================================================
-- SECTION 8: TREESITTER
-- Parser installation, syntax highlighting, folds, indentation
-- ============================================================
do
  vim.pack.add { { src = gh 'nvim-treesitter/nvim-treesitter', version = 'main' } }

  local parsers = { 'bash', 'c', 'diff', 'html', 'lua', 'luadoc', 'markdown', 'markdown_inline', 'query', 'vim', 'vimdoc' }
  -- only install what is missing, so startup does not redo work
  local installed = require('nvim-treesitter').get_installed 'parsers'
  local missing = vim.tbl_filter(function(p) return not vim.tbl_contains(installed, p) end, parsers)
  if #missing > 0 then require('nvim-treesitter').install(missing) end

  ---@param buf integer
  ---@param language string
  local function treesitter_try_attach(buf, language)
    if not vim.treesitter.language.add(language) then return end
    vim.treesitter.start(buf, language)

    -- treesitter folds
    vim.wo.foldexpr = 'v:lua.vim.treesitter.foldexpr()'
    vim.wo.foldmethod = 'expr'
    vim.opt.foldlevelstart = 999
    vim.opt.foldopen:remove 'block' -- avoid fold opening when moving {, [[ ...

    local has_indent_query = vim.treesitter.query.get(language, 'indents') ~= nil
    -- without an indent query, indentexpr falls back to vim's builtin one
    if has_indent_query then vim.bo.indentexpr = "v:lua.require'nvim-treesitter'.indentexpr()" end
  end

  local available_parsers = require('nvim-treesitter').get_available()
  vim.api.nvim_create_autocmd('FileType', {
    callback = function(args)
      local buf, filetype = args.buf, args.match

      local language = vim.treesitter.language.get_lang(filetype)
      if not language then return end

      local installed_parsers = require('nvim-treesitter').get_installed 'parsers'

      if vim.tbl_contains(installed_parsers, language) then
        treesitter_try_attach(buf, language)
      elseif vim.tbl_contains(available_parsers, language) then
        -- install, then attach
        require('nvim-treesitter').install(language):await(function() treesitter_try_attach(buf, language) end)
      else
        -- parser exists outside nvim-treesitter
        treesitter_try_attach(buf, language)
      end
    end,
  })
end

-- ============================================================
-- SECTION 9: CUSTOM PLUGINS
-- everything under lua/custom/plugins/
-- ============================================================
require 'custom.plugins'

-- vim: ts=2 sts=2 sw=2 et
