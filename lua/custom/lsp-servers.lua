-- `:LspLog`; raise to 'debug' only while troubleshooting
vim.lsp.log.set_level 'warn'

local js_format = {
  format = {
    baseIndentSize = 0,
    convertTabsToSpaces = true,
    indentSize = 2,
    indentStyle = 'Smart',
    insertSpaceAfterCommaDelimiter = true,
    insertSpaceAfterConstructor = false,
    insertSpaceAfterFunctionKeywordForAnonymousFunctions = true,
    insertSpaceAfterKeywordsInControlFlowStatements = true,
    insertSpaceAfterOpeningAndBeforeClosingEmptyBraces = true,
    insertSpaceAfterOpeningAndBeforeClosingJsxExpressionBraces = false,
    insertSpaceAfterOpeningAndBeforeClosingNonemptyBraces = true,
    insertSpaceAfterOpeningAndBeforeClosingNonemptyBrackets = false,
    insertSpaceAfterOpeningAndBeforeClosingNonemptyParenthesis = false,
    insertSpaceAfterOpeningAndBeforeClosingTemplateStringBraces = false,
    insertSpaceAfterSemicolonInForStatements = true,
    insertSpaceAfterTypeAssertion = false,
    insertSpaceBeforeAndAfterBinaryOperators = true,
    insertSpaceBeforeFunctionParenthesis = false,
    insertSpaceBeforeTypeAnnotation = false,
    newLineCharacter = '\n',
    placeOpenBraceOnNewLineForControlBlocks = false,
    placeOpenBraceOnNewLineForFunctions = false,
    semicolons = 'insert',
    tabSize = 2,
    trimTrailingWhitespace = true,
  },
}

-- :LspLog
-- Search for workspace/didChangeConfiguration or initializationOptions in the log to see what was sent.

-- Enable the following language servers
--  Feel free to add/remove any LSPs that you want here. They will automatically be installed.
--  See `:help lsp-config` for information about keys and how to configure
---@type table<string, vim.lsp.Config>
local servers = {
  -- harper_ls = { -- typos
  --   filetypes = { 'yaml', 'markdown', 'gitcommit', 'text', 'asciidoc' },
  --   root_dir = require('lspconfig.util').root_pattern('.harper.toml', '.git'),
  --   settings = {
  --     ['harper-ls'] = {
  --       diagnosticSeverity = 'hint',
  --       dialect = 'American',
  --       userDictPath = vim.fn.expand '~/src/kickstart.nvim/dict.txt',
  --       linters = {
  --         SpellCheck = true,
  --         SentenceCapitalization = false,
  --         LongSentences = true,
  --         RepeatedWords = true,
  --         Spaces = true,
  --         AvoidCurses = true,
  --       },
  --     },
  --   },
  -- },
  -- typos_lsp = {
  --   init_options = { diagnosticSeverity = 'Warning' },
  --   root_dir = require('lspconfig.util').root_pattern('.typos.toml', '_typos.toml', '.git'),
  -- },
  clangd = {
    cmd = {
      'clangd',
      '--background-index', -- persist index on disk
      '--clang-tidy', -- enables tidy
      '--fallback-style="{BasedOnStyle: LLVM, IndentWidth: 4}"',
      '--log=verbose',
      '--enable-config',
      --- NOTE: see .clang-tidy in repo for example
    },
  },
  -- bacon_ls = {
  --   init_options = {
  --     cargo = { updateOnInsert = true },
  --   },
  --   settings = {
  --     bacon_ls = {
  --       backend = 'cargo',
  --       cargo = {
  --         command = 'clippy',
  --         -- updateOnInsert lives in init_options above; only the
  --         -- runtime knob lives here:
  --         updateOnInsertDebounceMillis = 500,
  --       },
  --     },
  --   },
  -- },
  -- gopls = {},
  -- pyright = {},

  -- := vim.lsp.get_active_clients({name = "rust_analyzer"})[1].config.settings
  -- :lua vim.lsp.buf.execute_command({command = "rust_analyzer.serverStatus"})
  -- := vim.inspect(vim.lsp.get_active_clients({name = "rust_analyzer"})[1])
  --
  -- https://rust-analyzer.github.io/manual.html
  -- rust-analyzer --print-config-schema
  -- https://rust-analyzer.github.io/book/configuration.html
  -- https://github.com/BurntSushi/dotfiles/blob/a6c516e6c4c7f7afae4f3171be4c5404d367ffbe/.config/ag/nvim/default#L16
  -- see `lsp-init.lua` too
  rust_analyzer = {
    settings = {
      ['rust-analyzer'] = {
        check = { command = 'check' },
        -- checkOnSave = false, -- bacon-ls will provide
        checkOnSave = true,
        diagnostics = {
          -- enable = false, -- bacon-ls will provide
          enable = true,
          disabled = {
            'inactive-code',
            'incorrect-ident-case',
            'unlinked-file',
            'unresolved-macro-call',
            'unresolved-proc-macro',
          },
          styleLints = { enable = true },
          experimental = { enable = true },
        },
        assist = {
          importGranularity = 'module',
          importPrefix = 'by_self',
        },
        inlayHints = {
          enabled = true,
          chainingHints = { enable = false },
          closingBraceHints = { enable = false },
          bindingModeHints = { enable = true },
          closureCaptureHints = { enable = true },
          closureReturnTypeHints = { enable = 'always' },
          expressionAdjustmentHints = { enable = 'always' },
          lifetimeElisionHints = { enable = 'always', useParameterNames = true },
          reborrowHints = { enable = 'always' },
          typeHints = {
            hideClosureInitialization = true,
            hideNamedConstructor = true,
          },
        },
        lens = {
          enable = true,
          references = {
            adt = { enable = true }, -- structs/enums/unions
            enumVariant = { enable = true },
            method = { enable = true }, -- method-level specifically
            trait = { enable = true },
          },
          updateTest = { enable = true },
          implementations = { enable = true },
          run = { enable = true }, --  ▶ Run button
          debug = { enable = true }, -- ▶ Debug button
        },
      },
    },
  },
  -- ... etc. See `:help lspconfig-all` for a list of all the pre-configured LSPs
  --
  -- Some languages (like typescript) have entire language plugins that can be useful:
  --    https://github.com/pmizio/typescript-tools.nvim
  -- But for many setups, the LSP (`ts_ls`) will work just fine
  -- ts_ls = {
  --   init_options = {
  --     provideFormatter = false,
  --   },
  --   typescript = {
  --     format = js_format,
  --     inlayHints = {
  --       includeInlayParameterNameHints = 'all', -- 'none' | 'literals' | 'all'
  --       includeInlayParameterNameHintsWhenArgumentMatchesName = true,
  --       includeInlayVariableTypeHints = true,
  --       includeInlayFunctionParameterTypeHints = true,
  --       includeInlayVariableTypeHintsWhenTypeMatchesName = true,
  --       includeInlayPropertyDeclarationTypeHints = true,
  --       includeInlayFunctionLikeReturnTypeHints = true,
  --       includeInlayEnumMemberValueHints = true,
  --     },
  --   },
  --   javascript = {
  --     format = js_format,
  --     inlayHints = {
  --       includeInlayParameterNameHints = 'all', -- 'none' | 'literals' | 'all'
  --       includeInlayParameterNameHintsWhenArgumentMatchesName = true,
  --       includeInlayVariableTypeHints = true,
  --
  --       includeInlayFunctionParameterTypeHints = true,
  --       includeInlayVariableTypeHintsWhenTypeMatchesName = true,
  --       includeInlayPropertyDeclarationTypeHints = true,
  --       includeInlayFunctionLikeReturnTypeHints = true,
  --       includeInlayEnumMemberValueHints = true,
  --     },
  --   },
  -- },

  --
  -- powershell_es = {
  --   settings = {
  --     powershell = {
  --       -- https://github.com/PowerShell/PowerShellEditorServices/blob/main/docs/guide/getting_started.md
  --       -- https://github.com/PowerShell/PowerShellEditorServices/blob/main/src/PowerShellEditorServices/Services/Workspace/LanguageServerSettings.cs
  --       codeFormatting = { Preset = 'OTBS' },
  --     },
  --   },
  -- },
  stylua = {}, -- Used to format Lua code
  lua_ls = {
    on_init = function(client)
      client.server_capabilities.documentFormattingProvider = false -- Disable formatting (formatting is done by stylua)

      if client.workspace_folders then
        local path = client.workspace_folders[1].name
        if path ~= vim.fn.stdpath 'config' and (vim.uv.fs_stat(path .. '/.luarc.json') or vim.uv.fs_stat(path .. '/.luarc.jsonc')) then return end
      end

      client.config.settings.Lua = vim.tbl_deep_extend('force', client.config.settings.Lua, {
        runtime = {
          version = 'LuaJIT',
          path = { 'lua/?.lua', 'lua/?/init.lua' },
        },
        workspace = {
          checkThirdParty = false,
          -- NOTE: this is a lot slower and will cause issues when working on your own configuration.
          --  See https://github.com/neovim/nvim-lspconfig/issues/3189
          library = vim.tbl_extend('force', vim.api.nvim_get_runtime_file('', true), {
            '${3rd}/luv/library',
            '${3rd}/busted/library',
          }),
        },
      })
    end,
    ---@type lspconfig.settings.lua_ls
    settings = {
      Lua = {
        format = { enable = false }, -- Disable formatting (formatting is done by stylua)
      },
    },
  },
  -- biome = { filetypes = { 'typescript', 'json', 'maxpat', 'json' }, init_options = { provideFormatter = true } },
  -- sqls = {},
  -- gopls = {},
  -- basedpyright = {}, -- pyright fork with inlay hints
  pyright = {},
  -- yamlls = {},
  jsonls = {
    filetypes = { 'maxpat', 'json' },
    init_options = { provideFormatter = true },
  },
  --   capabilities = M.jsonls_capabilities,
  -- },
  ruff = {},

  -- html = { filetypes = { 'html', 'twig', 'hbs' } },

  omnisharp = {
    -- cmd = { 'dotnet', '~/bin/omnisharp/Microsoft.CodeAnalysis.ExternalAccess.OmniSharp.dll' },
    enable_editorconfig_support = true,
    enable_ms_build_load_projects_on_demand = false,
    enable_roslyn_analyzers = true,
    organize_imports_on_format = true,
    enable_import_completion = false,
    sdk_include_prereleases = true,
    analyze_open_documents_only = false,
  },

  zls = {
    -- https://zigtools.org/zls/editors/vim/nvim-lspconfig/
    -- Whether to enable build-on-save diagnostics
    --
    -- Further information about build-on save:
    -- https://zigtools.org/zls/guides/build-on-save/
    enable_build_on_save = true,

    -- Neovim already provides basic syntax highlighting
    semantic_tokens = 'partial',

    -- omit the following line if `zig` is in your PATH
    -- zig_exe_path = vim.fn.exepath 'zig',
    enable_snippets = true,
    enable_autofix = true,
    enable_ast_check_diagnostics = true,
  },
}

return servers
