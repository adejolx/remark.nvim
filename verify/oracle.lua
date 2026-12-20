-- Reference ("oracle") implementations of what remark.nvim's anchoring is specified to do.
-- Deliberately naive and written differently from the plugin: they work on (row, col) ranges
-- directly instead of byte offsets in a joined string.
local O = {}

function O.lines(text) return vim.split(text, "\n", { plain = true }) end

--- All strings over `alphabet` (a list of strings) of length 0..maxlen, shortest first.
function O.strings(alphabet, maxlen)
  local out, frontier = { "" }, { "" }
  for _ = 1, maxlen do
    local nxt = {}
    for _, s in ipairs(frontier) do
      for _, ch in ipairs(alphabet) do nxt[#nxt + 1] = s .. ch end
    end
    vim.list_extend(out, nxt)
    frontier = nxt
  end
  return out
end

--- Text of range r = {sr, sc, er, ec} (0-based, end-exclusive). Requires O.valid(lines, r).
function O.text_between(lines, r)
  local sr, sc, er, ec = r[1], r[2], r[3], r[4]
  if sr == er then return lines[sr + 1]:sub(sc + 1, ec) end
  local out = { lines[sr + 1]:sub(sc + 1) }
  for row = sr + 1, er - 1 do out[#out + 1] = lines[row + 1] end
  out[#out + 1] = lines[er + 1]:sub(1, ec)
  return table.concat(out, "\n")
end

function O.valid(lines, r)
  local sr, sc, er, ec = r[1], r[2], r[3], r[4]
  if sr < 0 or er >= #lines or sr > er then return false end
  if sc < 0 or sc > #lines[sr + 1] or ec < 0 or ec > #lines[er + 1] then return false end
  return sr < er or sc <= ec
end

--- Every valid range in the buffer, ordered by (sr, sc, er, ec).
function O.ranges(lines)
  local out = {}
  for sr = 0, #lines - 1 do
    for sc = 0, #lines[sr + 1] do
      for er = sr, #lines - 1 do
        for ec = 0, #lines[er + 1] do
          local r = { sr, sc, er, ec }
          if O.valid(lines, r) then out[#out + 1] = r end
        end
      end
    end
  end
  return out
end

--- Every range whose text is exactly `snap`. An empty snapshot never counts as an occurrence.
function O.occurrences(lines, snap)
  local out = {}
  if snap == "" then return out end
  for _, r in ipairs(O.ranges(lines)) do
    if O.text_between(lines, r) == snap then out[#out + 1] = r end
  end
  return out
end

local function is_ws(c) return c == " " or c == "\t" or c == "\r" or c == "\n" end

--- `text` without any whitespace (space, tab, CR, line break).
function O.strip(text)
  local out = {}
  for i = 1, #text do
    local c = text:sub(i, i)
    if not is_ws(c) then out[#out + 1] = c end
  end
  return table.concat(out)
end

--- Whitespace-insensitive occurrences: every range that begins and ends on a non-whitespace
--- character and whose text, with whitespace removed, equals `snap` with whitespace removed. Nothing
--- counts when that text is empty or shorter than `min` characters.
function O.loose_occurrences(lines, snap, min)
  local out, want = {}, O.strip(snap)
  if #want == 0 or #want < min then return out end
  for _, r in ipairs(O.ranges(lines)) do
    local text = O.text_between(lines, r)
    if #text > 0 and not is_ws(text:sub(1, 1)) and not is_ws(text:sub(-1)) and O.strip(text) == want then out[#out + 1] = r end
  end
  return out
end

--- SPEC for relocation: among the exact occurrences, or, when there are none, the whitespace-
--- insensitive ones, the one whose start row is nearest `old_row`; nil when there is none or when two
--- or more are equally near (never guess). `min` is the whitespace-insensitive length threshold.
function O.expected_relocation(lines, snap, old_row, min)
  local occ = O.occurrences(lines, snap)
  if #occ == 0 and min then occ = O.loose_occurrences(lines, snap, min) end
  if #occ == 0 then return nil end
  local best = math.huge
  for _, r in ipairs(occ) do best = math.min(best, math.abs(r[1] - old_row)) end
  local hits = {}
  for _, r in ipairs(occ) do
    if math.abs(r[1] - old_row) == best then hits[#hits + 1] = r end
  end
  if #hits ~= 1 then return nil end
  return hits[1]
end

--- SPEC for re-attaching a stored thread {range = r, snapshot = snap} to a buffer:
--- keep the stored range if it is still valid and still holds the snapshot; otherwise relocate.
function O.expected_attach(lines, r, snap, min)
  if O.valid(lines, r) and O.text_between(lines, r) == snap then return r end
  return O.expected_relocation(lines, snap, r[1], min)
end

--- Count of non-blank characters (independent of the plugin's own counting).
function O.nonblank(text)
  local n = 0
  for i = 1, #text do
    local c = text:sub(i, i)
    if c ~= " " and c ~= "\t" and c ~= "\n" and c ~= "\r" then n = n + 1 end
  end
  return n
end

function O.same(a, b)
  if a == nil or b == nil then return a == b end
  return a[1] == b[1] and a[2] == b[2] and a[3] == b[3] and a[4] == b[4]
end

function O.same_list(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do
    if not O.same(a[i], b[i]) then return false end
  end
  return true
end

--- Characters as { text, ... } -> line plus the exclusive end offset of each character.
function O.build_line(chars)
  local line, ends = "", {}
  for _, c in ipairs(chars) do
    line = line .. c
    ends[#ends + 1] = #line
  end
  return line, ends
end

--- SPEC for end_excl: the exclusive end of the character containing byte `ec`; the last
--- character if `ec` is past the end; 0 for an empty line.
function O.expected_end_excl(chars, ec)
  local line, ends = O.build_line(chars)
  if #line == 0 then return 0 end
  for _, e in ipairs(ends) do
    if ec < e then return e end
  end
  return ends[#ends]
end

return O
