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

local function path_for(root)
  return ("%s/%s.json"):format(config.options.storage, vim.fn.sha256(root):sub(1, 16))
end

-- Everything read from disk is untrusted: a corrupt, hand-edited or synced file must never be able to
-- crash the editor, so each thread is rebuilt field by field and anything malformed is dropped.
local function index(n) return type(n) == "number" and n >= 0 and n < 2 ^ 31 and n == math.floor(n) end
local function timestamp(n) return (type(n) == "number" and n >= 0 and n <= 253402300799) and math.floor(n) or 0 end

local function clean_thread(t, seen)
  if type(t) ~= "table" or type(t.range) ~= "table" or type(t.snapshot) ~= "string" or type(t.comments) ~= "table" then
    return nil
  end
  local r = t.range
  if not (index(r[1]) and index(r[2]) and index(r[3]) and index(r[4])) then return nil end
  local comments = {}
  for _, c in ipairs(t.comments) do
    if type(c) == "table" and type(c.text) == "string" then
      comments[#comments + 1] = {
        author = type(c.author) == "string" and (c.author:gsub("[%z\r\n]", " ")) or "?",
        text = (c.text:gsub("%z", "")),
        ts = timestamp(c.ts),
        edited = c.edited ~= nil and timestamp(c.edited) or nil,
      }
    end
  end
  if #comments == 0 then return nil end
  local id = type(t.id) == "string" and t.id ~= "" and t.id or nil
  while not id or seen[id] do id = M.new_id() end
  seen[id] = true
  return {
    id = id,
    range = { r[1], r[2], r[3], r[4] },
    snapshot = t.snapshot,
    resolved = t.resolved == true or nil,
    orphaned = t.orphaned == true or nil,
    comments = comments,
  }
end

--- Rebuilds a decoded `files` table into trusted form. Returns files, number of dropped entries.
function M.sanitize(files)
  local out, dropped, seen = {}, 0, {}
  for rel, threads in pairs(files) do
    if type(rel) == "string" and type(threads) == "table" then
      local list = {}
      for _, t in ipairs(threads) do
        local c = clean_thread(t, seen)
        if c then list[#list + 1] = c else dropped = dropped + 1 end
      end
      out[rel] = list
    else
      dropped = dropped + 1
    end
  end
  return out, dropped
end

function M.project(root)
  local p = projects[root]
  if p then return p end
  p = { root = root, path = path_for(root), files = {}, dirty = false }
  local fd = io.open(p.path, "r")
  if fd then
    local raw = fd:read("*a")
    fd:close()
    local ok, data = pcall(vim.json.decode, raw, { luanil = { object = true, array = true } })
    if ok and type(data) == "table" and type(data.files) == "table" then
      local dropped
      p.files, dropped = M.sanitize(data.files)
      if dropped > 0 then notify(("ignored %d malformed comment entr%s in %s"):format(dropped, dropped == 1 and "y" or "ies", p.path)) end
    else
      -- Never overwrite a file we couldn't read: keep it aside so nothing is lost.
      local aside = ("%s.corrupt-%d"):format(p.path, os.time())
      uv.fs_rename(p.path, aside)
      notify(("couldn't read %s; moved it to %s and started empty"):format(p.path, aside))
    end
  end
  projects[root] = p
  return p
end

local function encode(p)
  local out = {}
  for rel, threads in pairs(p.files) do
    if #threads > 0 then out[rel] = threads end
  end
  local ok, json = pcall(vim.json.encode, { version = 1, root = p.root, files = out })
  if not ok then
    notify("failed to encode comments: " .. tostring(json), vim.log.levels.ERROR)
    return nil
  end
  return json
end

-- Writes go to a private temp file (unique per process and write, so two Neovim instances never
-- share one) and are renamed into place, so readers never see a half-written file.
local function tmp_path(p)
  seq = seq + 1
  return ("%s.%d.%d.tmp"):format(p.path, uv.os_getpid(), seq)
end

function M.flush(p, sync)
  if not p.dirty then return end
  p.dirty = false
  local json = encode(p)
  if not json then return end
  vim.fn.mkdir(config.options.storage, "p", DIR_MODE)
  local tmp = tmp_path(p)

  local function failed(why)
    uv.fs_unlink(tmp)
    p.dirty = true
    vim.schedule(function() notify("couldn't save comments: " .. tostring(why), vim.log.levels.ERROR) end)
  end

  if sync then
    local fd, err = uv.fs_open(tmp, "w", FILE_MODE)
    if not fd then return failed(err) end
    local n = uv.fs_write(fd, json, 0)
    uv.fs_close(fd)
    if n ~= #json then return failed("short write") end
    local ok, rerr = uv.fs_rename(tmp, p.path)
    if not ok then failed(rerr) end
    return
  end

  uv.fs_open(tmp, "w", FILE_MODE, function(err, fd)
    if err or not fd then return failed(err) end
    uv.fs_write(fd, json, 0, function(werr, n)
      uv.fs_close(fd, function()
        if werr or n ~= #json then return failed(werr or "short write") end
        uv.fs_rename(tmp, p.path, function(rerr)
          if rerr then failed(rerr) end
        end)
      end)
    end)
  end)
end

function M.touch(p)
  p.dirty = true
  p.timer = p.timer or uv.new_timer()
  p.timer:start(config.options.debounce_ms, 0, vim.schedule_wrap(function() M.flush(p) end))
end

function M.dir() return config.options.storage end

local function count(files)
  local n, orphaned = 0, 0
  for _, threads in pairs(files) do
    if type(threads) == "table" then
      for _, t in ipairs(threads) do
        if type(t) == "table" then
          n = n + 1
          if t.orphaned == true then orphaned = orphaned + 1 end
        end
      end
    end
  end
  return n, orphaned
end

--- Thread counts for a loaded project: threads, orphaned.
function M.counts(p) return count(p.files) end

--- Every project file on disk: { path, root, threads, orphaned, bytes }. Reads and decodes each file.
function M.scan()
  local out = {}
  local dir = M.dir()
  if not uv.fs_stat(dir) then return out end
  for name, kind in vim.fs.dir(dir) do
    if kind == "file" and name:match("%.json$") then
      local path = dir .. "/" .. name
      local fd = io.open(path, "r")
      if fd then
        local raw = fd:read("*a")
        fd:close()
        local ok, data = pcall(vim.json.decode, raw, { luanil = { object = true, array = true } })
        if ok and type(data) == "table" and type(data.files) == "table" then
          local n, orphaned = count(data.files)
          out[#out + 1] = { path = path, root = type(data.root) == "string" and data.root or "?", threads = n, orphaned = orphaned, bytes = #raw }
        else
          out[#out + 1] = { path = path, root = nil, threads = 0, orphaned = 0, bytes = #raw }
        end
      end
    end
  end
  table.sort(out, function(a, b) return (a.root or "") < (b.root or "") end)
  return out
end

function M.flush_all()
  for _, p in pairs(projects) do M.flush(p, true) end
end

function M.reset_cache()
  for _, p in pairs(projects) do
    if p.timer then p.timer:stop(); p.timer:close() end
  end
  projects = {}
end

return M
