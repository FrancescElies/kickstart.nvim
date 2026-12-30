--- Semble integration: fast semantic code search (https://github.com/MinishLab/semble) behind
--- a telescope picker. A small python daemon keeps the semble index warm so a query costs
--- ~5-10ms instead of the ~2.4s a `semble search` CLI call needs to boot python + the model.
---
---   require('custom.semble').picker()          -- live search (drives <leader>se)
---   require('custom.semble').related_picker()  -- chunks similar to the cursor location (<leader>sE)
---   require('custom.semble').resume()          -- reopen the last live picker
---
--- Falls back to one-shot `semble search` when the daemon cannot be started.
---
--- Pickers: <CR>/<C-s>/<C-v>/<C-t> open, <C-o>/<C-q> to quickfix, <C-y> yank,
--- <C-n> hop to chunks related to the selection, <C-r> reindex, <C-g> cycle content mode
--- (code/docs/config/all), <C-d> docs-only quick toggle.
local M = {}

local uv = vim.uv or vim.loop

---@class SembleResult
---@field file_path string repo-relative, prefixed with the repo label for multi-repo searches
---@field abs_path string
---@field root string repo root the chunk came from
---@field rel_path string path relative to `root`
---@field start_line integer
---@field end_line integer
---@field score number
---@field content string
---@field language string?

local config = {
  top_k = 30,
  content = 'code', -- 'code' | 'docs' | 'config' | 'all'
  contents = { 'code', 'docs', 'config', 'all' }, -- <C-g> cycle order
  roots = nil, -- extra search roots; nil means "just the current project"
  debounce = 80,
  timeout = 60000, -- per request; a cold index build on a big repo can take a while
  prompt_prefix = 'Semble ',
  proto = 2, -- daemon protocol this client speaks
  icons = true,
  progress_notify = true, -- one notice per root while its first index builds
}

local state = {
  generation = 0,
  script = nil,
  candidates = nil, -- list of argv prefixes able to run the daemon, best first
  candidate = 1,
  proc = nil,
  stdin = nil,
  stdout = nil,
  stderr = nil,
  root = nil,
  content = nil,
  ready = false,
  proto = nil, -- protocol reported by the running daemon
  broken = nil, -- error string once every candidate failed
  pending = {},
  queue = {},
  next_id = 0,
  rest = '', -- partial stdout line
  stderr_buf = {},
  dirty = {}, -- root|content -> index needs refresh before the next query
  cli_busy = false, -- one-shot CLI fallback in flight (no daemon available)
  cli_next = nil, -- newest query to run once it returns
  on_ready = {},
  indexing = {}, -- root -> "indexing" notification is up
  preview_query = nil, -- query to highlight in the preview
  last = nil, -- { query, content, roots } for resume()
}

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = 'semble' })
end

---@param path string
---@param limit integer
---@return string?
local function read_head(path, limit)
  local fd = uv.fs_open(path, 'r', 438)
  if not fd then
    return nil
  end
  local data = uv.fs_read(fd, limit, 0)
  uv.fs_close(fd)
  return data
end

--- Python interpreters that have `semble` importable, best guess first.
---@return string[][]
local function python_candidates()
  local out = {}
  local seen = {}

  ---@param argv string[]?
  local function add(argv)
    if not argv or not argv[1] or vim.fn.executable(argv[1]) ~= 1 then
      return
    end
    local key = table.concat(argv, ' ')
    if seen[key] then
      return
    end
    seen[key] = true
    table.insert(out, argv)
  end

  -- 1. the interpreter the `semble` shim is pinned to (uv tool install)
  local shim = vim.fn.exepath 'semble'
  if shim ~= '' then
    local head = read_head(shim, 512) or ''
    local shebang = head:match '^#!([^\n]+)'
    if shebang then
      add(vim.split(shebang, '%s+', { trimempty = true }))
    end
  end

  -- 2. the uv tool venv for semble, on the usual platforms
  for _, dir in ipairs { '~/.local/share/uv/tools/semble/bin/python', '~/Library/Application Support/uv/tools/semble/bin/python' } do
    add { (vim.fn.expand(dir)) }
  end

  -- 3. let uv resolve it (slower to start, but always correct)
  if vim.fn.executable 'uv' == 1 then
    add { 'uv', 'run', '--quiet', '--with', 'semble[mcp]', 'python' }
  end

  return out
end

---@return string?
local function script_path()
  if state.script then
    return state.script
  end
  local source = debug.getinfo(1, 'S').source:sub(2)
  local dir = vim.fs.dirname(source)
  if not dir or dir == '' then
    return nil
  end
  state.script = vim.fs.joinpath(dir, 'daemon.py')
  return state.script
end

local function key_of(root, content)
  return root .. '\0' .. (content or config.content)
end

---Resolve one in-flight request: stop its timeout and hand the reply to its callback.
local function deliver(id, err, msg)
  local entry = state.pending[id]
  if not entry then
    return
  end
  state.pending[id] = nil
  if entry.timer and not entry.timer:is_closing() then
    entry.timer:stop()
    entry.timer:close()
  end
  if entry.cb then
    pcall(entry.cb, err, msg)
  end
end

---Send one request to the daemon; the callback runs when the matching reply arrives.
---Every request is timed out, so a wedged daemon surfaces as an error instead of
---leaving the picker silently stuck. Requests carry the protocol version so a stale
---daemon (after a semble/config upgrade) fails loudly rather than misparsing replies.
---@param request table
---@param cb fun(err: string?, response: table?)
local function rpc(request, cb)
  request.id = state.next_id + 1
  request.proto = config.proto
  state.next_id = request.id

  if not state.ready then
    table.insert(state.queue, { request = request, cb = cb })
    return
  end

  local timer = uv.new_timer()
  state.pending[request.id] = { cb = cb, timer = timer }
  timer:start(config.timeout, 0, vim.schedule_wrap(function()
    deliver(request.id, ('semble timed out after %d ms'):format(config.timeout))
  end))

  local ok, err = pcall(function()
    state.stdin:write(vim.json.encode(request) .. '\n')
  end)
  if not ok then
    deliver(request.id, 'semble daemon write failed: ' .. tostring(err))
  end
end

local function flush_queue()
  local queued = state.queue
  state.queue = {}
  for _, item in ipairs(queued) do
    rpc(item.request, item.cb)
  end
end

local function fail_all(err)
  local ids = vim.tbl_keys(state.pending)
  state.queue = {}
  for _, id in ipairs(ids) do
    deliver(id, err)
  end
end

local function check_proto(msg)
  if msg.proto == nil or msg.proto == config.proto then
    return true
  end
  if state.proto ~= msg.proto then
    state.proto = msg.proto
    notify(
      ('semble daemon speaks protocol %s, this config speaks %s; run :SembleRestart'):format(msg.proto, config.proto),
      vim.log.levels.ERROR
    )
  end
  return false
end

local function handle_line(line)
  if line == '' then
    return
  end
  local ok, msg = pcall(vim.json.decode, line)
  if not ok or type(msg) ~= 'table' then
    return
  end

  if msg.started then
    check_proto(msg)
    return
  end

  if msg.ready ~= nil then
    if not check_proto(msg) then
      return
    end
    if msg.ready then
      state.ready = true
      if state.indexing[msg.root or ''] then
        state.indexing[msg.root or ''] = nil
      end
      vim.schedule(function()
        local hooks = state.on_ready
        state.on_ready = {}
        for _, fn in ipairs(hooks) do
          pcall(fn)
        end
        flush_queue()
      end)
    elseif msg.error then
      notify(('semble could not index %s: %s'):format(msg.root, msg.error), vim.log.levels.ERROR)
    end
    return
  end

  if msg.ok then
    deliver(msg.id, nil, msg)
  else
    deliver(msg.id, msg.error or 'semble error')
  end
end

local function on_stdout(data)
  if not data then
    return
  end
  local chunk = state.rest .. data
  while true do
    local nl = chunk:find('\n', 1, true)
    if not nl then
      break
    end
    handle_line(chunk:sub(1, nl - 1))
    chunk = chunk:sub(nl + 1)
  end
  state.rest = chunk
end

local function stop()
  state.generation = state.generation + 1
  state.ready = false
  state.proto = nil
  state.queue = {}
  state.rest = ''
  state.stderr_buf = {}
  state.indexing = {}
  if state.proc then
    pcall(function()
      state.proc:kill(15)
    end)
    state.proc = nil
  end
  for _, pipe in ipairs { state.stdin, state.stdout, state.stderr } do
    if pipe then
      pcall(function()
        pipe:close()
      end)
    end
  end
  state.stdin, state.stdout, state.stderr = nil, nil, nil
end

local function spawn(root, content)
  if state.broken then
    return false, state.broken
  end
  if state.proc then
    return true
  end

  local script = script_path()
  if not script or vim.fn.filereadable(script) == 0 then
    state.broken = 'cannot find lua/custom/semble/daemon.py'
    return false, state.broken
  end

  state.candidates = state.candidates or python_candidates()
  local argv = state.candidates[state.candidate]
  if not argv then
    state.broken = 'no python with `semble` installed (try `uv tool install semble`)'
    return false, state.broken
  end

  local exe, args = argv[1], vim.list_slice(argv, 2)
  vim.list_extend(args, { script, root, content })

  if config.progress_notify and not state.indexing[root] then
    state.indexing[root] = true
    notify(('indexing %s…'):format(root))
  end

  local stdin, stdout, stderr = uv.new_pipe(false), uv.new_pipe(false), uv.new_pipe(false)
  local generation = state.generation
  local handle = uv.spawn(exe, { args = args, stdio = { stdin, stdout, stderr } }, function(code)
    vim.schedule(function()
      -- ignore exits of daemons that were already replaced or stopped on purpose
      if generation ~= state.generation then
        return
      end
      local tail = table.concat(state.stderr_buf, '\n')
      local err = ('semble daemon exited (%s)'):format(code)
      stop()
      if tail ~= '' then
        err = err .. ': ' .. tail:sub(-400)
      end
      fail_all(err)
      -- try the next interpreter once, then give up for this session
      if state.candidate < #(state.candidates or {}) then
        state.candidate = state.candidate + 1
        state.dirty[key_of(root, content)] = true
        M.ensure(root, content)
      else
        state.broken = err
        notify(err, vim.log.levels.ERROR)
      end
    end)
  end)

  if not handle then
    pcall(function()
      stdin:close()
      stdout:close()
      stderr:close()
    end)
    state.candidate = state.candidate + 1
    return spawn(root, content)
  end

  state.proc = handle
  state.stdin, state.stdout, state.stderr = stdin, stdout, stderr
  state.root, state.content = root, content
  state.ready = false

  stdout:read_start(function(err, data)
    if err then
      return
    end
    on_stdout(data)
  end)
  stderr:read_start(function(_, data)
    if data and data ~= '' then
      table.insert(state.stderr_buf, data)
      if #state.stderr_buf > 40 then
        table.remove(state.stderr_buf, 1)
      end
    end
  end)

  return true
end

---Make sure a daemon is up for this root; queues work until the index is ready.
---@param root string
---@param content string?
---@param cb fun()?
function M.ensure(root, content, cb)
  content = content or config.content
  if cb then
    table.insert(state.on_ready, cb)
  end
  if state.proc and state.root == root and state.content == content then
    if state.ready then
      local hooks = state.on_ready
      state.on_ready = {}
      for _, fn in ipairs(hooks) do
        pcall(fn)
      end
      flush_queue()
    end
    return true
  end

  if state.proc then
    -- one daemon serves every root (indexes are cached per root inside it); switching
    -- roots just points new queries at the new one.
    state.root, state.content = root, content
  end
  local ok, err = spawn(root, content)
  if not ok then
    notify(err or 'semble unavailable', vim.log.levels.WARN)
    local hooks = state.on_ready
    state.on_ready = {}
    for _, fn in ipairs(hooks) do
      pcall(fn)
    end
    return false
  end
  return true
end

---@param buf integer?
---@return string
function M.root(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(buf)
  local root = name ~= '' and vim.fs.root(name, { '.git', 'pyproject.toml', 'package.json' }) or nil
  return root or vim.fn.getcwd()
end

---Search one or more roots for `query`. Runs `refresh` first when the index is known
---to be stale.
---@param query string
---@param opts { root?: string, roots?: string[], content?: string, top_k?: integer, refresh?: boolean }
---@param cb fun(err: string?, results: SembleResult[])
function M.search(query, opts, cb)
  opts = opts or {}
  local roots = opts.roots
  if not roots or #roots == 0 then
    roots = { opts.root or M.root() }
  end
  local content = opts.content or config.content
  local primary = roots[1]
  local k = key_of(primary, content)
  local top_k = opts.top_k or config.top_k

  local function run()
    rpc({
      op = 'search',
      root = primary,
      roots = #roots > 1 and roots or nil,
      query = query,
      content = content,
      top_k = top_k,
    }, function(err, msg)
      cb(err, (msg and msg.results) or {})
    end)
  end

  if not M.ensure(primary, content) then
    return M.cli_search(query, { root = primary, roots = roots, content = content, top_k = top_k }, cb)
  end

  if state.dirty[k] or opts.refresh then
    state.dirty[k] = nil
    rpc({ op = 'refresh', root = primary, roots = #roots > 1 and roots or nil, content = content }, function(err)
      if err then
        return cb(err)
      end
      run()
    end)
  else
    run()
  end
end

---Chunks similar to the chunk under the cursor.
---@param opts { root?: string, file?: string, line?: integer, top_k?: integer, content?: string }
---@param cb fun(err: string?, results: SembleResult[])
function M.related(opts, cb)
  opts = opts or {}
  local root = opts.root or M.root()
  local file = opts.file or vim.api.nvim_buf_get_name(0)
  local line = opts.line or vim.api.nvim_win_get_cursor(0)[1]
  local content = opts.content or config.content

  if not M.ensure(root, content) then
    notify('semble daemon unavailable, related search needs it', vim.log.levels.WARN)
    return cb('semble unavailable', {})
  end
  rpc({ op = 'related', root = root, file = file, line = line, content = content, top_k = opts.top_k or config.top_k }, function(err, msg)
    cb(err, (msg and msg.results) or {})
  end)
end

---Last-resort search through the CLI (works without a daemon, ~2.4s per call).
---Only one CLI call runs at a time: in the live picker each keystroke would otherwise
---pile up 2.4s processes, so the newest query replaces any queued one.
---@param query string
---@param opts { root?: string, roots?: string[], content?: string, top_k?: integer }
---@param cb fun(err: string?, results: SembleResult[])
function M.cli_search(query, opts, cb)
  opts = opts or {}
  if vim.fn.executable 'semble' == 0 then
    return cb 'semble not installed'
  end
  if state.cli_busy then
    state.cli_next = { query = query, opts = opts, cb = cb }
    return
  end
  state.cli_busy = true

  local function done(err, results)
    state.cli_busy = false
    cb(err, results)
    local next_query = state.cli_next
    state.cli_next = nil
    if next_query then
      M.cli_search(next_query.query, next_query.opts, next_query.cb)
    end
  end

  local roots = opts.roots or { opts.root or M.root() }
  local cmd = { 'semble', 'search', query }
  vim.list_extend(cmd, roots)
  vim.list_extend(cmd, { '--top-k', tostring(opts.top_k or config.top_k) })
  if (opts.content or config.content) ~= 'code' then
    vim.list_extend(cmd, { '--content', opts.content or config.content })
  end

  vim.system(cmd, { text = true }, function(res)
    vim.schedule(function()
      if res.code ~= 0 then
        return done(('semble exited %s: %s'):format(res.code, (res.stderr or ''):gsub('%s+$', '')))
      end
      local ok, decoded = pcall(vim.json.decode, res.stdout or '')
      if not ok then
        return done 'could not parse semble output'
      end
      local results = decoded.results or {}
      -- the CLI does not report absolute paths; single-root searches can resolve them
      for _, result in ipairs(results) do
        local repo = (decoded.repos and decoded.repos[vim.split(result.file_path, '/')[1]]) or roots[1]
        result.root = repo
        result.rel_path = result.rel_path or result.file_path
        result.abs_path = vim.fs.joinpath(repo, result.rel_path)
      end
      done(nil, results)
    end)
  end)
end

---Mark every content mode of `root` stale so the next query reindexes it.
---Marking all modes (not just `config.content`) keeps the flag aligned with the
---content a picker may have asked for.
---@param root string
function M.mark_root_dirty(root)
  for _, content in ipairs(config.contents) do
    state.dirty[key_of(root, content)] = true
  end
end

---@param buf integer?
function M.mark_dirty(buf)
  M.mark_root_dirty(M.root(buf))
end

function M.restart()
  local root, content = state.root, state.content
  state.broken = nil
  state.candidate = 1
  state.candidates = python_candidates()
  stop()
  fail_all 'semble restarted'
  if root then
    M.ensure(root, content)
  end
  notify('semble daemon restarted')
end

function M.stop()
  stop()
end

---Show text in a scratch buffer (used for `semble savings` and friends).
---@param title string
---@param text string
function M.show_output(title, text)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, '\n', { plain = true }))
  vim.bo[buf].bufhidden = 'wipe'
  vim.cmd.vsplit()
  vim.api.nvim_win_set_buf(0, buf)
  vim.api.nvim_buf_set_name(buf, title)
  vim.bo[buf].modified = false
end

---`semble savings`: token-savings report, straight from the CLI (no daemon needed).
function M.savings()
  if vim.fn.executable 'semble' == 0 then
    return notify('semble is not installed: `uv tool install semble`', vim.log.levels.WARN)
  end
  vim.system({ 'semble', 'savings' }, { text = true }, function(res)
    vim.schedule(function()
      local text = res.stdout or ''
      if res.code ~= 0 then
        text = text .. (res.stderr or '')
      end
      if vim.trim(text) == '' then
        text = 'no semble usage recorded yet'
      end
      M.show_output('semble://savings', text)
    end)
  end)
end

local function filetype_for(result)
  return vim.filetype.match { filename = result.rel_path or result.file_path } or ''
end

---@param result SembleResult
---@return string
local function result_path(result)
  return result.abs_path or vim.fs.joinpath(result.root or M.root(), result.rel_path or result.file_path)
end

---Telescope entry for a semble result.
---@param opts { root?: string }
local function entry_maker(opts)
  local devicons = config.icons and select(2, pcall(require, 'nvim-web-devicons')) or nil
  return function(result)
    local name = result.rel_path or result.file_path
    local location = ('%s:%d-%d'):format(result.file_path, result.start_line, result.end_line)
    local icon = ''
    if devicons then
      local ok, glyph = pcall(devicons.get_icon, vim.fs.basename(name))
      if ok and glyph then
        icon = glyph .. ' '
      end
    end
    return {
      value = result,
      display_name = location,
      display = function(entry)
        return ('%s%-64s %6.3f'):format(icon, entry.display_name, entry.value.score)
      end,
      ordinal = location,
      path = result_path(result),
      filename = name,
      lnum = result.start_line,
      score = result.score,
    }
  end
end

---Render the chunk itself: it is exactly the matched region, so no file read is needed.
---Blank lines are prepended and folded so the window's line-number column shows the
---real file line numbers, and query words are highlighted in place.
local preview_ns = vim.api.nvim_create_namespace 'semble-preview'
local function define_preview(self, entry)
  local buf = self.state.bufnr
  local value = entry.value or {}
  local lines = vim.split(value.content or '', '\n', { plain = true })
  local start = value.start_line or 1

  vim.bo[buf].modifiable = true
  if start > 1 and start < 10000 then
    local padded = {}
    for i = 1, start - 1 do
      padded[i] = ''
    end
    vim.list_extend(padded, lines)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, padded)
  else
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    start = 1
  end
  vim.bo[buf].filetype = filetype_for(value)
  vim.api.nvim_buf_clear_namespace(buf, preview_ns, 0, -1)

  local win = self.state.winid
  if win and vim.api.nvim_win_is_valid(win) then
    vim.wo[win].number = true
    vim.wo[win].relativenumber = false
    vim.wo[win].foldenable = false
  end
  if start > 1 and vim.api.nvim_buf_line_count(buf) >= start then
    vim.api.nvim_buf_call(buf, function()
      vim.wo.foldmethod = 'manual'
      vim.wo.foldenable = true
      vim.cmd(('silent! 1,%dfold'):format(start - 1))
      vim.cmd 'silent! normal! zM'
    end)
  end

  local query = state.preview_query
  local words = {}
  if query and query ~= '' then
    for _, word in ipairs(vim.split(query, '%s+', { trimempty = true })) do
      if #word > 2 then
        words[#words + 1] = word
      end
    end
  end
  for i, line in ipairs(lines) do
    local rownr = start + i - 2
    for _, word in ipairs(words) do
      local from = 1
      while true do
        local s, e = line:find(vim.pesc(word), from, true)
        if not s then
          break
        end
        vim.api.nvim_buf_add_highlight(buf, preview_ns, 'Search', rownr, s - 1, e)
        from = e + 1
      end
    end
  end
  vim.bo[buf].modifiable = false
end

local function previewer()
  return require('telescope.previewers').new_buffer_previewer {
    title = 'Semble',
    dyn_title = function(_, entry)
      return ('%s [%.3f]'):format(entry.display_name, entry.value.score)
    end,
    define_preview = define_preview,
  }
end

---@param entry table
---@param mode 'edit'|'split'|'vsplit'|'tab'
local function open(entry, mode)
  local cmd = ({ edit = 'edit', split = 'split', vsplit = 'vsplit', tab = 'tabedit' })[mode] or 'edit'
  vim.cmd(cmd .. ' ' .. vim.fn.fnameescape(result_path(entry.value)))
  local lnum = math.min(entry.value.start_line or 1, vim.api.nvim_buf_line_count(0))
  vim.api.nvim_win_set_cursor(0, { lnum, 0 })
  vim.cmd 'normal! zz'
end

---@param prompt_bufnr integer
---@param opts { root?: string, content?: string }
local function attach_actions(prompt_bufnr, opts)
  opts = opts or {}
  local actions = require 'telescope.actions'
  local action_state = require 'telescope.actions.state'
  ---@type fun(entry: table, mode: string)
  local open_entry = opts.open or open

  local function selected(mode)
    return function()
      local entry = action_state.get_selected_entry()
      if entry then
        actions.close(prompt_bufnr)
        open_entry(entry, mode)
      end
    end
  end

  local function qflist()
    local picker = action_state.get_current_picker(prompt_bufnr)
    -- get_selection() is a single entry; the multi-select API returns the list
    local entries = picker:get_multi_selection()
    if not entries or #entries == 0 then
      local current = picker:get_selection()
      entries = current and { current } or {}
    end
    local items = {}
    for _, entry in ipairs(entries) do
      if entry.value then
        table.insert(items, { filename = result_path(entry.value), lnum = entry.value.start_line, text = entry.display_name })
      end
    end
    if #items == 0 then
      return
    end
    actions.close(prompt_bufnr)
    vim.fn.setqflist(items)
    vim.cmd 'copen'
  end

  local function yank()
    local entry = action_state.get_selected_entry()
    if entry then
      local text = ('%s:%d'):format(result_path(entry.value), entry.value.start_line)
      vim.fn.setreg('+', text)
      notify('yanked ' .. text)
    end
  end

  -- semantic hop: chunks related to the selected result, keeping the same content mode
  local function hop()
    local entry = action_state.get_selected_entry()
    if not entry then
      return
    end
    actions.close(prompt_bufnr)
    M.related_picker {
      root = entry.value.root or opts.root,
      file = result_path(entry.value),
      line = entry.value.start_line,
      content = opts.content,
    }
  end

  return {
    ['<CR>'] = selected 'edit',
    ['<C-s>'] = selected 'split',
    ['<C-v>'] = selected 'vsplit',
    ['<C-t>'] = selected 'tab',
    ['<C-q>'] = qflist,
    ['<C-o>'] = qflist,
    ['<C-y>'] = yank,
    ['<C-n>'] = hop,
  }
end

---@param opts { root?: string, content?: string, prompt_title?: string, query?: string }
local function setup_picker(opts)
  return {
    prompt_title = opts.prompt_title or 'Semble (semantic code search)',
    prompt_prefix = config.prompt_prefix,
    results_title = 'Semble',
    sorter = require('telescope.sorters').empty(),
    previewer = previewer(),
    finder = require('telescope.finders').new_table { results = {}, entry_maker = entry_maker(opts) },
    attach_mappings = function(prompt_bufnr)
      local maps = attach_actions(prompt_bufnr, opts)
      require('telescope.actions').select_default:replace(function()
        maps['<CR>']()
      end)
      for lhs, rhs in pairs(maps) do
        vim.keymap.set('i', lhs, rhs, { buffer = prompt_bufnr })
      end
      return true
    end,
  }
end

---Title for a picker: repo name (or "N repos") plus the content mode.
---@param roots string[]
---@param content string
---@return string
local function picker_label(roots, content)
  local where = #roots == 1 and vim.fs.basename(roots[1]) or ('%d repos'):format(#roots)
  return ('Semble %s [%s]'):format(where, content)
end

---Live picker: every keystroke in the prompt re-queries the warm daemon.
---@param opts { root?: string, roots?: string[], content?: string, prompt?: string }
function M.picker(opts)
  opts = opts or {}
  local ok, pickers = pcall(require, 'telescope.pickers')
  if not ok then
    return notify('telescope not available', vim.log.levels.ERROR)
  end
  local finders = require 'telescope.finders'
  local action_state = require 'telescope.actions.state'

  local roots = opts.roots or config.roots
  if not roots or #roots == 0 then
    roots = { opts.root or M.root() }
  end
  for i, root in ipairs(roots) do
    roots[i] = (vim.fn.fnamemodify(root, ':p')):gsub('/$', '')
  end

  local content = opts.content or config.content
  local root = roots[1]
  local spec = setup_picker {
    root = root,
    content = content,
    prompt_title = opts.prompt_title or picker_label(roots, content),
    open = opts.open,
  }
  local picker = pickers.new({}, spec)

  local timer = uv.new_timer()
  local closed = false
  local seq = 0 -- query sequence; a slow reply must not overwrite newer results

  local function render(results)
    if closed then
      return
    end
    pcall(function()
      picker:refresh(finders.new_table { results = results, entry_maker = entry_maker { root = root } }, { reset_prompt = false })
    end)
  end

  local function query(text)
    text = vim.trim(text or '')
    seq = seq + 1
    local mine = seq
    state.preview_query = text
    if text == '' then
      return render {}
    end
    if not opts.is_help then
      state.last = { query = text, content = content, roots = roots }
    end
    M.search(text, { roots = roots, content = content }, function(err, results)
      if mine ~= seq or closed then
        return
      end
      if err then
        notify('semble: ' .. err, vim.log.levels.ERROR)
        return
      end
      vim.schedule(function()
        render(results)
      end)
    end)
  end

  local function current_prompt()
    -- drop telescope's prompt prefix, otherwise it becomes part of the query
    local got, text = pcall(function()
      return picker:_get_prompt()
    end)
    if got and type(text) == 'string' then
      return text
    end
    local bufnr = picker.prompt_bufnr
    if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
      return ''
    end
    local line = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)[1] or ''
    return (line:gsub('^' .. vim.pesc(picker.prompt_prefix or ''), ''))
  end

  local function schedule()
    timer:stop()
    timer:start(config.debounce, 0, vim.schedule_wrap(function()
      query(current_prompt())
    end))
  end

  local function set_content(next_content)
    content = next_content
    state.last.content = content
    pcall(function()
      picker:change_prompt_prefix(('%s[%s] '):format(config.prompt_prefix, content))
    end)
    local label = picker_label(roots, content)
    picker.prompt_title = label
    pcall(function()
      picker.layout.prompt.border:change_title(label)
    end)
    M.mark_root_dirty(root)
    query(current_prompt())
  end

  local function cycle_content(step)
    local index = 1
    for i, name in ipairs(config.contents) do
      if name == content then
        index = i
      end
    end
    local next_index = ((index - 1 + step) % #config.contents) + 1
    set_content(config.contents[next_index])
  end

  M.ensure(root, content, function()
    if not closed then
      schedule()
    end
  end)

  picker:find()
  local bufnr = picker.prompt_bufnr
  vim.api.nvim_buf_attach(bufnr, false, {
    on_lines = function()
      vim.schedule(schedule)
    end,
    on_detach = function()
      closed = true
      timer:stop()
      if not timer:is_closing() then
        timer:close()
      end
    end,
  })

  -- picker-local keys that need the closure state (content mode, reindex)
  if not opts.is_help then
    vim.keymap.set('i', '<C-g>', function()
      cycle_content(1)
    end, { buffer = bufnr, desc = 'semble: next content mode' })
    vim.keymap.set('i', '<C-d>', function()
      set_content(content == 'docs' and 'code' or 'docs')
    end, { buffer = bufnr, desc = 'semble: toggle docs' })
  end
  vim.keymap.set('i', '<C-r>', function()
    for _, r in ipairs(roots) do
      M.mark_root_dirty(r)
    end
    query(current_prompt())
  end, { buffer = bufnr, desc = 'semble: reindex' })

  if opts.prompt and opts.prompt ~= '' then
    picker:set_prompt(opts.prompt)
    schedule()
  end
end

---Static picker for a result list (used by find-related).
---@param results SembleResult[]
---@param opts { root?: string, content?: string, prompt_title?: string, empty?: string }
local function results_picker(results, opts)
  local pickers = require 'telescope.pickers'
  local finders = require 'telescope.finders'
  if #results == 0 then
    return notify(opts.empty or 'no semble results')
  end
  local spec = setup_picker { root = opts.root, content = opts.content, prompt_title = opts.prompt_title }
  spec.finder = finders.new_table { results = results, entry_maker = entry_maker(opts) }
  pickers.new({}, spec):find()
end

--- Help corpus: semble skips `.txt` ("overly broad"), so nvim help is indexed from a
--- mirror directory this module owns, with a `.sembleignore` that force-includes
--- `.txt`. Files are hardlinked (falling back to copies) to keep mtime-based
--- invalidation working without duplicating megabytes on disk.
---@return string
function M.help_mirror()
  local version = table.concat({ vim.version().major, vim.version().minor, vim.version().patch }, '.')
  return vim.fs.joinpath(vim.fn.stdpath 'cache', 'semble-doc', version)
end

---Directories holding help files: the nvim runtime plus every installed plugin.
---@return { label: string, dir: string }[]
local function doc_sources()
  local sources, seen = {}, {}
  local function add(label, dir)
    if vim.fn.isdirectory(dir) == 0 then
      return
    end
    local clean = (vim.fn.fnamemodify(dir, ':p')):gsub('/$', '')
    if seen[clean] then
      return
    end
    seen[clean] = true
    sources[#sources + 1] = { label = label:gsub('[^%w%-_.]', '_'), dir = clean }
  end

  local runtime = vim.env.VIMRUNTIME
  if runtime and runtime ~= '' then
    add('vimdoc', vim.fs.joinpath(runtime, 'doc'))
  end
  for _, dir in ipairs(vim.fn.glob(vim.fn.stdpath 'data' .. '/site/pack/*/*/*/doc', false, true)) do
    add(vim.fs.basename(vim.fs.dirname(dir)), dir)
  end
  for _, dir in ipairs(vim.fn.glob(vim.fn.stdpath 'config' .. '/pack/*/*/*/doc', false, true)) do
    add(vim.fs.basename(vim.fs.dirname(dir)), dir)
  end
  return sources
end

---Mirror the help corpus into `help_mirror()`, linking only what changed.
---@return { root: string, total: integer, updated: integer, sources: integer }
function M.sync_help_docs()
  local root = M.help_mirror()
  vim.fn.mkdir(root, 'p')
  local ignore = vim.fs.joinpath(root, '.sembleignore')
  if vim.fn.filereadable(ignore) == 0 then
    vim.fn.writefile({ '!*.txt' }, ignore)
  end

  local wanted, total, updated = {}, 0, 0
  local sources = doc_sources()
  for _, source in ipairs(sources) do
    local dest_dir = vim.fs.joinpath(root, source.label)
    vim.fn.mkdir(dest_dir, 'p')
    for _, name in ipairs(vim.fn.readdir(source.dir)) do
      local from = vim.fs.joinpath(source.dir, name)
      if not name:match '^%.' and vim.fn.filereadable(from) == 1 then
        local to = vim.fs.joinpath(dest_dir, name)
        wanted[to] = true
        total = total + 1
        local src_stat, dst_stat = uv.fs_stat(from), uv.fs_stat(to)
        local current = src_stat
          and dst_stat
          and dst_stat.mtime.sec == src_stat.mtime.sec
          and dst_stat.size == src_stat.size
        if not current then
          uv.fs_unlink(to)
          -- hardlinks keep the mtime, so the daemon's staleness check still works
          if not uv.fs_link(from, to) then
            uv.fs_copyfile(from, to)
          end
          updated = updated + 1
        end
      end
    end
  end

  -- prune links whose plugin or help file is gone
  for _, dir in ipairs(vim.fn.glob(root .. '/*', false, true)) do
    if vim.fn.isdirectory(dir) == 1 then
      for _, name in ipairs(vim.fn.readdir(dir)) do
        local path = vim.fs.joinpath(dir, name)
        if not wanted[path] then
          uv.fs_unlink(path)
        end
      end
    end
  end

  state.help_sources = #sources
  return { root = root, total = total, updated = updated, sources = #sources }
end

---Nearest vimdoc tag in a chunk, for `:help <tag>` instead of opening the raw file.
---@param content string
---@param file_path string?
---@return string?
function M.extract_tag(content, file_path)
  for line in (content or ''):gmatch '[^\n]+' do
    local tag = line:match '%*([%w%._%-:#]+)%*'
    if tag and tag:match '%a' then
      return tag
    end
  end
  local base = file_path and vim.fs.basename(file_path):gsub('%.txt$', '') or nil
  if base and base ~= '' then
    return base
  end
end

---Open a help result as `:help <tag>`, so conceal, tag highlighting and `:h` jumps work.
---@param entry table
---@param mode string
local function open_help(entry, mode)
  local tag = M.extract_tag(entry.value.content, entry.value.rel_path or entry.value.file_path)
  if tag then
    local prefix = mode == 'vsplit' and 'vertical ' or ''
    local ok = pcall(vim.cmd, prefix .. 'help ' .. tag)
    if ok then
      -- `:help` lands on the tag's own line, no need to restore the chunk offset
      return
    end
    notify(('no help tag %q, opening the raw file'):format(tag), vim.log.levels.WARN)
  end
  open(entry, mode == 'tab' and 'tab' or 'edit')
end

---Docs-only picker over the nvim runtime and plugin help files.
---@param opts { prompt?: string, sync?: boolean }
function M.help_picker(opts)
  opts = opts or {}
  if opts.sync ~= false then
    M.sync_help_docs()
  end
  local root = M.help_mirror()
  M.picker {
    roots = { root },
    content = 'docs',
    prompt = opts.prompt,
    open = open_help,
    prompt_title = 'Semble help: nvim + plugins [docs]',
    is_help = true,
  }
end

---Chunks similar to a location (the cursor by default); `<C-n>` in the results hops
---again from the selected chunk.
---@param opts { root?: string, file?: string, line?: integer, content?: string, top_k?: integer }
function M.related_picker(opts)
  opts = opts or {}
  local root = opts.root or M.root()
  local file = opts.file or vim.api.nvim_buf_get_name(0)
  local line = opts.line or vim.api.nvim_win_get_cursor(0)[1]
  local content = opts.content or config.content
  local label = ('%s:%d'):format(vim.fs.basename(file), line)

  M.related({ root = root, file = file, line = line, content = content }, function(err, results)
    if err then
      return notify('semble: ' .. err, vim.log.levels.WARN)
    end
    vim.schedule(function()
      results_picker(results, {
        root = root,
        content = content,
        prompt_title = ('Semble related: %s [%s]'):format(label, content),
        empty = ('no chunks related to %s'):format(label),
      })
    end)
  end)
end

---Reopen the last live picker with its query and content mode.
function M.resume()
  local last = state.last
  if not last or last.query == '' then
    return notify('semble: nothing to resume yet')
  end
  M.picker { roots = last.roots, content = last.content, prompt = last.query }
end

---@param args string
---@return { content?: string, roots?: string[], prompt?: string }
function M.parse_args(args)
  local out = {}
  for word in (args or ''):gmatch '%S+' do
    local content = word:match '^%-%-content=(.+)$'
    local roots = word:match '^%-%-roots=(.+)$'
    if content then
      out.content = content
    elseif roots then
      out.roots = vim.split(roots, ',', { trimempty = true })
    else
      out.prompt = vim.trim((out.prompt and (out.prompt .. ' ') or '') .. word)
    end
  end
  if out.prompt == '' then
    out.prompt = nil
  end
  return out
end

function M.setup(opts)
  config = vim.tbl_deep_extend('force', config, opts or {})

  local group = vim.api.nvim_create_augroup('semble', { clear = true })
  vim.api.nvim_create_autocmd('BufWritePost', {
    group = group,
    callback = function(ev)
      local name = vim.api.nvim_buf_get_name(ev.buf)
      if name == '' or name:match '^%w+://' then
        return
      end
      M.mark_root_dirty(M.root(ev.buf))
    end,
  })
  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = group,
    callback = function()
      stop()
    end,
  })

  local contents = table.concat(config.contents, ',')
  vim.api.nvim_create_user_command('SembleRestart', M.restart, { desc = 'Restart the semble index daemon' })
  vim.api.nvim_create_user_command('SembleSearch', function(ctx)
    local parsed = M.parse_args(ctx.args)
    M.picker { prompt = parsed.prompt, content = parsed.content, roots = parsed.roots }
  end, {
    nargs = '*',
    desc = 'Semble semantic code search (--content=' .. contents .. ', --roots=a,b)',
    complete = function(arg_lead)
      local suggestions = {}
      for _, content in ipairs(config.contents) do
        table.insert(suggestions, '--content=' .. content)
      end
      return vim.tbl_filter(function(item)
        return vim.startswith(item, arg_lead)
      end, suggestions)
    end,
  })
  vim.api.nvim_create_user_command('SembleHelp', function(ctx)
    M.help_picker { prompt = ctx.args ~= '' and ctx.args or nil }
  end, { nargs = '*', desc = 'Search nvim + plugin help semantically (semble)' })
  vim.api.nvim_create_user_command('SembleHelpSync', function()
    local result = M.sync_help_docs()
    notify(('help corpus: %d files from %d sources (%d updated) in %s'):format(result.total, result.sources, result.updated, result.root))
  end, { desc = 'Re-link the nvim/plugin help mirror used by :SembleHelp' })
  vim.api.nvim_create_user_command('SembleRelated', function()
    M.related_picker()
  end, { desc = 'Find code related to the cursor location (semble)' })
  vim.api.nvim_create_user_command('SembleResume', M.resume, { desc = 'Reopen the last semble picker' })
  vim.api.nvim_create_user_command('SembleSavings', M.savings, { desc = 'Show semble token savings' })
  vim.api.nvim_create_user_command('SembleStop', function()
    M.stop()
    notify('semble daemon stopped')
  end, { desc = 'Stop the semble index daemon' })

  if vim.fn.executable 'semble' == 0 then
    notify('semble is not installed: `uv tool install semble`', vim.log.levels.WARN)
  end
end

return M
