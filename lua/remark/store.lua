-- Persistence. One small JSON file per comment thread, so two Neovim instances only ever rewrite the
-- threads they changed, and a thread changed in both is merged instead of overwritten.
--
--   <storage>/<hash of project root>/project.json     { version, root }
--   <storage>/<hash of project root>/<thread id>.json { file, range, snapshot, resolved, comments }
--
-- Every instance remembers what it last read or wrote for each thread (`p.written`). A flush writes
-- only threads that differ from that, and merges with the file on disk first if someone else changed it.
local uv = vim.uv
local config = require("remark.config")

local M = {}
local projects = {}
local seq = 0

math.randomseed(uv.hrtime() % 2147483647)

local DIR_MODE = tonumber("700", 8)
local FILE_MODE = tonumber("600", 8)

function M.new_id() return ("%x%06x"):format(os.time(), math.random(0, 0xffffff)) end

local function notify(msg, level) vim.notify("Remark: " .. msg, level or vim.log.levels.WARN) end

local function project_dir(root)
  return ("%s/%s"):format(config.options.storage, vim.fn.sha256(root):sub(1, 16))
end

--- Where the single-file format of earlier versions kept a project; migrated on first load.
function M.legacy_path(root) return project_dir(root) .. ".json" end

-- Ids become file names, so they are restricted to a safe alphabet: nothing read from disk can name a
-- path outside the project folder.
local function valid_id(id) return type(id) == "string" and #id >= 1 and #id <= 64 and id ~= "project" and id:match("^%w+$") ~= nil end

-- Everything read from disk is untrusted: a corrupt, hand-edited or synced file must never be able to
-- crash the editor, so each thread is rebuilt field by field and anything malformed is dropped.
local function index(n) return type(n) == "number" and n >= 0 and n < 2 ^ 31 and n == math.floor(n) end
local function timestamp(n) return (type(n) == "number" and n >= 0 and n <= 253402300799) and math.floor(n) or 0 end

--- Rebuilds a decoded thread into trusted canonical form { file, range, snapshot, resolved, comments },
--- or nil if it is malformed. `id` names the thread; `rel` is the file it belongs to.
function M.clean(t, id, rel)
  if type(t) ~= "table" or type(rel) ~= "string" or rel == "" or rel:find("%z") then return nil end
  if type(t.range) ~= "table" or type(t.snapshot) ~= "string" or type(t.comments) ~= "table" then return nil end
  local r = t.range
  if not (index(r[1]) and index(r[2]) and index(r[3]) and index(r[4])) then return nil end
  local comments, seen = {}, {}
  for _, c in ipairs(t.comments) do
    if type(c) == "table" and type(c.text) == "string" then
      local cid = c.id
      if not valid_id(cid) or seen[cid] then
        cid = M.new_id()
        while seen[cid] do cid = M.new_id() end
      end
      seen[cid] = true
      comments[#comments + 1] = {
        id = cid,
        author = type(c.author) == "string" and (c.author:gsub("[%z\r\n]", " ")) or "?",
        text = (c.text:gsub("%z", "")),
        ts = timestamp(c.ts),
        edited = c.edited ~= nil and timestamp(c.edited) or nil,
      }
    end
  end
  if #comments == 0 then return nil end
  return { file = rel, range = { r[1], r[2], r[3], r[4] }, snapshot = t.snapshot, resolved = t.resolved == true or nil, comments = comments }
end

-- Canonical form of an in-memory thread (also gives comments their ids).
local function canon_of(t, rel)
  local comments = {}
  for i, c in ipairs(t.comments) do
    if not c.id then c.id = M.new_id() end
    comments[i] = { id = c.id, author = c.author, text = c.text, ts = c.ts, edited = c.edited }
  end
  return {
    file = rel,
    range = { t.range[1], t.range[2], t.range[3], t.range[4] },
    snapshot = t.snapshot,
    resolved = t.resolved == true or nil,
    comments = comments,
  }
end

local function to_thread(c, id)
  return { id = id, range = vim.deepcopy(c.range), snapshot = c.snapshot, resolved = c.resolved, comments = vim.deepcopy(c.comments) }
end

--- Rebuilds a decoded legacy `files` table into trusted threads. Returns files, number dropped.
function M.sanitize(files)
  local out, dropped, seen = {}, 0, {}
  for rel, threads in pairs(files) do
    if type(rel) == "string" and rel ~= "" and type(threads) == "table" then
      local list = {}
      for _, t in ipairs(threads) do
        local id = type(t) == "table" and t.id or nil
        if not valid_id(id) or seen[id] then
          id = M.new_id()
          while seen[id] do id = M.new_id() end
        end
        local c = M.clean(t, id, rel)
        if c then
          seen[id] = true
          list[#list + 1] = to_thread(c, id)
        else
          dropped = dropped + 1
        end
      end
      out[rel] = list
    else
      dropped = dropped + 1
    end
  end
  return out, dropped
end

local function read_json(path)
  local fd = io.open(path, "r")
  if not fd then return nil end
  local raw = fd:read("*a")
  fd:close()
  local ok, data = pcall(vim.json.decode, raw, { luanil = { object = true, array = true } })
  return ok and data or nil, raw
end

local function read_canonical(path, id)
  local data = read_json(path)
  if type(data) ~= "table" then return nil end
  return M.clean(data, id, data.file)
end

local function thread_path(p, id) return ("%s/%s.json"):format(p.path, id) end

-- Writes go to a private temp file (unique per process and write, so two instances never share one)
-- and are renamed into place, so readers never see a half-written file.
local function atomic_write(path, json)
  seq = seq + 1
  local tmp = ("%s.%d.%d.tmp"):format(path, uv.os_getpid(), seq)
  local function failed(why)
    uv.fs_unlink(tmp)
    vim.schedule(function() notify("couldn't save comments: " .. tostring(why), vim.log.levels.ERROR) end)
    return false
  end
  local fd, err = uv.fs_open(tmp, "w", FILE_MODE)
  if not fd then return failed(err) end
  local n = uv.fs_write(fd, json, 0)
  uv.fs_close(fd)
  if n ~= #json then return failed("short write") end
  local ok, rerr = uv.fs_rename(tmp, path)
  if not ok then return failed(rerr) end
  return true
end

--- Three-way merge of one thread. `base` is what we last read or wrote, `ours` is our current version
--- and `theirs` is what is on disk now. Comments are united by id (one we deleted stays deleted unless they changed it) (our edits to a comment win over the
--- disk copy, otherwise theirs stands); `resolved` takes whichever side changed it, ours if both; the
--- range, snapshot and file are ours, because only this instance knows where the text is in its buffer.
function M._merge(base, ours, theirs)
  local out = vim.deepcopy(ours)
  if vim.deep_equal(ours.resolved, base.resolved) then out.resolved = theirs.resolved end

  local base_by = {}
  for _, c in ipairs(base.comments) do base_by[c.id] = c end
  local ours_has = {}
  for _, c in ipairs(ours.comments) do ours_has[c.id] = true end
  local by, list = {}, {}
  for _, c in ipairs(theirs.comments) do
    -- We deleted it and nobody changed it since: stay deleted. If they edited it, it survives.
    local gone = base_by[c.id] and not ours_has[c.id] and vim.deep_equal(c, base_by[c.id])
    if not gone then
      by[c.id] = c
      list[#list + 1] = c.id
    end
  end
  for _, c in ipairs(ours.comments) do
    if not by[c.id] then
      by[c.id] = c
      list[#list + 1] = c.id
    elseif not vim.deep_equal(c, base_by[c.id]) then
      by[c.id] = c
    end
  end
  -- Stable insertion sort by time, so comments stay in the order they were written.
  local merged = {}
  for _, id in ipairs(list) do
    local c, i = vim.deepcopy(by[id]), #merged
    while i > 0 and merged[i].ts > c.ts do i = i - 1 end
    table.insert(merged, i + 1, c)
  end
  out.comments = merged
  return out
end

local function write_thread(p, t, rel, cur, base)
  local path = thread_path(p, t.id)
  local disk = base and read_canonical(path, t.id)
  if base and disk and not vim.deep_equal(disk, base) then
    cur = M._merge(base, cur, disk)
    t.comments, t.resolved = vim.deepcopy(cur.comments), cur.resolved
  end
  local ok, json = pcall(vim.json.encode, cur)
  if not ok then
    notify("failed to encode a comment: " .. tostring(json), vim.log.levels.ERROR)
    return false
  end
  if not atomic_write(path, json) then return false end
  p.written[t.id] = vim.deepcopy(cur)
  return true
end

-- Removing a thread never destroys comments someone else added since we last saw it.
local function delete_thread(p, id, base)
  local path = thread_path(p, id)
  local disk = read_canonical(path, id)
  if disk == nil or vim.deep_equal(disk, base) then uv.fs_unlink(path) end
  p.written[id] = nil
end

--- Opens a project's store from disk without using the shared cache. Tests use this to stand in for a
--- second Neovim instance; everything else uses M.project.
function M.open(root)
  local p = { root = root, path = project_dir(root), files = {}, written = {}, dirty = false }
  local dropped = 0
  if uv.fs_stat(p.path) then
    for name, kind in vim.fs.dir(p.path) do
      local id = kind == "file" and name:match("^(%w+)%.json$")
      if id and valid_id(id) then
        local data = read_json(p.path .. "/" .. name)
        local c = type(data) == "table" and type(data.file) == "string" and M.clean(data, id, data.file)
        if c then
          local list = p.files[c.file] or {}
          p.files[c.file] = list
          list[#list + 1] = to_thread(c, id)
          p.written[id] = c
        else
          dropped = dropped + 1
        end
      end
    end
  else
    local legacy = M.legacy_path(root)
    local data, raw = read_json(legacy)
    if raw ~= nil then
      if type(data) == "table" and type(data.files) == "table" then
        local n
        p.files, n = M.sanitize(data.files)
        dropped = dropped + n
        p.migrate = legacy
        p.dirty = true
      else
        -- Never overwrite a file we couldn't read: keep it aside so nothing is lost.
        local aside = ("%s.corrupt-%d"):format(legacy, os.time())
        uv.fs_rename(legacy, aside)
        notify(("couldn't read %s; moved it to %s and started empty"):format(legacy, aside))
      end
    end
  end
  -- Files come back from the directory in no particular order; keep threads in reading order.
  for _, list in pairs(p.files) do
    table.sort(list, function(a, b)
      for i = 1, 4 do
        if a.range[i] ~= b.range[i] then return a.range[i] < b.range[i] end
      end
      return a.id < b.id
    end)
  end
  if dropped > 0 then notify(("ignored %d malformed comment entr%s in %s"):format(dropped, dropped == 1 and "y" or "ies", p.path)) end
  if p.migrate then M.flush(p) end
  return p
end

function M.project(root)
  local p = projects[root]
  if not p then
    p = M.open(root)
    projects[root] = p
  end
  return p
end

--- Writes every thread that changed since it was last read or written, and removes deleted ones.
function M.flush(p)
  if not p.dirty then return end
  p.dirty = false
  vim.fn.mkdir(p.path, "p", DIR_MODE)
  local meta = p.path .. "/project.json"
  if not p.meta_written and not uv.fs_stat(meta) then
    atomic_write(meta, vim.json.encode({ version = 2, root = p.root }))
  end
  p.meta_written = true

  local ok_all, seen = true, {}
  for rel, threads in pairs(p.files) do
    for _, t in ipairs(threads) do
      seen[t.id] = true
      local cur, base = canon_of(t, rel), p.written[t.id]
      if not base or not vim.deep_equal(base, cur) then
        if not write_thread(p, t, rel, cur, base) then ok_all = false end
      end
    end
  end
  local gone = {}
  for id in pairs(p.written) do
    if not seen[id] then gone[#gone + 1] = id end
  end
  for _, id in ipairs(gone) do delete_thread(p, id, p.written[id]) end

  if p.migrate and ok_all then
    uv.fs_rename(p.migrate, p.migrate .. ".migrated")
    p.migrate = nil
  end
  if not ok_all then p.dirty = true end
end

function M.touch(p)
  p.dirty = true
  p.timer = p.timer or uv.new_timer()
  p.timer:start(config.options.debounce_ms, 0, vim.schedule_wrap(function() M.flush(p) end))
end

local function shared_equal(a, b, with_position)
  if not (vim.deep_equal(a.comments, b.comments) and vim.deep_equal(a.resolved, b.resolved) and a.file == b.file) then return false end
  return not with_position or (vim.deep_equal(a.range, b.range) and a.snapshot == b.snapshot)
end

--- Picks up changes other instances have written since this one last looked. Threads this instance
--- hasn't changed are updated, added or removed to match the disk; threads it has changed are left for
--- the next flush to merge. `open` is the set of relative paths currently open in buffers: for those the
--- range and snapshot stay as this instance has them. Returns { added, removed, updated }, each a list
--- of { t = thread, rel = path } for the caller to reflect in the UI.
function M.refresh(p, open)
  open = open or {}
  local changes = { added = {}, removed = {}, updated = {} }
  local dst = uv.fs_stat(p.path)
  if not dst then return changes end
  -- Every write renames a file into this folder, which changes its modification time: if that hasn't
  -- moved since the last look, nothing was written by anyone.
  local stamp = ("%d.%d"):format(dst.mtime.sec, dst.mtime.nsec)
  if p.stamp == stamp then return changes end
  p.stamp = stamp

  local known = {}
  for rel, threads in pairs(p.files) do
    for _, t in ipairs(threads) do known[t.id] = { t = t, rel = rel } end
  end

  local on_disk = {}
  for name, kind in vim.fs.dir(p.path) do
    local id = kind == "file" and name:match("^(%w+)%.json$")
    if id and valid_id(id) then
      on_disk[id] = true
      local disk, mine = read_canonical(p.path .. "/" .. name, id), known[id]
      if disk and not mine and not p.written[id] then
        local list = p.files[disk.file] or {}
        p.files[disk.file] = list
        local t = to_thread(disk, id)
        list[#list + 1] = t
        p.written[id] = vim.deepcopy(disk)
        changes.added[#changes.added + 1] = { t = t, rel = disk.file }
      elseif disk and mine and p.written[id] then
        local base, t, rel = p.written[id], mine.t, mine.rel
        local theirs_changed = not shared_equal(disk, base, not open[rel])
        local ours_changed = not vim.deep_equal(base, canon_of(t, rel))
        if theirs_changed and not ours_changed then
          local old_rel = rel
          t.comments, t.resolved = vim.deepcopy(disk.comments), disk.resolved
          if not open[rel] then t.range, t.snapshot = vim.deepcopy(disk.range), disk.snapshot end
          if disk.file ~= rel then
            for i, x in ipairs(p.files[rel]) do
              if x == t then
                table.remove(p.files[rel], i)
                break
              end
            end
            local list = p.files[disk.file] or {}
            p.files[disk.file] = list
            list[#list + 1] = t
            rel = disk.file
            changes.removed[#changes.removed + 1] = { t = t, rel = old_rel }
            changes.added[#changes.added + 1] = { t = t, rel = rel }
          else
            changes.updated[#changes.updated + 1] = { t = t, rel = rel }
          end
          p.written[id] = canon_of(t, rel)
        end
      end
    end
  end

  local vanished = {}
  for id in pairs(p.written) do
    if not on_disk[id] then vanished[#vanished + 1] = id end
  end
  for _, id in ipairs(vanished) do
    local mine = known[id]
    if mine and vim.deep_equal(p.written[id], canon_of(mine.t, mine.rel)) then
      for i, x in ipairs(p.files[mine.rel]) do
        if x == mine.t then
          table.remove(p.files[mine.rel], i)
          break
        end
      end
      p.written[id] = nil
      changes.removed[#changes.removed + 1] = { t = mine.t, rel = mine.rel }
    end
  end
  return changes
end

function M.dir() return config.options.storage end

--- Thread counts for a loaded project: threads, orphaned (orphaning is known only for open files).
function M.counts(p)
  local n, orphaned = 0, 0
  for _, threads in pairs(p.files) do
    for _, t in ipairs(threads) do
      n = n + 1
      if t.orphaned == true then orphaned = orphaned + 1 end
    end
  end
  return n, orphaned
end

--- Every project on disk: { path, root, threads, bytes }. Reads each project's thread files.
function M.scan()
  local out = {}
  local dir = M.dir()
  if not uv.fs_stat(dir) then return out end
  for name, kind in vim.fs.dir(dir) do
    local path = dir .. "/" .. name
    if kind == "directory" and name:match("^%x+$") then
      local meta = read_json(path .. "/project.json")
      local threads, bytes = 0, 0
      for fname, fkind in vim.fs.dir(path) do
        if fkind == "file" and fname:match("^%w+%.json$") and fname ~= "project.json" then
          threads = threads + 1
          local st = uv.fs_stat(path .. "/" .. fname)
          bytes = bytes + (st and st.size or 0)
        end
      end
      out[#out + 1] = { path = path, root = type(meta) == "table" and type(meta.root) == "string" and meta.root or nil, threads = threads, bytes = bytes }
    elseif kind == "file" and name:match("%.json$") then
      -- A project saved by an earlier version, not opened since.
      local data, raw = read_json(path)
      local n = 0
      if type(data) == "table" and type(data.files) == "table" then
        for _, list in pairs(data.files) do
          if type(list) == "table" then n = n + #list end
        end
      end
      out[#out + 1] = { path = path, root = type(data) == "table" and type(data.root) == "string" and data.root or nil, threads = n, bytes = #(raw or ""), legacy = true }
    end
  end
  table.sort(out, function(a, b) return (a.root or "") < (b.root or "") end)
  return out
end

function M.flush_all()
  for _, p in pairs(projects) do M.flush(p) end
end

function M.reset_cache()
  for _, p in pairs(projects) do
    if p.timer then
      p.timer:stop()
      p.timer:close()
    end
  end
  projects = {}
end

return M
