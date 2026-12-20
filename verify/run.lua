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
-- Exhaustive buffers are tiny, so the minimum length for whitespace-insensitive matching drops to 1.
local MIN = 1
config.setup({ storage = tmp .. "/store", keymaps = false, reattach = { ignore_whitespace = true, min_chars = MIN } })

local ALPHA = { "a", "b", "\n" }
local BOUNDS = {
  quick = { find = { 5, 3 }, matches = { 3, 2 }, relocate = { 5, 3 }, chars = 3, store = 2, reload = { 3, 4 }, moved = { 3, 3 }, loose = { 5, 3 } },
  deep = { find = { 7, 4 }, matches = { 4, 2 }, relocate = { 6, 4 }, chars = 4, store = 3, reload = { 4, 5 }, moved = { 4, 4 }, loose = { 6, 4 } },
  mutant = { find = { 4, 2 }, matches = { 2, 1 }, relocate = { 4, 2 }, chars = 2, store = 1, reload = { 2, 3 }, moved = { 2, 2 }, loose = { 4, 2 } },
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
        local want = O.expected_relocation(lines, s, old_row, MIN)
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
--     newlines, tabs, multibyte, invalid UTF-8, NUL), saving and reloading returns it unchanged,
--     except that NUL bytes are removed from comment text.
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
    vim.fn.delete(p.path, "rf")
    local thread = { id = "t", range = { 0, 0, 1, 2 }, snapshot = s, comments = { { author = "me", text = s, ts = 1 } } }
    p.files[rel] = { thread }
    p.dirty = true
    store.flush(p, true)
    store.reset_cache()
    local got = store.project(root).files[rel]
    -- Comment text loses NUL bytes on load; everything else must come back exactly.
    local want = vim.deepcopy(thread)
    want.comments[1].text = s:gsub("%z", "")
    if not vim.deep_equal(got, { want }) then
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
      vim.fn.delete(store.project(tmp .. "/e").path, "rf") -- start each scenario from an empty store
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
        local want = O.expected_attach(l1, r, snap, MIN)
        local ok = O.same(got, want)
        -- Never attached to different code: the text is the snapshot, or the snapshot with only whitespace changed.
        if ok and got and O.strip(O.text_between(l1, got)) ~= O.strip(snap) then ok = false end
        -- After re-attaching, the stored snapshot is the text now under the range, so the next load matches exactly.
        if ok and got and th.snapshot ~= O.text_between(l1, got) then ok = false end
        if not ok then
          return n, ("reload: old=%s range=%s new=%s\n    got  %s\n    want %s"):format(show(old), show(r), show(new), show(got), show(want))
        end
      end
    end
  end
  core._reset()
  return n
end

-- P7  Hostile storage files never crash the plugin. Every field of a valid thread (and each field of
--     its comments, the thread list and the file map) is replaced by every junk value; each variant is
--     loaded, attached, rendered in the sidebar and float, listed, and summarised without error, and
--     whatever survives loading satisfies the invariants the rest of the plugin relies on.
props.robust = function()
  local root = tmp .. "/r"
  vim.fn.mkdir(root, "p")
  local buf = api.nvim_create_buf(true, false)
  api.nvim_buf_set_name(buf, root .. "/f.lua")
  local junk = { vim.NIL, 0, -1, 0.5, 2 ^ 60, 1e300, "", "s", "a\nb", "a\0b", true, {}, { 1 }, { "a" }, { 1, 2, 3, 4 }, { -1, 0, 0, 0 }, { 0.5, 0, 0, 1 } }
  local function base()
    return { id = "i", range = { 0, 0, 0, 4 }, snapshot = "line", resolved = true,
      comments = { { author = "me", text = "hello", ts = 1700000000, edited = 1700000001 } } }
  end
  local variants = { { "(valid)", function() return { ["f.lua"] = { base() } } end } }
  local function add(label, build) variants[#variants + 1] = { label, build } end
  for _, f in ipairs({ "id", "range", "snapshot", "resolved", "comments" }) do
    for _, j in ipairs(junk) do
      add(f .. " = " .. show(j), function() local t = base(); t[f] = j; return { ["f.lua"] = { t } } end)
    end
  end
  for _, f in ipairs({ "author", "text", "ts", "edited" }) do
    for _, j in ipairs(junk) do
      add("comment." .. f .. " = " .. show(j), function() local t = base(); t.comments[1][f] = j; return { ["f.lua"] = { t } } end)
    end
  end
  for _, j in ipairs(junk) do
    add("thread = " .. show(j), function() return { ["f.lua"] = { j } } end)
    add("comment = " .. show(j), function() local t = base(); t.comments = { j }; return { ["f.lua"] = { t } } end)
    add("file entry = " .. show(j), function() return { ["f.lua"] = j } end)
  end
  add("duplicate ids", function() return { ["f.lua"] = { base(), base() } } end)

  local function invariant(t)
    local function int(n) return type(n) == "number" and n >= 0 and n < 2 ^ 31 and n == math.floor(n) end
    if type(t.id) ~= "string" or t.id == "" then return "id" end
    if type(t.range) ~= "table" or #t.range ~= 4 then return "range shape" end
    for i = 1, 4 do if not int(t.range[i]) then return "range[" .. i .. "]" end end
    if type(t.snapshot) ~= "string" then return "snapshot" end
    if t.resolved ~= nil and t.resolved ~= true then return "resolved" end
    if type(t.comments) ~= "table" or #t.comments == 0 then return "comments" end
    for _, c in ipairs(t.comments) do
      if type(c.author) ~= "string" or c.author:find("[%z\r\n]") then return "author" end
      if type(c.text) ~= "string" or c.text:find("%z") then return "text" end
      if not int(c.ts) then return "ts" end
    end
  end

  local old_notify, n = vim.notify, 0
  vim.notify = function() end
  local bad
  for _, v in ipairs(variants) do
    n = n + 1
    core._reset()
    local p0 = store.project(root)
    vim.fn.delete(p0.path, "rf")
    vim.fn.delete(store.legacy_path(root))
    store.reset_cache()
    vim.fn.mkdir(config.options.storage, "p")
    local f = assert(io.open(store.legacy_path(root), "w"))
    f:write(vim.json.encode({ version = 1, root = root, files = v[2]() }))
    f:close()
    store.reset_cache()
    api.nvim_buf_set_lines(buf, 0, -1, false, { "line one", "line two" })
    local seen_ids = {}
    local ok, err = pcall(function()
      local st = core.attach(buf)
      for _, t in ipairs(st.threads) do
        local why = invariant(t)
        if why then error("loaded thread violates invariant: " .. why) end
        if seen_ids[t.id] then error("duplicate id after load") end
        seen_ids[t.id] = true
      end
      api.nvim_set_current_buf(buf)
      api.nvim_win_set_cursor(0, { 1, 0 })
      core.sidebar(); vim.wait(5); core.sidebar()
      core.show()
      if api.nvim_win_get_config(0).relative ~= "" then api.nvim_win_close(0, true) end
      core.info_lines()
      core.list(); vim.cmd("silent! cclose")
      core.status(buf)
    end)
    if not ok then bad = ("robust: %s -> %s"):format(v[1], tostring(err)); break end
  end
  vim.notify = old_notify
  core._reset()
  return n, bad
end

-- P8  Renamed or moved files keep their comments. A file with no comments of its own takes over a
--     dead stored entry (path gone from disk, not open) exactly when every comment's text occurs in
--     it, with enough non-blank text to be convincing, and exactly one entry qualifies. Then each
--     comment is placed as on any reload. With the old file still on disk, or two matching dead
--     entries, nothing moves.
props.moved = function(b)
  local mv = require("remark.moved")
  local root = tmp .. "/m"
  vim.fn.mkdir(root, "p")
  local buf = api.nvim_create_buf(true, false)
  api.nvim_buf_set_name(buf, root .. "/new.lua")
  local saved, old_notify = mv.min_evidence, vim.notify
  mv.min_evidence = 1
  vim.notify = function() end
  local n, bad = 0, nil

  local function entry(r, snap)
    return { id = "t", range = { r[1], r[2], r[3], r[4] }, snapshot = snap, comments = { { author = "me", text = "c", ts = 1 } } }
  end
  local function fresh(entries)
    core._reset()
    local p = store.project(root)
    for rel, thread in pairs(entries) do p.files[rel] = { thread } end
    return p
  end

  local news = O.strings(ALPHA, b.moved[2])
  for _, old in ipairs(O.strings(ALPHA, b.moved[1])) do
    local l0 = O.lines(old)
    for _, r in ipairs(O.ranges(l0)) do
      local snap = O.text_between(l0, r)
      for _, new in ipairs(news) do
        local l1 = O.lines(new)
        local qualifies = O.nonblank(snap) >= 1 and #O.occurrences(l1, snap) >= 1
        local function check(label, p, st, expect_move)
          n = n + 1
          local moved_away = p.files["old.lua"] == nil
          if moved_away ~= expect_move then
            return ("moved[%s]: old=%s range=%s new=%s expected move=%s got move=%s"):format(label, show(old), show(r), show(new), tostring(expect_move), tostring(moved_away))
          end
          if expect_move then
            local th = st.threads[1]
            local got = th and not th.orphaned and core._live(st, th) or nil
            local want = O.expected_attach(l1, r, snap, MIN)
            if not th or not O.same(got, want) then
              return ("moved[%s]: old=%s range=%s new=%s\n    got  %s\n    want %s"):format(label, show(old), show(r), show(new), show(got), show(want))
            end
          elseif #st.threads ~= 0 then
            return ("moved[%s]: comments appeared without a move (old=%s new=%s)"):format(label, show(old), show(new))
          end
        end

        -- A: the old file is gone.
        os.remove(root .. "/old.lua")
        local p = fresh({ ["old.lua"] = entry(r, snap) })
        api.nvim_buf_set_lines(buf, 0, -1, false, l1)
        bad = check("gone", p, core.attach(buf), qualifies)
        if bad then goto done end

        -- B: the old file still exists, so this is a copy, not a rename.
        vim.fn.writefile({ "x" }, root .. "/old.lua")
        p = fresh({ ["old.lua"] = entry(r, snap) })
        api.nvim_buf_set_lines(buf, 0, -1, false, l1)
        n = n + 1
        local st = core.attach(buf)
        if p.files["old.lua"] == nil or #st.threads ~= 0 then
          bad = ("moved[copy]: comments moved although old file exists (old=%s range=%s new=%s)"):format(show(old), show(r), show(new))
          goto done
        end

        -- C: two dead entries qualify equally, so it is ambiguous.
        os.remove(root .. "/old.lua")
        p = fresh({ ["old.lua"] = entry(r, snap), ["old2.lua"] = entry(r, snap) })
        api.nvim_buf_set_lines(buf, 0, -1, false, l1)
        n = n + 1
        st = core.attach(buf)
        if p.files["old.lua"] == nil or p.files["old2.lua"] == nil or #st.threads ~= 0 then
          bad = ("moved[ambiguous]: moved despite two candidates (old=%s range=%s new=%s)"):format(show(old), show(r), show(new))
          goto done
        end
      end
    end
  end
  ::done::
  mv.min_evidence = saved
  vim.notify = old_notify
  os.remove(root .. "/old.lua")
  core._reset()
  return n, bad
end

-- P9  The three-way merge of one thread, against a spec written independently. With a base thread and
--     two diverged versions (each may add a comment, edit comment c1, and resolve), the merge holds
--     every comment from both sides exactly once, in time order; c1 has our text if we edited it,
--     else theirs if they did, else the base text; and resolved is whichever side changed it.
props.merge = function()
  local function thread(resolved, comments) return { file = "f", range = { 0, 0, 0, 1 }, snapshot = "x", resolved = resolved, comments = comments } end
  local function c(id, text, ts) return { id = id, author = "a", text = text, ts = ts } end
  local n = 0
  for _, base_resolved in ipairs({ false, true }) do
    for _, o_add in ipairs({ false, true }) do
      for _, t_add in ipairs({ false, true }) do
        for _, o_edit in ipairs({ false, true }) do
          for _, t_edit in ipairs({ false, true }) do
            for _, o_res in ipairs({ false, true }) do
              for _, t_res in ipairs({ false, true }) do
                n = n + 1
                local base = thread(base_resolved or nil, { c("c1", "base", 10) })
                local ours = thread(base.resolved, { c("c1", o_edit and "ours" or "base", 10) })
                local theirs = thread(base.resolved, { c("c1", t_edit and "theirs" or "base", 10) })
                if o_add then ours.comments[2] = c("co", "o", 30) end
                if t_add then theirs.comments[2] = c("ct", "t", 20) end
                if o_res then ours.resolved = not base.resolved or nil end
                if t_res then theirs.resolved = not base.resolved or nil end
                local got = store._merge(base, ours, theirs)

                local want_ids = { "c1" }
                if t_add then want_ids[#want_ids + 1] = "ct" end
                if o_add then want_ids[#want_ids + 1] = "co" end
                local want_text = o_edit and "ours" or (t_edit and "theirs" or "base")
                local want_res = base.resolved
                if o_res then want_res = ours.resolved elseif t_res then want_res = theirs.resolved end
                local ids = {}
                for _, x in ipairs(got.comments) do ids[#ids + 1] = x.id end
                local desc = ("base_res=%s o_add=%s t_add=%s o_edit=%s t_edit=%s o_res=%s t_res=%s"):format(tostring(base_resolved), tostring(o_add), tostring(t_add), tostring(o_edit), tostring(t_edit), tostring(o_res), tostring(t_res))
                if table.concat(ids, ",") ~= table.concat(want_ids, ",") then
                  return n, ("merge: comments [%s], want [%s] (%s)"):format(table.concat(ids, ","), table.concat(want_ids, ","), desc)
                end
                if got.comments[1].text ~= want_text then return n, ("merge: c1 text %q, want %q (%s)"):format(got.comments[1].text, want_text, desc) end
                if got.resolved ~= want_res then return n, ("merge: resolved %s, want %s (%s)"):format(tostring(got.resolved), tostring(want_res), desc) end
                if not vim.deep_equal(got.range, ours.range) or got.snapshot ~= ours.snapshot then return n, "merge: range or snapshot not ours (" .. desc .. ")" end
              end
            end
          end
        end
      end
    end
  end
  return n, nil
end

-- P10 Two Neovim instances. Both load the same project, each does one thing to a shared thread (nothing,
--     reply, resolve, delete) and may add a thread of its own, then they save in either order. A third
--     instance reads the result. No thread or comment added by either side is lost; a thread survives
--     unless it was deleted and nobody else touched it; resolving by either side sticks; and after a
--     refresh, the first instance holds exactly what is on disk.
props.instances = function()
  local root = tmp .. "/inst"
  vim.fn.mkdir(root, "p")
  local ops = { "none", "reply", "resolve", "delete" }
  local n = 0
  local old_notify = vim.notify
  vim.notify = function() end
  local function mkthread(id, text)
    return { id = id, range = { 0, 0, 0, 1 }, snapshot = "x", comments = { { id = "c" .. id, author = "a", text = text, ts = 10 } } }
  end
  local function view(p)
    local out = {}
    for rel, list in pairs(p.files) do
      for _, t in ipairs(list) do
        local ids = {}
        for _, x in ipairs(t.comments) do ids[#ids + 1] = x.id end
        table.sort(ids)
        out[t.id] = ("%s|%s|%s"):format(rel, tostring(t.resolved == true), table.concat(ids, ","))
      end
    end
    return out
  end
  local bad
  for _, a_op in ipairs(ops) do
    for _, b_op in ipairs(ops) do
      for _, a_add in ipairs({ false, true }) do
        for _, b_add in ipairs({ false, true }) do
          for _, a_first in ipairs({ true, false }) do
            n = n + 1
            local seed = store.open(root)
            vim.fn.delete(seed.path, "rf")
            seed = store.open(root)
            seed.files["f.lua"] = { mkthread("s0", "shared") }
            seed.dirty = true
            store.flush(seed)

            local A, B = store.open(root), store.open(root)
            local function apply(p, side, op, add)
              local t = p.files["f.lua"][1]
              if op == "reply" then
                t.comments[#t.comments + 1] = { id = "r" .. side, author = "a", text = "r", ts = side == "a" and 100 or 200 }
              elseif op == "resolve" then
                t.resolved = true
              elseif op == "delete" then
                table.remove(p.files["f.lua"], 1)
              end
              if add then p.files["g.lua"] = { mkthread("n" .. side, "new") } end
              p.dirty = true
            end
            apply(A, "a", a_op, a_add)
            apply(B, "b", b_op, b_add)
            if a_first then store.flush(A); store.flush(B) else store.flush(B); store.flush(A) end

            local C = store.open(root)
            local got = view(C)
            local want = {}
            local deleted = a_op == "delete" or b_op == "delete"
            local touched_by_other = (a_op == "delete" and (b_op == "reply" or b_op == "resolve")) or (b_op == "delete" and (a_op == "reply" or a_op == "resolve"))
            if not deleted or touched_by_other then
              local ids = { "cs0" }
              if a_op == "reply" then ids[#ids + 1] = "ra" end
              if b_op == "reply" then ids[#ids + 1] = "rb" end
              table.sort(ids)
              want.s0 = ("f.lua|%s|%s"):format(tostring(a_op == "resolve" or b_op == "resolve"), table.concat(ids, ","))
            end
            if a_add then want.na = "g.lua|false|cna" end
            if b_add then want.nb = "g.lua|false|cnb" end
            local desc = ("A=%s%s B=%s%s first=%s"):format(a_op, a_add and "+new" or "", b_op, b_add and "+new" or "", a_first and "A" or "B")
            local function same_view(x, y)
              for k, v in pairs(x) do if y[k] ~= v then return false end end
              for k in pairs(y) do if x[k] == nil then return false end end
              return true
            end
            if not same_view(got, want) then
              bad = ("instances: %s\n    got  %s\n    want %s"):format(desc, vim.inspect(got):gsub("%s+", " "), vim.inspect(want):gsub("%s+", " "))
              goto done
            end
            store.refresh(A, {})
            if not same_view(view(A), got) then
              bad = ("instances: after refresh the first instance differs from disk (%s)\n    has  %s\n    disk %s"):format(desc, vim.inspect(view(A)):gsub("%s+", " "), vim.inspect(got):gsub("%s+", " "))
              goto done
            end
          end
        end
      end
    end
  end
  ::done::
  vim.notify = old_notify
  return n, bad
end

-- P11 anchor.find_loose returns exactly the oracle's whitespace-insensitive occurrences (ranges that
--     start and end on non-whitespace and whose text equals the snapshot once whitespace is removed),
--     and anchor.relocate falls back to them only when there is no exact occurrence. With the option
--     off, nothing is found. Buffers and snapshots mix letters, spaces and line breaks.
props.loose = function(b)
  local alpha = { "a", "b", " ", "\n" }
  local buf = api.nvim_create_buf(false, true)
  local snaps = nonempty(O.strings(alpha, b.loose[2]))
  local n = 0
  for _, text in ipairs(O.strings(alpha, b.loose[1])) do
    local lines = O.lines(text)
    api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    for _, s in ipairs(snaps) do
      n = n + 1
      local got, want = anchor.find_loose(buf, s), O.loose_occurrences(lines, s, MIN)
      if not O.same_list(got, want) then
        return n, ("find_loose: buffer=%s snapshot=%s\n    got  %s\n    want %s"):format(show(text), show(s), show(got), show(want))
      end
      for _, old_row in ipairs({ 0, #lines - 1 }) do
        n = n + 1
        local g = anchor.relocate(buf, { snapshot = s, range = { old_row, 0, old_row, 0 } })
        local w = O.expected_relocation(lines, s, old_row, MIN)
        if not O.same(g, w) then
          return n, ("relocate with loose: buffer=%s snapshot=%s old_row=%d got=%s want=%s"):format(show(text), show(s), old_row, show(g), show(w))
        end
      end
    end
  end
  config.options.reattach.ignore_whitespace = false
  local off_ok = #anchor.find_loose(buf, "a") == 0
  config.options.reattach.ignore_whitespace = true
  n = n + 1
  if not off_ok then return n, "find_loose must return nothing when ignore_whitespace is off" end
  api.nvim_buf_delete(buf, { force = true })
  return n
end

local ORDER = { "find_all", "matches", "relocate", "end_excl", "store", "robust", "reload", "moved", "merge", "instances", "loose" }
local TITLE = {
  find_all = "find_all / snapshot match the oracle",
  matches = "matches accepts exactly valid ranges holding the text",
  relocate = "relocate: nearest unique occurrence, else orphan",
  end_excl = "end_excl lands on UTF-8 character boundaries",
  store = "persistence round-trips any text",
  robust = "corrupt or hostile storage files never crash it",
  reload = "reload: kept / relocated / orphaned, never mis-attached",
  moved = "renamed files take their comments, copies and ties don't",
  merge = "three-way merge keeps every comment, resolves per spec",
  instances = "two instances saving: nothing added is ever lost",
  loose = "whitespace-insensitive match, only when nothing exact",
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
  { "stored data is trusted without validation", { robust = 1 }, function()
    store.sanitize = function(files) return files, 0 end
    store.clean = function(t) return t end
  end },
  { "merge is last-writer-wins", { merge = 1, instances = 1 }, function()
    store._merge = function(_, ours) return ours end
  end },
  { "merge drops the other side's comments", { merge = 1, instances = 1 }, function()
    local f = store._merge
    store._merge = function(base, ours, theirs) local r = f(base, ours, theirs); r.comments = vim.deepcopy(ours.comments); return r end
  end },
  { "merge drops our own new comments", { merge = 1, instances = 1 }, function()
    local f = store._merge
    store._merge = function(base, ours, theirs) local r = f(base, ours, theirs); r.comments = vim.deepcopy(theirs.comments); return r end
  end },
  { "merge lets their text override our edit", { merge = 1 }, function()
    local f = store._merge
    store._merge = function(base, ours, theirs)
      local r = f(base, ours, theirs)
      for _, x in ipairs(r.comments) do
        for _, y in ipairs(theirs.comments) do if x.id == y.id then x.text = y.text end end
      end
      return r
    end
  end },
  { "merge ignores a resolve on the other side", { merge = 1, instances = 1 }, function()
    local f = store._merge
    store._merge = function(base, ours, theirs) local r = f(base, ours, theirs); r.resolved = ours.resolved; return r end
  end },
  { "comments move even though the old file still exists", { moved = 1 }, function()
    local anchor_ = anchor
    require("remark.moved").find_source = function(proj, rel, buf)
      for other, threads in pairs(proj.files) do
        local all = other ~= rel and #threads > 0
        for _, t in ipairs(threads) do all = all and #anchor_.find_all(buf, t.snapshot) > 0 end
        if all then return other end
      end
    end
  end },
  { "comments move on an ambiguous match", { moved = 1 }, function()
    require("remark.moved").find_source = function(proj, rel, buf)
      for other, threads in pairs(proj.files) do
        local all = other ~= rel and #threads > 0 and not vim.uv.fs_stat(proj.root .. "/" .. other)
        for _, t in ipairs(threads) do all = all and #anchor.find_all(buf, t.snapshot) > 0 end
        if all then return other end
      end
    end
  end },
  { "comments move without their text being found", { moved = 1 }, function()
    require("remark.moved").find_source = function(proj, rel)
      for other, threads in pairs(proj.files) do
        if other ~= rel and #threads > 0 and not vim.uv.fs_stat(proj.root .. "/" .. other) then return other end
      end
    end
  end },
  { "loose matching is tried before exact", { loose = 1, reload = 1 }, function()
    local f = anchor.find_all
    anchor.relocate = function(buf, t)
      local c = anchor.find_loose(buf, t.snapshot)
      if #c == 0 then c = f(buf, t.snapshot) end
      local best, bd, tie
      for _, x in ipairs(c) do
        local d = math.abs(x[1] - t.range[1])
        if not bd or d < bd then best, bd, tie = x, d, false elseif d == bd then tie = true end
      end
      return not tie and best or nil
    end
  end },
  { "loose matching also runs when exact matches tie", { loose = 1, reload = 1 }, function()
    local r = anchor.relocate
    anchor.relocate = function(buf, t)
      local got = r(buf, t)
      if got ~= nil or #anchor.find_all(buf, t.snapshot) == 0 then return got end
      local c = anchor.find_loose(buf, t.snapshot)
      return c[1]
    end
  end },
  { "loose range stops one character short", { loose = 1, reload = 1 }, function()
    local f = anchor.find_loose
    anchor.find_loose = function(buf, s)
      local r = f(buf, s)
      for _, x in ipairs(r) do if x[4] > 0 then x[4] = x[4] - 1 end end
      return r
    end
  end },
  { "loose matching ignores the minimum length", { loose = 1 }, function()
    local f = anchor.find_loose
    anchor.find_loose = function(buf, s)
      config.options.reattach.min_chars = 0
      local r = f(buf, s)
      config.options.reattach.min_chars = MIN
      return #r > 1 and { r[1] } or r
    end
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
    local originals = { find_loose = anchor.find_loose, find_all = anchor.find_all, matches = anchor.matches, relocate = anchor.relocate, end_excl = anchor.end_excl }
    local sanitize, clean, merge = store.sanitize, store.clean, store._merge
    local find_source = require("remark.moved").find_source
    for _, m in ipairs(mutants) do
      m[3]()
      local caught
      for _, r in ipairs(run(BOUNDS.mutant, m[2])) do
        if r.bad then caught = r.name; break end
      end
      for k, v in pairs(originals) do anchor[k] = v end
      store.sanitize, store.clean, store._merge = sanitize, clean, merge
      require("remark.moved").find_source = find_source
      print(("%s  %s%s"):format(caught and "KILLED " or "MISSED ", m[1], caught and ("  (caught by " .. caught .. ")") or ""))
      if not caught then failed = failed + 1 end
    end
  end

  print(failed == 0 and "\nVERIFIED within bounds" or ("\n" .. failed .. " problem(s)"))
  vim.cmd(failed == 0 and "qa!" or "cq!")
end

main()
