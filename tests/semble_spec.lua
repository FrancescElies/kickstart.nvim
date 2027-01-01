-- Headless spec for the semble integration. Run from the repo root:
--
--   nvim --headless -u init.lua -l tests/semble_spec.lua
--
-- Exits non-zero on the first failure. Covers the daemon protocol end to end (both
-- through the Lua API and directly), staleness, content modes, multi-root search,
-- related search, the picker, and the quickfix action. The daemon relays to the
-- shared `semble --http` MCP server (config.host/config.port); the spec reuses
-- whatever server is already listening on that port and spawns it if none is up.
local failures = 0
local checks = 0

local function check(name, ok, detail)
  checks = checks + 1
  if ok then
    print(('ok   %s'):format(name))
  else
    failures = failures + 1
    print(('FAIL %s%s'):format(name, detail and (' - ' .. tostring(detail)) or ''))
  end
end

local function wait(fn, ms)
  return vim.wait(ms or 30000, fn, 50)
end

local function fresh_root(name)
  local dir = vim.fs.joinpath(vim.fn.stdpath 'cache', 'semble-spec', name .. '-' .. tostring(vim.uv.hrtime()))
  vim.fn.mkdir(dir, 'p')
  return dir
end

local function write_file(path, lines)
  vim.fn.mkdir(vim.fs.dirname(path), 'p')
  vim.fn.writefile(lines, path)
end

-- a scratch project with two files that are easy to tell apart semantically
local root = fresh_root 'proj'
write_file(vim.fs.joinpath(root, 'invoice.lua'), {
  '-- invoice endpoint',
  'local function create_invoice(customer, amount)',
  '  return { customer = customer, amount = amount }',
  'end',
  'return create_invoice',
})
write_file(vim.fs.joinpath(root, 'README.md'), {
  '# billing service',
  '',
  'The deployment guide covers the invoice endpoint and the billing deployment steps.',
})

local semble = require 'custom.semble'
check('module loads', type(semble) == 'table')
semble.setup {}

-- ---------------------------------------------------------------- daemon search
local t0 = vim.uv.hrtime()
local cold = { done = false, err = nil, results = {} }
semble.search('create an invoice for a customer', { root = root, top_k = 5 }, function(err, results)
  cold.err, cold.results, cold.done = err, results or {}, true
end)
check('cold search completes', wait(function() return cold.done end, 120000), 'timeout')
check('cold search returned results', #cold.results > 0, cold.err)
check('cold search hit the right file', cold.results[1] and cold.results[1].rel_path == 'invoice.lua', cold.results[1] and cold.results[1].rel_path)
check('results carry an absolute path', cold.results[1] and vim.fn.filereadable(cold.results[1].abs_path) == 1)
local cold_ms = (vim.uv.hrtime() - t0) / 1e6

local warm = { done = false, results = {} }
t0 = vim.uv.hrtime()
semble.search('create an invoice for a customer', { root = root, top_k = 5 }, function(err, results)
  warm.err, warm.results, warm.done = err, results or {}, true
end)
check('warm search completes', wait(function() return warm.done end), 'timeout')
local warm_ms = (vim.uv.hrtime() - t0) / 1e6
check('warm search is fast', warm_ms < 400, ('%.1f ms (cold %.1f ms)'):format(warm_ms, cold_ms))

-- ------------------------------------------------------------- external staleness
-- the shared server revalidates its own indexes against mtimes, but only after a
-- cooldown (>= 3x the last build's duration), so poll until the edit is visible.
write_file(vim.fs.joinpath(root, 'refund.lua'), {
  '-- refund endpoint: reverse a charge for a customer',
  'return function refund(charge) return charge end',
})
local stale_hit, stale_err = false, nil
local deadline = vim.uv.hrtime() + 90e9
while not stale_hit and vim.uv.hrtime() < deadline do
  local q = { done = false, err = nil, results = {} }
  semble.search('refund endpoint reversing a charge', { root = root, top_k = 3 }, function(err, results)
    q.err, q.results, q.done = err, results or {}, true
  end)
  if not wait(function() return q.done end, 60000) then
    break
  end
  stale_err = q.err
  stale_hit = q.results[1] and q.results[1].rel_path == 'refund.lua'
  if not stale_hit then
    vim.wait(1000, function() return false end, 50) -- cooldown has not elapsed yet
  end
end
check(
  'external file is picked up without <C-r>',
  stale_hit,
  stale_err or 'not visible within the server cooldown'
)

-- ------------------------------------------------------------------ content modes
local docs = { done = false, results = {} }
semble.search('billing deployment guide', { root = root, content = 'docs', top_k = 3 }, function(err, results)
  docs.err, docs.results, docs.done = err, results or {}, true
end)
check('docs search completes', wait(function() return docs.done end), 'timeout')
check('docs search only sees docs', docs.results[1] and docs.results[1].rel_path == 'README.md', docs.results[1] and docs.results[1].rel_path)

-- ------------------------------------------------------------------- multi-root
local other = fresh_root 'other'
write_file(vim.fs.joinpath(other, 'ledger.lua'), { '-- ledger entries for the invoice endpoint', 'return {}' })
local multi = { done = false, results = {} }
semble.search('invoice endpoint', { roots = { root, other }, top_k = 5 }, function(err, results)
  multi.err, multi.results, multi.done = err, results or {}, true
end)
check('multi-root search completes', wait(function() return multi.done end), 'timeout')
local roots_seen = {}
for _, result in ipairs(multi.results) do
  roots_seen[result.root] = true
  check('multi-root result path exists: ' .. result.file_path, vim.fn.filereadable(result.abs_path) == 1, result.abs_path)
end
check('multi-root search covers both repos', roots_seen[root] and roots_seen[other], vim.inspect(vim.tbl_keys(roots_seen)))

-- ---------------------------------------------------------------------- related
local related = { done = false, results = {} }
semble.related({ root = root, file = vim.fs.joinpath(root, 'invoice.lua'), line = 2, top_k = 3 }, function(err, results)
  related.err, related.results, related.done = err, results or {}, true
end)
check('related search completes', wait(function() return related.done end), 'timeout')
-- find_related seeds from the server index only; an empty result is acceptable for a
-- tiny repo, but nothing may come back pointing at the seed itself.
check(
  'related search excludes the seed',
  not related.err and (not related.results[1] or related.results[1].rel_path ~= 'invoice.lua'),
  related.err or (related.results[1] and related.results[1].rel_path)
)

-- ---------------------------------------------------------------- picker + keys
semble.picker { roots = { root } }
local pb
for _, buf in ipairs(vim.api.nvim_list_bufs()) do
  if vim.bo[buf].filetype == 'TelescopePrompt' then
    pb = buf
  end
end
check('picker opened', pb ~= nil)
if pb then
  local picker = require('telescope.actions.state').get_current_picker(pb)
  picker:set_prompt 'create invoice'
  check('picker query returns results', wait(function() return #(picker.finder.results or {}) > 0 end))
  -- gather the buffer-local maps while the prompt buffer is current
  local maps = {}
  vim.api.nvim_buf_call(pb, function()
    for _, key in ipairs { '<C-o>', '<C-q>', '<C-r>', '<M-h>', '<C-b>', '<C-d>', '<C-y>', '<C-s>', '<C-v>', '<C-t>' } do
      maps[key] = vim.fn.maparg(key, 'i', false, true)
      check('mapping ' .. key .. ' exists', maps[key] and maps[key].callback ~= nil)
    end
  end)
  -- content cycle: <C-b> moves code -> docs and re-queries the same text
  if maps['<C-b>'] then
    local ok_cycle, cycle_err = pcall(function()
      maps['<C-b>'].callback()
    end)
    check('content cycle runs', ok_cycle, cycle_err)
    wait(function()
      return picker.prompt_title and picker.prompt_title:find '%[docs%]' ~= nil
    end, 2000)
    check('content cycle switches to docs', picker.prompt_title and picker.prompt_title:find '%[docs%]' ~= nil, picker.prompt_title)
  end
  local ok = pcall(vim.api.nvim_buf_call, pb, function()
    maps['<C-o>'].callback()
  end)
  wait(function()
    return #vim.fn.getqflist() > 0
  end, 2000)
  check('quickfix filled', ok and #vim.fn.getqflist() > 0, ('%d items'):format(#vim.fn.getqflist()))
  pcall(function()
    require('telescope.actions').close(pb)
  end)
  vim.wait(300, function() return false end, 50)
end

-- ----------------------------------------------------------------- resume + cmds
semble.resume()
local resumed
for _, buf in ipairs(vim.api.nvim_list_bufs()) do
  if vim.bo[buf].filetype == 'TelescopePrompt' then
    resumed = buf
  end
end
check(':SembleResume reopens a picker', resumed ~= nil)
if resumed then
  local picker = require('telescope.actions.state').get_current_picker(resumed)
  check('resume restores the query', picker:_get_prompt() == 'create invoice', picker:_get_prompt())
  require('telescope.actions').close(resumed)
  vim.wait(300, function() return false end, 50)
end

check('SembleSavings command exists', vim.fn.exists ':SembleSavings' == 2)
check('SembleResume command exists', vim.fn.exists ':SembleResume' == 2)
check('SembleSearch command exists', vim.fn.exists ':SembleSearch' == 2)

if vim.fn.executable 'semble' == 1 then
  vim.cmd 'SembleSavings'
  local savings_buf
  wait(function()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(buf):find 'semble://savings' then
        savings_buf = buf
      end
    end
    return savings_buf ~= nil
  end, 15000)
  check('SembleSavings shows a report', savings_buf ~= nil, 'no semble://savings buffer')
  if savings_buf then
    vim.cmd 'bwipeout!'
  end
end

-- ------------------------------------------------------------ nvim help corpus
local mirror = semble.sync_help_docs()
check('help mirror has files', mirror.total > 100, ('%d files from %d sources'):format(mirror.total, mirror.sources))
check('help mirror includes nvim runtime docs', vim.fn.isdirectory(vim.fs.joinpath(mirror.root, 'vimdoc')) == 1)
check(
  'help mirror force-includes .txt',
  table.concat(vim.fn.readfile(vim.fs.joinpath(mirror.root, '.sembleignore')), '\n'):find('!%*%.txt') ~= nil
)

local help = { done = false, results = {} }
semble.search('how do I fold lines of code', { roots = { mirror.root }, content = 'docs', top_k = 3 }, function(err, results)
  help.err, help.results, help.done = err, results or {}, true
end)
check('help search completes', wait(function() return help.done end, 120000), 'timeout')
check('help search finds vimdoc', help.results[1] and help.results[1].file_path:match '^vimdoc/' ~= nil, help.results[1] and help.results[1].file_path)
check(
  'help search finds the fold topic',
  help.results[1] and help.results[1].file_path:find 'fold%.txt' ~= nil,
  help.results[1] and help.results[1].file_path
)

local tag = help.results[1] and semble.extract_tag(help.results[1].content, help.results[1].rel_path)
check('tag extracted from a help chunk', tag ~= nil and tag:match '%a' ~= nil, tostring(tag))
check('extract_tag falls back to the file name', semble.extract_tag('no tags here', 'fold.txt') == 'fold')

if tag then
  local help_ok = pcall(vim.cmd, 'help ' .. tag)
  check(
    '`help <tag>` opens a help buffer',
    help_ok and vim.bo.filetype == 'help',
    help_ok and vim.bo.filetype or 'help lookup failed'
  )
  vim.cmd 'helpclose'
end

check('SembleHelp command exists', vim.fn.exists ':SembleHelp' == 2)
check('SembleHelpSync command exists', vim.fn.exists ':SembleHelpSync' == 2)

-- ------------------------------------------------------------- protocol handling
local parsed = semble.parse_args '--content=docs --roots=/a,/b some words'
check('argument parsing', parsed.content == 'docs' and #parsed.roots == 2 and parsed.prompt == 'some words', vim.inspect(parsed))

semble.stop()
vim.wait(300, function() return false end, 50)
vim.fn.delete(root, 'rf')
vim.fn.delete(other, 'rf')

print(('\n%s: %d checks, %d failed'):format(failures == 0 and 'PASS' or 'FAIL', checks, failures))
if failures > 0 then
  vim.cmd 'cq'
end
