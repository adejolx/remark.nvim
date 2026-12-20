local api = vim.api

local M = {}

function M.snapshot(buf, r)
  return table.concat(api.nvim_buf_get_text(buf, r[1], r[2], r[3], r[4], {}), "\n")
end

function M.matches(buf, r, snap)
  local ok, s = pcall(M.snapshot, buf, r)
  return ok and s == snap
end

local function to_pos(starts, off)
  local lo, hi = 1, #starts
  while lo < hi do
    local mid = math.ceil((lo + hi) / 2)
    if starts[mid] <= off then lo = mid else hi = mid - 1 end
  end
  return lo - 1, off - starts[lo]
end

-- Every exact occurrence of `snap` in the buffer, as {sr, sc, er, ec} ranges
-- ordered by position (capped at 50). Only called when a stored range no
-- longer matches its snapshot, so the O(buffer) scan is off the hot path.
function M.find_all(buf, snap)
  local out = {}
  if snap == "" then return out end
  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local starts, off = {}, 0
  for i, l in ipairs(lines) do
    starts[i] = off
    off = off + #l + 1
  end
  local text = table.concat(lines, "\n")
  local init = 1
  while #out < 50 do
    local s, e = text:find(snap, init, true)
    if not s then break end
    local sr, sc = to_pos(starts, s - 1)
    local er, ec = to_pos(starts, e)
    out[#out + 1] = { sr, sc, er, ec }
    init = s + 1
  end
  return out
end

-- Called when a thread's stored range no longer holds its snapshot text
-- (the file changed while the buffer was closed). Return a new
-- {sr, sc, er, ec} range to re-attach the thread, or nil to orphan it.
function M.relocate(buf, thread)
  local best, best_dist, tie
  for _, c in ipairs(M.find_all(buf, thread.snapshot)) do
    local dist = math.abs(c[1] - thread.range[1])
    if not best or dist < best_dist then
      best, best_dist, tie = c, dist, false
    elseif dist == best_dist then
      tie = true
    end
  end
  return not tie and best or nil
end

return M
