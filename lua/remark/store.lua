local uv = vim.uv
local config = require("remark.config")

local M = {}
local projects = {}

local function path_for(root)
  return ("%s/%s.json"):format(config.options.storage, vim.fn.sha256(root):sub(1, 16))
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
    if ok and type(data) == "table" and type(data.files) == "table" then p.files = data.files end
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
    vim.notify("Remark: failed to encode comments: " .. tostring(json), vim.log.levels.ERROR)
    return nil
  end
  return json
end

function M.flush(p, sync)
  if not p.dirty then return end
  p.dirty = false
  local json = encode(p)
  if not json then return end
  vim.fn.mkdir(config.options.storage, "p")
  local tmp = p.path .. ".tmp"
  if sync then
    local fd = io.open(tmp, "w")
    if not fd then return end
    fd:write(json)
    fd:close()
    uv.fs_rename(tmp, p.path)
    return
  end
  uv.fs_open(tmp, "w", 420, function(err, fd)
    if err or not fd then return end
    uv.fs_write(fd, json, 0, function()
      uv.fs_close(fd, function() uv.fs_rename(tmp, p.path, function() end) end)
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
    for _, t in ipairs(threads) do
      n = n + 1
      if t.orphaned then orphaned = orphaned + 1 end
    end
  end
  return n, orphaned
end

--- Thread counts for a loaded project: threads, orphaned.
function M.counts(p) return count(p.files) end

--- Every project file on disk: { path, root, threads, orphaned, bytes }. Reads and decodes each file.
function M.scan()
  local out = {}
  for _, path in ipairs(vim.fn.glob(M.dir() .. "/*.json", false, true)) do
    local fd = io.open(path, "r")
    if fd then
      local raw = fd:read("*a")
      fd:close()
      local ok, data = pcall(vim.json.decode, raw, { luanil = { object = true, array = true } })
      if ok and type(data) == "table" and type(data.files) == "table" then
        local n, orphaned = count(data.files)
        out[#out + 1] = { path = path, root = data.root or "?", threads = n, orphaned = orphaned, bytes = #raw }
      else
        out[#out + 1] = { path = path, root = nil, threads = 0, orphaned = 0, bytes = #raw }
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
