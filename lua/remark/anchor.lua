local api = vim.api
local config = require("remark.config")

local M = {}

function M.snapshot(buf, r)
  return table.concat(api.nvim_buf_get_text(buf, r[1], r[2], r[3], r[4], {}), "\n")
end

-- True only if `r` lies inside the buffer and holds `snap`. Bounds are checked explicitly because
-- nvim_buf_get_text clamps out-of-range columns instead of failing, which would let a stale range
-- pass (found by verify/run.lua).
function M.matches(buf, r, snap)
  local sr, sc, er, ec = r[1], r[2], r[3], r[4]
  if sr < 0 or sr > er or sc < 0 or ec < 0 or er >= api.nvim_buf_line_count(buf) then return false end
  local first = api.nvim_buf_get_lines(buf, sr, sr + 1, false)[1]
  local last = sr == er and first or api.nvim_buf_get_lines(buf, er, er + 1, false)[1]
  if sc > #first or ec > #last or (sr == er and sc > ec) then return false end
  return M.snapshot(buf, r) == snap
end

-- Exclusive end byte offset of the character that contains byte `ec` (0-based) in `line`.
-- Clamps to the last character; an empty line gives 0.
function M.end_excl(line, ec)
  if #line == 0 then return 0 end
  ec = math.min(ec, #line - 1)
  return ec + 1 + vim.str_utf_end(line, ec + 1)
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

-- Where each non-whitespace run starts, so a position in the whitespace-free text can be turned back
-- into a position in the buffer: pieces[i] = { offset in the flat text, offset in the joined buffer }.
local function flat_to_text(pieces, f)
  local lo, hi = 1, #pieces
  while lo < hi do
    local mid = math.ceil((lo + hi) / 2)
    if pieces[mid][1] <= f then lo = mid else hi = mid - 1 end
  end
  return pieces[lo][2] + f - pieces[lo][1]
end

local MAX_LOOSE_BYTES = 4 * 1024 * 1024

-- Every place where the text of `snap` appears when whitespace (spaces, tabs, line breaks) is ignored,
-- as {sr, sc, er, ec} ranges that start and end on a non-whitespace character, ordered by position
-- (capped at 50). Used only when there is no exact occurrence.
function M.find_loose(buf, snap)
  local out = {}
  local opt = config.options.reattach
  if not opt or not opt.ignore_whitespace then return out end
  local want = snap:gsub("[ \t\r\n]", "")
  if #want == 0 or #want < (opt.min_chars or 1) then return out end

  local lines = api.nvim_buf_get_lines(buf, 0, -1, false)
  local starts, pieces, flat, off, foff = {}, {}, {}, 0, 0
  for i, l in ipairs(lines) do
    starts[i] = off
    for s, word in l:gmatch("()([^ \t\r]+)") do
      pieces[#pieces + 1] = { foff, off + s - 1 }
      flat[#flat + 1] = word
      foff = foff + #word
    end
    off = off + #l + 1
  end
  if off > MAX_LOOSE_BYTES or #pieces == 0 then return out end

  local text, init = table.concat(flat), 1
  while #out < 50 do
    local s, e = text:find(want, init, true)
    if not s then break end
    local sr, sc = to_pos(starts, flat_to_text(pieces, s - 1))
    local er, ec = to_pos(starts, flat_to_text(pieces, e - 1) + 1)
    out[#out + 1] = { sr, sc, er, ec }
    init = s + 1
  end
  return out
end

-- Called when a thread's stored range no longer holds its snapshot text
-- (the file changed while the buffer was closed). Return a new
-- {sr, sc, er, ec} range to re-attach the thread, or nil to orphan it.
-- Exact occurrences are preferred; only when there are none is whitespace ignored.
function M.relocate(buf, thread)
  local candidates = M.find_all(buf, thread.snapshot)
  if #candidates == 0 then candidates = M.find_loose(buf, thread.snapshot) end
  local best, best_dist, tie
  for _, c in ipairs(candidates) do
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
