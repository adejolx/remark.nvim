local api = vim.api
local config = require("remark.config")
local store = require("remark.store")
local anchor = require("remark.anchor")
local ui = require("remark.ui")
local sidebar = require("remark.sidebar")
local moved = require("remark.moved")

local M = {}

local states = {} -- bufnr -> { buf, proj, rel, threads, marks[threadId]=extmark, by_mark[extmark]=thread }
local visible = true
local configured = false

local function notify(msg, level) vim.notify("Remark: " .. msg, level or vim.log.levels.INFO) end
local function touch(st)
  store.touch(st.proj)
  sidebar.render()
end
local function new_comment(text) return { author = config.options.author, text = text, ts = os.time() } end
local function same(a, b) return a[1] == b[1] and a[2] == b[2] and a[3] == b[3] and a[4] == b[4] end

local function mark_range(st, t)
  local mid = st.marks[t.id]
  if not mid then return nil end
  local m = api.nvim_buf_get_extmark_by_id(st.buf, ui.ns, mid, { details = true })
  if not m[1] then return nil end
  if m[3].invalid then return nil, true end
  return { m[1], m[2], m[3].end_row, m[3].end_col }
end

local function drop_mark(st, t)
  local mid = st.marks[t.id]
  if mid then
    pcall(api.nvim_buf_del_extmark, st.buf, ui.ns, mid)
    st.by_mark[mid] = nil
    st.marks[t.id] = nil
  end
end

local function place(st, t, check)
  if check and not anchor.matches(st.buf, t.range, t.snapshot) then
    local nr = anchor.relocate(st.buf, t)
    if not nr then
      t.orphaned = true
      return
    end
    t.range = nr
    t.snapshot = anchor.snapshot(st.buf, nr)
    touch(st)
  end
  t.orphaned = nil
  if visible and (config.options.show_resolved or not t.resolved) then
    local mid = ui.set_mark(st.buf, t, t.range)
    st.marks[t.id] = mid
    st.by_mark[mid] = t
  end
end

-- Re-render one thread from its live position (after edit/resolve/reply).
local function refresh(st, t)
  t.range = mark_range(st, t) or t.range
  drop_mark(st, t)
  place(st, t, false)
  touch(st)
end

-- Copy live extmark positions back into the persisted threads.
local function sync(st, with_snapshots)
  local changed = false
  for _, t in ipairs(st.threads) do
    local r, invalid = mark_range(st, t)
    if invalid then
      drop_mark(st, t)
      t.orphaned = true
      changed = true
    elseif r then
      if not same(r, t.range) then
        t.range = r
        changed = true
      end
      if with_snapshots then
        local snap = anchor.snapshot(st.buf, r)
        if snap ~= t.snapshot then
          t.snapshot = snap
          changed = true
        end
      end
    end
  end
  if changed then touch(st) end
end

-- A file with no comments of its own may be an existing file that was renamed or moved: take over the
-- comments of the one dead entry whose text it contains.
local function adopt_moved(st)
  local busy = {}
  for _, other in pairs(states) do
    if other.proj == st.proj then busy[other.rel] = true end
  end
  local from = moved.find_source(st.proj, st.rel, st.buf, busy)
  if not from then return end
  local old = st.proj.files[from]
  for _, t in ipairs(old) do st.threads[#st.threads + 1] = t end
  st.proj.files[from] = nil
  store.touch(st.proj)
  notify(("moved %d comment thread(s) here from %s"):format(#old, from))
end

-- The project root and relative path for a file name.
local function locate(name)
  name = vim.fs.normalize(name)
  local root = vim.fs.root(name, ".git") or vim.fs.dirname(name)
  return root, name:sub(#root + 2)
end

-- The buffer was renamed (:file, :saveas, a file manager). If the old path is gone from disk the file
-- was moved, so its comments move with it. If the old file is still there this is a copy: the comments
-- stay with the original and the new path starts empty.
local function on_rename(buf)
  local st = states[buf]
  if not st then return end
  local name = api.nvim_buf_get_name(buf)
  if name == "" then return end
  local root, rel = locate(name)
  if root == st.proj.root and rel == st.rel then return end

  local target = store.project(root)
  local free = not target.files[rel] or #target.files[rel] == 0
  local gone = not vim.uv.fs_stat(st.proj.root .. "/" .. st.rel)
  if not (free and gone) then
    for _, t in ipairs(st.threads) do drop_mark(st, t) end
    states[buf] = nil
    M.attach(buf)
    sidebar.render()
    return
  end
  st.proj.files[st.rel] = nil
  target.files[rel] = st.threads
  store.touch(st.proj)
  st.proj, st.rel = target, rel
  store.touch(target)
  sidebar.render()
end

--- Picks up comments other Neovim instances saved since this one last looked, and shows them.
function M.pull()
  local seen = {}
  for _, st in pairs(states) do
    if not seen[st.proj] then
      seen[st.proj] = {}
    end
    seen[st.proj][st.rel] = true
  end
  local any = false
  for proj, open in pairs(seen) do
    local ch = store.refresh(proj, open)
    local function at(rel)
      for _, st in pairs(states) do
        if st.proj == proj and st.rel == rel then return st end
      end
    end
    for _, c in ipairs(ch.removed) do
      local st = at(c.rel)
      if st then drop_mark(st, c.t) end
      any = true
    end
    for _, c in ipairs(ch.added) do
      local st = at(c.rel)
      if st and not pcall(place, st, c.t, true) then c.t.orphaned = true end
      any = true
    end
    for _, c in ipairs(ch.updated) do
      local st = at(c.rel)
      if st then
        drop_mark(st, c.t)
        place(st, c.t, false)
      end
      any = true
    end
  end
  if any then sidebar.render() end
end

function M.attach(buf)
  buf = (buf == nil or buf == 0) and api.nvim_get_current_buf() or buf
  if states[buf] then return states[buf] end
  if not api.nvim_buf_is_valid(buf) or vim.bo[buf].buftype ~= "" then return nil end
  local name = api.nvim_buf_get_name(buf)
  if name == "" or not config.options.filter(buf) then return nil end
  local root, rel = locate(name)
  local proj = store.project(root)
  M.pull()
  local threads = proj.files[rel]
  if not threads then
    threads = {}
    proj.files[rel] = threads
  end
  local st = { buf = buf, proj = proj, rel = rel, threads = threads, marks = {}, by_mark = {} }
  states[buf] = st
  if #threads == 0 then adopt_moved(st) end
  for _, t in ipairs(threads) do
    -- One bad thread must never stop the buffer from opening.
    if not pcall(place, st, t, true) then t.orphaned = true end
  end
  return st
end

local function threads_at(st, row)
  local out = {}
  local marks = api.nvim_buf_get_extmarks(st.buf, ui.ns, { row, 0 }, { row, -1 }, { overlap = true, details = true })
  for _, m in ipairs(marks) do
    local t = st.by_mark[m[1]]
    if t and not m[4].invalid then out[#out + 1] = t end
  end
  return out
end

local function summary(t)
  return (t.resolved and "✓ " or "") .. (t.comments[1] and t.comments[1].text:match("^[^\n]*") or "")
end

local function pick_thread(cb)
  local st = M.attach(0)
  if not st then return notify("buffer can't hold comments", vim.log.levels.WARN) end
  local ts = threads_at(st, api.nvim_win_get_cursor(0)[1] - 1)
  if #ts == 0 then return notify("no comment on this line") end
  if #ts == 1 then return cb(st, ts[1]) end
  vim.ui.select(ts, { prompt = "Thread", format_item = summary }, function(t)
    if t then cb(st, t) end
  end)
end

-- Run cb on an explicit (st, t) when given (sidebar), else on the thread under the cursor.
local function with_thread(st, t, cb)
  if st and t then return cb(st, t) end
  pick_thread(cb)
end

--- Create a thread on an explicit range with the given text. Returns the thread.
function M.add(buf, range, text)
  local st = M.attach(buf)
  if not st then return nil end
  if not visible then M.toggle() end
  local t = {
    id = store.new_id(),
    range = range,
    snapshot = anchor.snapshot(st.buf, range),
    resolved = false,
    comments = { new_comment(text) },
  }
  st.threads[#st.threads + 1] = t
  place(st, t, false)
  touch(st)
  return t
end

local function add_interactive(buf, range)
  ui.input({ title = "New comment" }, function(text) M.add(buf, range, text) end)
end

function M.add_lines(l1, l2, text)
  local buf = api.nvim_get_current_buf()
  l1 = l1 or api.nvim_win_get_cursor(0)[1]
  l2 = l2 or l1
  local last = api.nvim_buf_get_lines(buf, l2 - 1, l2, false)[1] or ""
  local range = { l1 - 1, 0, l2 - 1, #last }
  if text and text ~= "" then return M.add(buf, range, text) end
  add_interactive(buf, range)
end

function M.add_visual()
  local buf = api.nvim_get_current_buf()
  local mode = vim.fn.mode()
  local a, b = vim.fn.getpos("v"), vim.fn.getpos(".")
  local sl, sc, el, ec = a[2] - 1, a[3] - 1, b[2] - 1, b[3] - 1
  if sl > el or (sl == el and sc > ec) then sl, sc, el, ec = el, ec, sl, sc end
  local last = api.nvim_buf_get_lines(buf, el, el + 1, false)[1] or ""
  local range
  if mode == "V" then
    range = { sl, 0, el, #last }
  else
    range = { sl, sc, el, anchor.end_excl(last, ec) }
  end
  api.nvim_feedkeys(api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
  add_interactive(buf, range)
end

function M.show()
  local st = M.attach(0)
  local ts = st and threads_at(st, api.nvim_win_get_cursor(0)[1] - 1) or {}
  if #ts == 0 then return notify("no comment on this line") end
  ui.float(ts)
end

function M.reply(st0, t0)
  with_thread(st0, t0, function(st, t)
    ui.input({ title = "Reply" }, function(text)
      t.comments[#t.comments + 1] = new_comment(text)
      refresh(st, t)
    end)
  end)
end

function M.edit(st0, t0)
  with_thread(st0, t0, function(st, t)
    local function go(c)
      ui.input({ title = "Edit comment", initial = c.text }, function(text)
        c.text, c.edited = text, os.time()
        refresh(st, t)
      end)
    end
    if #t.comments == 1 then return go(t.comments[1]) end
    vim.ui.select(t.comments, {
      prompt = "Comment",
      format_item = function(c) return c.author .. ": " .. c.text:match("^[^\n]*") end,
    }, function(c)
      if c then go(c) end
    end)
  end)
end

function M.resolve(st0, t0)
  with_thread(st0, t0, function(st, t)
    t.resolved = not t.resolved or nil
    refresh(st, t)
  end)
end

local function delete_thread(st, t)
  drop_mark(st, t)
  for i, x in ipairs(st.threads) do
    if x == t then
      table.remove(st.threads, i)
      break
    end
  end
  touch(st)
end

--- A thread with one comment is deleted whole. With replies you pick one comment (the first included,
--- the next then starts the thread) or the whole thread.
function M.delete(st0, t0)
  with_thread(st0, t0, function(st, t)
    if #t.comments <= 1 then
      if vim.fn.confirm("Delete this thread?", "&Yes\n&No", 2) ~= 1 then return end
      return delete_thread(st, t)
    end
    local items = vim.list_extend({}, t.comments)
    items[#items + 1] = false -- the whole thread
    vim.ui.select(items, {
      prompt = "Delete",
      format_item = function(c)
        return c and (c.author .. ": " .. c.text:match("^[^\n]*")) or "-- whole thread --"
      end,
    }, function(c, idx)
      if not idx then return end
      if not c then
        if vim.fn.confirm("Delete the whole thread?", "&Yes\n&No", 2) ~= 1 then return end
        return delete_thread(st, t)
      end
      if vim.fn.confirm("Delete this comment?", "&Yes\n&No", 2) ~= 1 then return end
      table.remove(t.comments, idx)
      refresh(st, t)
    end)
  end)
end

-- Internal surface used by remark.sidebar.
function M._state(buf) return states[buf] end
function M._threads_at(st, row) return threads_at(st, row) end
function M._live(st, t) return mark_range(st, t) or t.range end
M._actions = { reply = M.reply, edit = M.edit, resolve = M.resolve, delete = M.delete }

function M.sidebar() sidebar.toggle() end

local function jump(dir)
  local st = M.attach(0)
  if not st then return end
  local marks = api.nvim_buf_get_extmarks(st.buf, ui.ns, 0, -1, { details = true })
  local valid = vim.tbl_filter(function(m) return not m[4].invalid end, marks)
  if #valid == 0 then return notify("no comments in this buffer") end
  local cur = api.nvim_win_get_cursor(0)
  local row, col = cur[1] - 1, cur[2]
  local target
  if dir > 0 then
    for _, m in ipairs(valid) do
      if m[2] > row or (m[2] == row and m[3] > col) then target = m; break end
    end
    target = target or valid[1]
  else
    for i = #valid, 1, -1 do
      local m = valid[i]
      if m[2] < row or (m[2] == row and m[3] < col) then target = m; break end
    end
    target = target or valid[#valid]
  end
  api.nvim_win_set_cursor(0, { target[2] + 1, target[3] })
end

function M.next() jump(1) end
function M.prev() jump(-1) end

function M.list()
  local cur = M.attach(0)
  if not cur then return notify("buffer can't hold comments", vim.log.levels.WARN) end
  local proj = cur.proj
  local live = {}
  for _, st in pairs(states) do
    if st.proj == proj then live[st.rel] = st end
  end
  local items = {}
  for rel, threads in pairs(proj.files) do
    for _, t in ipairs(threads) do
      local st = live[rel]
      local r = (st and mark_range(st, t)) or t.range
      items[#items + 1] = {
        filename = proj.root .. "/" .. rel,
        lnum = r[1] + 1,
        col = r[2] + 1,
        text = (t.orphaned and "[orphaned] " or "") .. summary(t),
      }
    end
  end
  table.sort(items, function(a, b)
    if a.filename ~= b.filename then return a.filename < b.filename end
    return a.lnum < b.lnum
  end)
  vim.fn.setqflist({}, " ", { title = "Remark", items = items })
  vim.cmd("botright copen")
end

--- A code fence longer than any backtick run in `s`, so a snapshot can't close it early.
local function fence(s)
  local n = 3
  for run in s:gmatch("`+") do n = math.max(n, #run + 1) end
  return ("`"):rep(n)
end

--- The project's threads as markdown, for people and coding agents. Unresolved only unless `all`.
--- Lines come from the live extmark when the file is open, else the stored range.
function M.export_lines(proj, all)
  local live = {}
  for _, st in pairs(states) do
    if st.proj == proj then live[st.rel] = st end
  end
  local items = {}
  for rel, threads in pairs(proj.files) do
    for _, t in ipairs(threads) do
      if all or not t.resolved then
        local st = live[rel]
        items[#items + 1] = { rel = rel, t = t, r = (st and mark_range(st, t)) or t.range }
      end
    end
  end
  table.sort(items, function(a, b)
    if a.rel ~= b.rel then return a.rel < b.rel end
    return a.r[1] < b.r[1]
  end)
  local out = { "# Remark comments", "", ("Project: %s"):format(proj.root), ("%d thread(s)"):format(#items), "" }
  for _, it in ipairs(items) do
    local t, r = it.t, it.r
    local span = r[3] > r[1] and ("%d-%d"):format(r[1] + 1, r[3] + 1) or tostring(r[1] + 1)
    local tags = (t.resolved and " [resolved]" or "") .. (t.orphaned and " [orphaned]" or "")
    out[#out + 1] = ("## %s:%s%s"):format(it.rel, span, tags)
    out[#out + 1] = ""
    if t.snapshot and t.snapshot ~= "" then
      local f = fence(t.snapshot)
      out[#out + 1] = f
      vim.list_extend(out, vim.split(t.snapshot, "\n", { plain = true }))
      out[#out + 1] = f
      out[#out + 1] = ""
    end
    for _, c in ipairs(t.comments) do
      local body = vim.split(c.text or "", "\n", { plain = true })
      out[#out + 1] = ("- **%s** (%s): %s"):format(c.author or "?", os.date(config.options.date_format, c.ts), body[1])
      for i = 2, #body do out[#out + 1] = "  " .. body[i] end
    end
    out[#out + 1] = ""
  end
  return out
end

--- :Remark export [all] [path]. Default path is comments.md in the project's storage folder.
function M.export(o)
  local st = M.attach(0)
  if not st then return notify("buffer can't hold comments", vim.log.levels.WARN) end
  local all, path = false, nil
  for _, a in ipairs(o and o.fargs and vim.list_slice(o.fargs, 2) or {}) do
    if a == "all" then all = true else path = a end
  end
  path = path and vim.fn.fnamemodify(vim.fn.expand(path), ":p") or (st.proj.path .. "/comments.md")
  vim.fn.mkdir(vim.fs.dirname(path), "p", "0700")
  if vim.fn.writefile(M.export_lines(st.proj, all), path) ~= 0 then
    return notify("could not write " .. path, vim.log.levels.ERROR)
  end
  vim.uv.fs_chmod(path, tonumber("600", 8))
  notify("exported to " .. path)
  return path
end

function M.prune()
  local st = M.attach(0)
  if not st then return end
  local n = 0
  for _, threads in pairs(st.proj.files) do
    for i = #threads, 1, -1 do
      if threads[i].orphaned then
        table.remove(threads, i)
        n = n + 1
      end
    end
  end
  touch(st)
  notify(("pruned %d orphaned thread(s)"):format(n))
end

function M.toggle()
  visible = not visible
  for _, st in pairs(states) do
    if visible then
      for _, t in ipairs(st.threads) do place(st, t, false) end
    else
      sync(st, false)
      api.nvim_buf_clear_namespace(st.buf, ui.ns, 0, -1)
      st.marks, st.by_mark = {}, {}
    end
  end
end

--- Statusline helper: "💬 N" for unresolved threads in `buf`, "" if none.
function M.status(buf)
  local st = states[buf or api.nvim_get_current_buf()]
  if not st then return "" end
  local n = 0
  for _, t in ipairs(st.threads) do
    if not t.resolved and not t.orphaned then n = n + 1 end
  end
  return n > 0 and ("💬 " .. n) or ""
end

local function set_keymaps()
  local km = config.options.keymaps
  if not km then return end
  local function map(modes, lhs, rhs, desc)
    if lhs then vim.keymap.set(modes, lhs, rhs, { desc = "Remark: " .. desc }) end
  end
  map("n", km.add, function() M.add_lines() end, "comment on line")
  map("x", km.add, M.add_visual, "comment on selection")
  map("n", km.show, M.show, "show thread")
  map("n", km.reply, M.reply, "reply")
  map("n", km.edit, M.edit, "edit comment")
  map("n", km.resolve, M.resolve, "toggle resolved")
  map("n", km.delete, M.delete, "delete thread")
  map("n", km.next, M.next, "next comment")
  map("n", km.prev, M.prev, "previous comment")
  map("n", km.list, M.list, "list comments")
  map("n", km.toggle, M.toggle, "toggle display")
  map("n", km.sidebar, M.sidebar, "toggle sidebar")
end

function M.setup(opts)
  config.setup(opts)
  config.highlights()
  local g = api.nvim_create_augroup("Remark", { clear = true })
  api.nvim_create_autocmd("BufWinEnter", { group = g, callback = function(a) M.attach(a.buf) end })
  api.nvim_create_autocmd("BufWritePost", {
    group = g,
    callback = function(a)
      local st = states[a.buf]
      if st then sync(st, true) end
    end,
  })
  api.nvim_create_autocmd("BufUnload", {
    group = g,
    callback = function(a)
      local st = states[a.buf]
      if not st then return end
      if not vim.bo[a.buf].modified then sync(st, false) end
      states[a.buf] = nil
    end,
  })
  api.nvim_create_autocmd("VimLeavePre", {
    group = g,
    callback = function()
      for buf, st in pairs(states) do
        if not vim.bo[buf].modified then sync(st, false) end
      end
      store.flush_all()
    end,
  })
  api.nvim_create_autocmd("BufFilePost", { group = g, callback = function(a) on_rename(a.buf) end })
  api.nvim_create_autocmd({ "FocusGained", "BufEnter" }, { group = g, callback = function() M.pull() end })
  api.nvim_create_autocmd("ColorScheme", { group = g, callback = config.highlights })
  set_keymaps()
  for _, w in ipairs(api.nvim_list_wins()) do M.attach(api.nvim_win_get_buf(w)) end
  configured = true
end

--- Where this buffer's comments are stored, as printable lines.
function M.info_lines()
  local lines = { "Remark storage", ("  directory : %s"):format(store.dir()) }
  local st = M.attach(0)
  if st then
    local n, orphaned = store.counts(st.proj)
    local written = vim.uv.fs_stat(st.proj.path) ~= nil
    vim.list_extend(lines, {
      ("  project   : %s"):format(st.proj.root),
      ("  folder    : %s%s"):format(st.proj.path, written and "" or "  (not written yet)"),
      ("  comments  : %d in this file, %d in this project%s"):format(
        #st.threads, n, orphaned > 0 and (", %d orphaned"):format(orphaned) or ""),
    })
  else
    lines[#lines + 1] = "  (the current buffer isn't tracked)"
  end
  lines[#lines + 1] = "  :checkhealth remark lists every project"
  return lines
end

function M.info() api.nvim_echo({ { table.concat(M.info_lines(), "\n") } }, true, {}) end

function M.configured() return configured end

local subcommands = {
  info = M.info,
  add = function(o)
    local text = o.args:match("^%s*%S+%s+(.-)%s*$") -- keep the user's own spacing
    if o.range > 0 then return M.add_lines(o.line1, o.line2, text) end
    M.add_lines(nil, nil, text)
  end,
  show = M.show, reply = M.reply, edit = M.edit, resolve = M.resolve, delete = M.delete,
  next = M.next, prev = M.prev, list = M.list, toggle = M.toggle, prune = M.prune, sidebar = M.sidebar,
  export = M.export,
}

function M.complete() return vim.tbl_keys(subcommands) end

-- Lazy init for commands and <Plug> mappings used before setup(): autocmds on, no default keymaps.
function M._ensure()
  if not configured then M.setup({ keymaps = false }) end
end

function M.command(o)
  M._ensure()
  local fn = subcommands[o.fargs[1] or "show"]
  if not fn then return notify("unknown subcommand: " .. tostring(o.fargs[1]), vim.log.levels.ERROR) end
  fn(o)
end

function M._reset()
  sidebar.close()
  for buf, st in pairs(states) do
    if api.nvim_buf_is_valid(buf) then api.nvim_buf_clear_namespace(buf, ui.ns, 0, -1) end
    states[buf] = nil
  end
  store.reset_cache()
end

return M
