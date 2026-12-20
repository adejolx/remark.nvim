-- Bounded exhaustive verification of remark.nvim's anchoring and persistence logic.
--
--   nvim --headless -u NONE --cmd "set rtp+=." -l verify/run.lua [--deep] [--no-mutants]
--
-- Every property is checked against an independent oracle (verify/oracle.lua) for EVERY input within
-- a small bound, on the real plugin code. Inputs are enumerated shortest-first, so the first
-- failure reported is a minimal counterexample. This is a proof only within the bounds (the
-- "small scope hypothesis"); see VERIFICATION.md.
local api = vim.api
local O = dofile("verify/oracle.lua")
local config = require("remark.config")
local anchor = require("remark.anchor")
local store = require("remark.store")
local core = require("remark")

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp .. "/e", "p")
config.setup({ storage = tmp .. "/store", keymaps = false })

local ALPHA = { "a", "b", "\n" }
local BOUNDS = {
  quick = { find = { 5, 3 }, matches = { 3, 2 }, relocate = { 5, 3 }, chars = 3, store = 2, reload = { 3, 4 } },
  deep = { find = { 7, 4 }, matches = { 4, 2 }, relocate = { 6, 4 }, chars = 4, store = 3, reload = { 4, 5 } },
  mutant = { find = { 4, 2 }, matches = { 2, 1 }, relocate = { 4, 2 }, chars = 2, store = 1, reload = { 2, 3 } },
}

local function show(x) return vim.inspect(x, { newline = " ", indent = "" }) end

local function nonempty(strings)
  return vim.tbl_filter(function(s) return s ~= "" end, strings)
end

-- Each property returns (cases, counterexample-or-nil).
local props = {}

-- P1  anchor.snapshot agrees with the oracle on every valid range, and anchor.find_all returns
--     exactly the oracle's occurrences (all ranges whose text equals the snapshot).
props.find_all = function(b)
  local buf = api.nvim_create_buf(false, true)
  local snaps = nonempty(O.strings(ALPHA, b.find[2]))
  local n = 0
  for _, text in ipairs(O.strings(ALPHA, b.find[1])) do
    local lines = O.lines(text)
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    for _, r in ipairs(O.ranges(lines)) do
      n = n + 1
      local got, want = anchor.snapshot(buf, r), O.text_between(lines, r)
      if got ~= want then return n, ("snapshot: buffer=%s range=%s got=%s want=%s"):format(show(text), show(r), show(got), show(want)) end
    end
    for _, s in ipairs(snaps) do
      n = n + 1
      local got, want = anchor.find_all(buf, s), O.occurrences(lines, s)
      if not O.same_list(got, want) then
        return n, ("find_all: buffer=%s snapshot=%s\n    got  %s\n    want %s"):format(show(text), show(s), show(got), show(want))
      end
    end
    n = n + 1
    if #anchor.find_all(buf, "") ~= 0 then return n, "find_all must return nothing for an empty snapshot" end
  end
  api.nvim_buf_delete(buf, { force = true })
  return n
end

-- P2  anchor.matches(buf, r, snap) is true exactly when r is a valid range holding `snap`;
--     out-of-range stored ranges (file shrank) must be rejected, never clamped.
props.matches = function(b)
  local buf = api.nvim_create_buf(false, true)
  local snaps = O.strings(ALPHA, b.matches[2])
  local n = 0
  for _, text in ipairs(O.strings(ALPHA, b.matches[1])) do
    local lines = O.lines(text)
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    local maxcol = 0
    for _, l in ipairs(lines) do maxcol = math.max(maxcol, #l) end
    for sr = 0, #lines do
      for er = 0, #lines do
        for sc = 0, maxcol + 1 do
          for ec = 0, maxcol + 1 do
            local r = { sr, sc, er, ec }
            local valid = O.valid(lines, r)
            local actual = valid and O.text_between(lines, r) or nil
            for _, s in ipairs(snaps) do
              n = n + 1
              local want = valid and actual == s
              if anchor.matches(buf, r, s) ~= want then
                return n, ("matches: buffer=%s range=%s snapshot=%s want=%s"):format(show(text), show(r), show(s), show(want))
              end
            end
          end
        end
      end
    end
  end
  api.nvim_buf_delete(buf, { force = true })
  return n
end

-- P3  anchor.relocate implements the relocation policy exactly: nearest occurrence by start row,
--     nil when there is none or when two are equally near.
props.relocate = function(b)
  local buf = api.nvim_create_buf(false, true)
  local snaps = nonempty(O.strings(ALPHA, b.relocate[2]))
  local n = 0
  for _, text in ipairs(O.strings(ALPHA, b.relocate[1])) do
    local lines = O.lines(text)
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    for _, s in ipairs(snaps) do
      for old_row = 0, #lines + 1 do
        n = n + 1
        local got = anchor.relocate(buf, { snapshot = s, range = { old_row, 0, old_row, 0 } })
        local want = O.expected_relocation(lines, s, old_row)
        if not O.same(got, want) then
          return n, ("relocate: buffer=%s snapshot=%s old_row=%d got=%s want=%s"):format(show(text), show(s), old_row, show(got), show(want))
        end
      end
    end
  end
  api.nvim_buf_delete(buf, { force = true })
  return n
end

-- P4  anchor.end_excl returns the exclusive end of the character containing the byte, for ASCII
--     and 2-, 3- and 4-byte UTF-8, including bytes in the middle of a character.
props.end_excl = function(b)
  local glyph = { a = "a", e = "é", h = "漢", s = "😀" }
  local n = 0
  for _, key in ipairs(O.strings({ "a", "e", "h", "s" }, b.chars)) do
    local chars = {}
    for i = 1, #key do chars[i] = glyph[key:sub(i, i)] end
    local line = table.concat(chars)
    for ec = 0, #line + 2 do
      n = n + 1
      local got, want = anchor.end_excl(line, ec), O.expected_end_excl(chars, ec)
      if got ~= want then return n, ("end_excl: line=%s byte=%d got=%d want=%d"):format(show(line), ec, got, want) end
    end
  end
  return n
end

-- P5  Persistence round-trip: whatever text a comment or snapshot holds (quotes, backslashes,
--     newlines, tabs, multibyte, invalid UTF-8, NUL), saving and reloading returns it unchanged.
props.store = function(b)
  local seen = {}
  local old_notify = vim.notify
  vim.notify = function(m) seen[#seen + 1] = m end
  local root, rel, n = tmp .. "/proj", "f.lua", 0
  local alphabet = { "a", "\n", '"', "\\", "é", "\t", "\255", "\0" }
  local bad
  for _, s in ipairs(O.strings(alphabet, b.store)) do
    n = n + 1
    store.reset_cache()
    local p = store.project(root)
    os.remove(p.path)
    local thread = { id = "t", range = { 0, 0, 1, 2 }, snapshot = s, resolved = false, comments = { { author = s, text = s, ts = 1 } } }
    p.files[rel] = { thread }
    p.dirty = true
    store.flush(p, true)
    store.reset_cache()
    local got = store.project(root).files[rel]
    if not vim.deep_equal(got, { thread }) then
      bad = ("store: text=%s did not survive save+load (got %s)%s"):format(show(s), show(got), #seen > 0 and (" notify: " .. seen[#seen]) or "")
      break
    end
  end
  vim.notify = old_notify
  store.reset_cache()
  return n, bad
end

-- P6  Full reload spec, through the real code path (add -> save to disk -> file changes while
--     closed -> attach). For every old buffer, every range, and every new buffer: a thread is
--     either kept where it was (range still valid and still holds its text), moved to the nearest
--     unique occurrence, or orphaned. It is never attached to text that differs from its snapshot.
props.reload = function(b)
  local buf = api.nvim_create_buf(true, false)
  api.nvim_buf_set_name(buf, tmp .. "/e/f.lua")
  local news, n = O.strings(ALPHA, b.reload[2]), 0
  for _, old in ipairs(O.strings(ALPHA, b.reload[1])) do
    local l0 = O.lines(old)
    for _, r in ipairs(O.ranges(l0)) do
      core._reset()
      os.remove(store.project(tmp .. "/e").path) -- start each scenario from an empty store
      store.reset_cache()
      api.nvim_buf_set_lines(buf, 0, -1, false, l0)
      core.add(buf, r, "c")
      store.flush_all()
      local snap = O.text_between(l0, r)
      for _, new in ipairs(news) do
        core._reset()
        local l1 = O.lines(new)
        api.nvim_buf_set_lines(buf, 0, -1, false, l1)
        local st = core.attach(buf)
        local th = st and st.threads[1]
        n = n + 1
        if not th then return n, ("reload: thread lost (old=%s range=%s new=%s)"):format(show(old), show(r), show(new)) end
        local got = (not th.orphaned) and core._live(st, th) or nil
        local want = O.expected_attach(l1, r, snap)
        local ok = O.same(got, want)
        if ok and got and O.text_between(l1, got) ~= snap then ok = false end
        if not ok then
          return n, ("reload: old=%s range=%s new=%s\n    got  %s\n    want %s"):format(show(old), show(r), show(new), show(got), show(want))
        end
      end
    end
  end
  core._reset()
  return n
end

local ORDER = { "find_all", "matches", "relocate", "end_excl", "store", "reload" }
local TITLE = {
  find_all = "find_all / snapshot match the oracle",
  matches = "matches accepts exactly valid ranges holding the text",
  relocate = "relocate: nearest unique occurrence, else orphan",
  end_excl = "end_excl lands on UTF-8 character boundaries",
  store = "persistence round-trips any text",
  reload = "reload: kept / relocated / orphaned, never mis-attached",
}

local function run(bounds, only)
  local results = {}
  for _, name in ipairs(ORDER) do
    if not only or only[name] then
      local t0 = vim.uv.hrtime()
      local ok, cases, bad = pcall(props[name], bounds)
      if not ok then cases, bad = 0, "error: " .. tostring(cases) end
      results[#results + 1] = { name = name, cases = cases, bad = bad, secs = (vim.uv.hrtime() - t0) / 1e9 }
    end
  end
  return results
end

-- Mutants: deliberately broken versions of the code. A useful suite must fail on every one.
local mutants = {
  { "find_all drops its last match", { find_all = 1, relocate = 1, reload = 1 }, function()
    local f = anchor.find_all
    anchor.find_all = function(buf, s) local r = f(buf, s); r[#r] = nil; return r end
  end },
  { "find_all end column off by one", { find_all = 1, relocate = 1, reload = 1 }, function()
    local f = anchor.find_all
    anchor.find_all = function(buf, s)
      local r = f(buf, s)
      for _, x in ipairs(r) do x[4] = x[4] + 1 end
      return r
    end
  end },
  { "relocate picks the first match on a tie", { relocate = 1, reload = 1 }, function()
    anchor.relocate = function(buf, t)
      local best, bd
      for _, c in ipairs(anchor.find_all(buf, t.snapshot)) do
        local d = math.abs(c[1] - t.range[1])
        if not bd or d < bd then best, bd = c, d end
      end
      return best
    end
  end },
  { "relocate picks the farthest match", { relocate = 1, reload = 1 }, function()
    anchor.relocate = function(buf, t)
      local best, bd
      for _, c in ipairs(anchor.find_all(buf, t.snapshot)) do
        local d = math.abs(c[1] - t.range[1])
        if not bd or d > bd then best, bd = c, d end
      end
      return best
    end
  end },
  { "matches never rejects (always attaches)", { matches = 1, reload = 1 }, function()
    anchor.matches = function() return true end
  end },
  { "matches ignores the snapshot text", { matches = 1, reload = 1 }, function()
    local f = anchor.matches
    anchor.matches = function(buf, r) return f(buf, r, anchor.snapshot(buf, r)) end
  end },
  { "end_excl ignores multibyte characters", { end_excl = 1 }, function()
    anchor.end_excl = function(line, ec)
      if #line == 0 then return 0 end
      return math.min(ec, #line - 1) + 1
    end
  end },
}

local function main()
  local deep = vim.tbl_contains(_G.arg or {}, "--deep")
  local skip_mutants = vim.tbl_contains(_G.arg or {}, "--no-mutants")
  local failed = 0

  print(("== remark.nvim verification (%s bounds) =="):format(deep and "deep" or "quick"))
  for _, r in ipairs(run(deep and BOUNDS.deep or BOUNDS.quick)) do
    print(("%s  %-58s %9d cases  %5.1fs"):format(r.bad and "FAIL" or "PASS", TITLE[r.name], r.cases, r.secs))
    if r.bad then
      failed = failed + 1
      print("      counterexample: " .. r.bad)
    end
  end

  if not skip_mutants and failed == 0 then
    print("\n== mutation check: each broken variant must be caught ==")
    local originals = { find_all = anchor.find_all, matches = anchor.matches, relocate = anchor.relocate, end_excl = anchor.end_excl }
    for _, m in ipairs(mutants) do
      m[3]()
      local caught
      for _, r in ipairs(run(BOUNDS.mutant, m[2])) do
        if r.bad then caught = r.name; break end
      end
      for k, v in pairs(originals) do anchor[k] = v end
      print(("%s  %s%s"):format(caught and "KILLED " or "MISSED ", m[1], caught and ("  (caught by " .. caught .. ")") or ""))
      if not caught then failed = failed + 1 end
    end
  end

  print(failed == 0 and "\nVERIFIED within bounds" or ("\n" .. failed .. " problem(s)"))
  vim.cmd(failed == 0 and "qa!" or "cq!")
end

main()
