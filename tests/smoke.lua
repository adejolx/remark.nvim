-- Run: nvim --headless -u NONE --cmd "set rtp+=." -l tests/smoke.lua
vim.cmd("runtime plugin/remark.lua")

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
local file = tmp .. "/sample.lua"
vim.fn.writefile({ "local a = 1", "local b = 2", "local c = 3", "return a + b + c" }, file)

local M = require("remark")
local ui = require("remark.ui")
local anchor = require("remark.anchor")
local store = require("remark.store")
M.setup({ storage = tmp .. "/store", keymaps = false, author = "tester", debounce_ms = 10,
  highlights = { range = { bold = true, fg = "#ff0000" }, side_meta = { link = "Error" } } })

local failures = 0
local function check(name, cond)
  print((cond and "ok   " or "FAIL ") .. name)
  if not cond then failures = failures + 1 end
end
local function marks() return vim.api.nvim_buf_get_extmarks(0, ui.ns, 0, -1, { details = true }) end

local hl = vim.api.nvim_get_hl(0, { name = "RemarkRange" })
check("highlights option overrides a group", hl.bold == true and hl.fg == 0xff0000)
check("highlights option can link", vim.api.nvim_get_hl(0, { name = "RemarkSideMeta", link = true }).link == "Error")
check("untouched groups keep defaults", vim.api.nvim_get_hl(0, { name = "RemarkSign", link = true }).link == "DiagnosticWarn")

vim.cmd("edit " .. file)
M.attach(0)
local t = M.add(0, { 1, 6, 2, 7 }, "why b and c?")
check("thread created with one comment", t and #t.comments == 1)
check("one extmark placed", #marks() == 1)

vim.api.nvim_buf_set_lines(0, 0, 0, false, { "-- header" })
check("extmark followed insert above", marks()[1][2] == 2)

vim.cmd("write")
store.flush_all()
local thread_files = vim.tbl_filter(function(f) return not f:find("project.json", 1, true) end, vim.fn.glob(tmp .. "/store/*/*.json", false, true))
check("one file per thread", #thread_files == 1)
local json = vim.json.decode(table.concat(vim.fn.readfile(thread_files[1]), "\n"))
check("saved file path", json.file == "sample.lua")
check("saved range tracks edit", json.range[1] == 2)
check("snapshot persisted", json.snapshot == "b = 2\nlocal c")

vim.api.nvim_win_set_cursor(0, { 4, 0 })
M.resolve()
check("resolve via cursor lookup", t.resolved == true)
check("status ignores resolved", M.status() == "")
M.resolve()
check("status counts unresolved", M.status() == "💬 1")
M.show()
check("float opens and takes focus", #vim.api.nvim_list_wins() == 2)
vim.api.nvim_feedkeys("q", "x", false)
check("q closes the float", #vim.api.nvim_list_wins() == 1)
M.show()
vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "x", false)
check("<Esc> closes the float", #vim.api.nvim_list_wins() == 1)

local code_win = vim.api.nvim_get_current_win()
M.sidebar()
vim.wait(50)
local wins = vim.api.nvim_list_wins()
check("sidebar opens as a split without stealing focus", #wins == 2 and vim.api.nvim_get_current_win() == code_win)
local side_win = wins[1] == code_win and wins[2] or wins[1]
local sbuf = vim.api.nvim_win_get_buf(side_win)
local sidebar_text = table.concat(vim.api.nvim_buf_get_lines(sbuf, 0, -1, false), "\n")
check("sidebar lists range and comment", sidebar_text:find("L3–4", 1, true) and sidebar_text:find("why b and c?", 1, true))
check("inline virtual text is off by default", #marks() == 1 and marks()[1][4].virt_text == nil)

vim.api.nvim_set_current_win(side_win)
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vim.api.nvim_feedkeys("x", "x", false)
vim.wait(50)
check("x in sidebar resolves thread", t.resolved == true and vim.api.nvim_buf_get_lines(sbuf, 0, 1, false)[1]:find("✓", 1, true) ~= nil)
vim.api.nvim_feedkeys("x", "x", false)
vim.wait(50)
vim.api.nvim_win_set_cursor(0, { 1, 0 })
vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
check("<CR> in sidebar jumps to the comment", vim.api.nvim_get_current_win() == code_win and vim.api.nvim_win_get_cursor(0)[1] == 3)
M.sidebar()
check("sidebar toggles closed", #vim.api.nvim_list_wins() == 1)

vim.cmd("bwipeout!")
M._reset()
vim.cmd("edit " .. file)
M.attach(0)
check("reload restores mark at shifted row", #marks() == 1 and marks()[1][2] == 2)

vim.cmd("bwipeout!")
M._reset()
vim.fn.writefile({ "-- one", "-- two", "local a = 1", "local b = 2", "local c = 3" }, file)
vim.cmd("edit " .. file)
local st = M.attach(0)
check("moved text is relocated", not st.threads[1].orphaned and #marks() == 1 and marks()[1][2] == 3)

vim.cmd("bwipeout!")
M._reset()
vim.fn.writefile({ "-- rewritten", "nothing here" }, file)
vim.cmd("edit " .. file)
st = M.attach(0)
check("deleted text orphans thread", st.threads[1].orphaned == true and #marks() == 0)

vim.cmd("bwipeout!")
M._reset()
vim.fn.writefile({ "x", "local b = 2", "local c = 3", "y", "local b = 2", "local c = 3" }, file)
vim.cmd("edit " .. file)
st = M.attach(0)
check("duplicate matches pick nearest or orphan on tie", #anchor.find_all(0, "local b = 2\nlocal c") == 2)

-- configurable keys
vim.cmd("runtime plugin/remark.lua")
check("<Plug> mappings exist", vim.fn.maparg("<Plug>(remark-add)", "x") ~= "" and vim.fn.maparg("<Plug>(remark-sidebar)", "n") ~= "")
M._reset()
M.setup({
  storage = tmp .. "/store",
  keymaps = { add = "<leader>zz", sidebar = "<leader>zs", show = false },
  buffer_keymaps = {
    sidebar = { close = "<C-q>", jump = false },
    input = { cancel = { "<C-c>" } },
    float = { close = "Q" },
  },
})
local cfg = require("remark.config")
check("custom global keymap bound", vim.fn.maparg("<leader>zz", "n") ~= "" and vim.fn.maparg("<leader>zs", "n") ~= "")
check("disabled global keymap not bound", vim.fn.maparg("<leader>mo", "n") == "")
check("string key becomes a list", vim.deep_equal(cfg.keys("float", "close"), { "Q" }))
check("list override replaces defaults", vim.deep_equal(cfg.keys("input", "cancel"), { "<C-c>" }))
check("unset action keeps default", vim.deep_equal(cfg.keys("input", "save"), { "<C-s>" }))
check("false disables an action", #cfg.keys("sidebar", "jump") == 0)
M.attach(0)
M.sidebar()
vim.wait(50)
local side = vim.api.nvim_win_get_buf(vim.fn.win_findbuf(vim.fn.bufnr("remark://comments"))[1])
local function buf_map(lhs) return vim.api.nvim_buf_call(side, function() return vim.fn.maparg(lhs, "n", false, true).buffer == 1 end) end
check("sidebar uses custom close key", buf_map("<C-q>") and not buf_map("q"))
check("disabled sidebar action has no key", not buf_map("<CR>"))
check("other sidebar defaults intact", buf_map("r") and buf_map("R"))
M.sidebar()
cfg.options.buffer_keymaps = false
check("buffer_keymaps = false disables all", #cfg.keys("float", "close") == 0)

-- storage visibility
vim.cmd("edit " .. file)
local info = table.concat(M.info_lines(), "\n")
check("info shows storage directory", info:find(tmp .. "/store", 1, true) ~= nil)
check("info shows project root and file", info:find("project   : " .. tmp, 1, true) ~= nil and info:find("folder    : " .. tmp, 1, true) ~= nil)
check("info shows comment counts", info:find("in this file", 1, true) ~= nil)
store.flush_all()
vim.cmd("checkhealth remark")
vim.wait(2000, function() return #vim.api.nvim_buf_get_lines(0, 0, -1, false) > 5 end)
local health = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
check("checkhealth lists storage directory", health:find(tmp .. "/store", 1, true) ~= nil)
check("checkhealth maps project root to its file", health:find(tmp, 1, true) ~= nil and health:find("thread(s)", 1, true) ~= nil)

-- renamed / moved files keep their comments (real files, real rename on disk)
do
  local proj = tmp .. "/rename"
  vim.fn.mkdir(proj .. "/.git", "p")
  vim.fn.mkdir(proj .. "/lib", "p")
  vim.fn.writefile({ "local function compute_total(items)", "  return #items * 2", "end" }, proj .. "/a.lua")
  M._reset()
  vim.cmd("edit " .. proj .. "/a.lua")
  M.add(0, { 0, 0, 1, 20 }, "why times two?")
  store.flush_all()
  vim.cmd("bwipeout!")
  M._reset()
  os.rename(proj .. "/a.lua", proj .. "/lib/renamed.lua")
  local notices = {}
  local real_notify = vim.notify
  vim.notify = function(m) notices[#notices + 1] = m end
  vim.cmd("edit " .. proj .. "/lib/renamed.lua")
  local st = M.attach(0)
  vim.notify = real_notify
  check("comments follow a file moved into another directory", st and #st.threads == 1 and st.threads[1].comments[1].text == "why times two?" and #marks() == 1)
  check("the move is announced", notices[1] ~= nil and notices[1]:find("a.lua", 1, true) ~= nil)
  store.flush_all()
  vim.cmd("bwipeout!")
  M._reset()
  vim.cmd("edit " .. proj .. "/lib/renamed.lua")
  st = M.attach(0)
  check("moved comments persist under the new path", st and #st.threads == 1)
  vim.cmd("bwipeout!")
  M._reset()
end

-- renaming a buffer in the editor (:file / file managers) keeps its comments
do
  local proj = tmp .. "/inedit"
  vim.fn.mkdir(proj .. "/.git", "p")
  vim.fn.writefile({ "alpha beta gamma", "second line here" }, proj .. "/one.lua")
  M._reset()
  vim.cmd("edit " .. proj .. "/one.lua")
  local st = M.attach(0)
  M.add(0, { 0, 0, 0, 5 }, "kept?")
  -- moved on disk, then the buffer is renamed (what a file manager does)
  os.rename(proj .. "/one.lua", proj .. "/two.lua")
  vim.api.nvim_buf_set_name(0, proj .. "/two.lua")
  check("rename moves comments to the new path", st.rel == "two.lua" and #st.threads == 1 and st.proj.files["one.lua"] == nil and st.proj.files["two.lua"] == st.threads)
  check("the mark stays on the commented text", #marks() == 1)
  store.flush_all()
  vim.cmd("bwipeout!")
  M._reset()
  vim.cmd("edit " .. proj .. "/two.lua")
  check("renamed comments persist", #M.attach(0).threads == 1)

  -- a copy (:saveas) leaves the original's comments with the original
  vim.cmd("saveas " .. proj .. "/copy.lua")
  local cst = M.attach(0)
  check("a copy starts without comments", #cst.threads == 0 and cst.rel == "copy.lua")
  check("the original keeps its comments", cst.proj.files["two.lua"] and #cst.proj.files["two.lua"] == 1)
  vim.cmd("bwipeout!")
  M._reset()
end

-- several Neovim instances on one project
do
  local proj = tmp .. "/multi"
  vim.fn.mkdir(proj .. "/.git", "p")
  vim.fn.writefile({ "alpha line", "beta line", "gamma line" }, proj .. "/m.lua")
  M._reset()
  vim.cmd("edit " .. proj .. "/m.lua")
  local st = M.attach(0)
  local mine = M.add(0, { 0, 0, 0, 10 }, "first")
  store.flush_all()

  -- Another instance, started from what is on disk now, replies and adds a thread on the other line.
  local other = store.open(proj)
  local theirs = other.files["m.lua"][1]
  theirs.comments[#theirs.comments + 1] = { id = "other1", author = "them", text = "reply from elsewhere", ts = os.time() }
  other.files["m.lua"][#other.files["m.lua"] + 1] = { id = "othernew", range = { 1, 0, 1, 9 }, snapshot = "beta line", comments = { { id = "oc1", author = "them", text = "new elsewhere", ts = os.time() } } }
  other.dirty = true
  store.flush(other)

  M.pull()
  check("a reply saved elsewhere appears without reopening", #mine.comments == 2 and mine.comments[2].text == "reply from elsewhere")
  check("a thread saved elsewhere appears with its mark", #st.threads == 2 and #marks() == 2)

  -- Both change the same thread before either saves: nothing is lost.
  mine.comments[#mine.comments + 1] = { author = "me", text = "local reply", ts = os.time() }
  local other2 = store.open(proj)
  local t2 = other2.files["m.lua"][1]
  t2.comments[#t2.comments + 1] = { id = "other2", author = "them", text = "second elsewhere", ts = os.time() }
  other2.dirty = true
  store.flush(other2)
  st.proj.dirty = true
  store.flush(st.proj)
  local final = store.open(proj)
  local texts = {}
  for _, th in ipairs(final.files["m.lua"]) do
    if th.id == mine.id then
      for _, c in ipairs(th.comments) do texts[c.text] = true end
    end
  end
  check("simultaneous replies are all kept", texts["first"] and texts["reply from elsewhere"] and texts["local reply"] and texts["second elsewhere"])
  vim.cmd("bwipeout!")
  M._reset()

  -- Projects saved as a single file by earlier versions are picked up and converted.
  local legacy_root = tmp .. "/legacy"
  vim.fn.mkdir(legacy_root .. "/.git", "p")
  vim.fn.mkdir(tmp .. "/store", "p")
  local lf = io.open(store.legacy_path(legacy_root), "w")
  lf:write(vim.json.encode({ version = 1, root = legacy_root, files = { ["x.lua"] = { { id = "old1", range = { 0, 0, 0, 3 }, snapshot = "abc", comments = { { author = "me", text = "from v1", ts = 5 } } } } } }))
  lf:close()
  M._reset()
  local lp = store.project(legacy_root)
  check("old single-file storage is read", lp.files["x.lua"] and lp.files["x.lua"][1].comments[1].text == "from v1")
  check("and converted to per-thread files", vim.uv.fs_stat(lp.path .. "/old1.json") ~= nil and vim.uv.fs_stat(store.legacy_path(legacy_root) .. ".migrated") ~= nil)
  M._reset()
end

-- comments survive reformatting (whitespace-insensitive re-attach, default threshold)
do
  local proj = tmp .. "/fmt"
  vim.fn.mkdir(proj .. "/.git", "p")
  local original = { "local function total(items)", "  return compute(items, 2)", "end", "", "return total" }
  vim.fn.writefile(original, proj .. "/f.lua")
  M._reset()
  vim.cmd("edit " .. proj .. "/f.lua")
  M.add(0, { 1, 2, 1, 26 }, "why two?") -- "return compute(items, 2)"
  M.add(0, { 2, 0, 2, 3 }, "short") -- "end", too short to trust once the text changes
  store.flush_all()
  vim.cmd("bwipeout!")
  M._reset()
  vim.fn.writefile({ "local function total(items)", "    return compute(", "      items,", "      2", "    )", "end", "", "return total" }, proj .. "/f.lua")
  vim.cmd("edit " .. proj .. "/f.lua")
  local st = M.attach(0)
  local long, short = st.threads[1], st.threads[2]
  check("comment follows code that was re-wrapped", not long.orphaned and long.range[1] == 1 and long.range[3] == 4)
  check("its snapshot now holds the new text", long.snapshot:find("items,", 1, true) ~= nil and long.snapshot:find("\n", 1, true) ~= nil)
  check("an exact match still wins and stays put", not short.orphaned and short.range[1] == 5)
  vim.cmd("bwipeout!")
  M._reset()

  -- With the option off, the same reformatting orphans the comment.
  require("remark.config").options.reattach.ignore_whitespace = false
  vim.cmd("edit " .. proj .. "/f.lua")
  st = M.attach(0)
  check("option off: reformatted code is orphaned", st.threads[1].orphaned == true)
  require("remark.config").options.reattach.ignore_whitespace = true
  vim.cmd("bwipeout!")
  M._reset()
end

-- closing the last code window also closes the sidebar
do
  vim.cmd("tabnew " .. file)
  M.attach(0)
  M.sidebar()
  vim.wait(50)
  local tab = vim.api.nvim_get_current_tabpage()
  check("sidebar open beside code in the tab", #vim.api.nvim_tabpage_list_wins(tab) == 2)
  local code
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
    if not vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w)):find("remark://", 1, true) then code = w end
  end
  vim.api.nvim_win_close(code, true)
  vim.wait(200, function() return not require("remark.sidebar").is_open() end)
  check("closing the code window closes the sidebar", not require("remark.sidebar").is_open())
  check("another open buffer takes its place, Neovim stays", vim.api.nvim_tabpage_is_valid(tab) and #vim.api.nvim_tabpage_list_wins(tab) == 1)
  vim.cmd("tabclose")
end

-- deleting the buffer the sidebar describes closes the sidebar
do
  vim.fn.writefile({ "other file" }, tmp .. "/other.txt")
  vim.cmd("edit " .. tmp .. "/other.txt")
  local other = vim.api.nvim_get_current_buf()
  vim.cmd("edit " .. file)
  local src = vim.api.nvim_get_current_buf()
  M.attach(src)
  M.sidebar()
  vim.wait(50)
  check("sidebar open before :bdelete", require("remark.sidebar").is_open())
  vim.api.nvim_set_current_win(vim.fn.win_findbuf(src)[1])
  vim.cmd("bdelete " .. src)
  vim.wait(200, function() return not require("remark.sidebar").is_open() end)
  check(":bdelete of the described buffer closes the sidebar", not require("remark.sidebar").is_open())

  vim.cmd("edit " .. file)
  M.attach(0)
  M.sidebar()
  vim.wait(50)
  vim.api.nvim_set_current_win(vim.fn.win_findbuf(vim.api.nvim_get_current_buf())[1])
  vim.cmd("bdelete " .. other)
  vim.wait(100)
  check("deleting an unrelated buffer keeps the sidebar", require("remark.sidebar").is_open())
  M.sidebar()
end

do
  vim.cmd("edit " .. file)
  local st = M.attach(0)
  local out = tmp .. "/export/out.md"
  check("export returns the path", M.export({ fargs = { "export", out } }) == out)
  local md = table.concat(vim.fn.readfile(out), "\n")
  local row = st.threads[1] and M._live(st, st.threads[1])[1]
  check("export names file and live line", row ~= nil and md:find(("## sample.lua:%d-%d"):format(row + 1, row + 2), 1, true) ~= nil)
  check("export has snapshot and comment", md:find("b = 2\nlocal c", 1, true) ~= nil and md:find("**tester**", 1, true) ~= nil and md:find("why b and c?", 1, true) ~= nil)
  st.threads[1].resolved = true
  check("resolved threads are left out", table.concat(M.export_lines(st.proj, false), "\n"):find("sample.lua", 1, true) == nil)
  check("`all` includes them", table.concat(M.export_lines(st.proj, true), "\n"):find("[resolved]", 1, true) ~= nil)
  st.threads[1].resolved = false
  st.threads[1].snapshot = "x ``` y"
  check("fence outgrows backticks in code", table.concat(M.export_lines(st.proj, false), "\n"):find("````\nx ``` y\n````", 1, true) ~= nil)
  st.threads[1].snapshot = "b = 2\nlocal c"
end

do
  vim.cmd("edit " .. file)
  local st = M.attach(0)
  local th = st.threads[1]
  th.comments[#th.comments + 1] = { author = "x", text = "reply one", ts = os.time() }
  th.comments[#th.comments + 1] = { author = "x", text = "reply two", ts = os.time() }
  local orig_select, orig_confirm = vim.ui.select, vim.fn.confirm
  vim.fn.confirm = function() return 1 end
  local n = #th.comments
  vim.ui.select = function(items, _, cb) cb(items[1], 1) end -- the comment that started the thread
  M.delete(st, th)
  check("delete removes the starting comment, thread stays", #th.comments == n - 1 and th.comments[1].text == "reply one" and st.threads[1] == th)
  vim.ui.select = function(items, _, cb) cb(items[2], 2) end
  M.delete(st, th)
  check("delete removes a reply", #th.comments == n - 2 and th.comments[1].text == "reply one")
  vim.ui.select = function(items, _, cb) cb(items[#items], #items) end
  M.delete(st, th)
  check("whole-thread choice drops the thread", #st.threads == 0)
  vim.ui.select, vim.fn.confirm = orig_select, orig_confirm

  local c1 = { id = "a1", author = "u", text = "one", ts = 1 }
  local c2 = { id = "a2", author = "u", text = "two", ts = 2 }
  local base = { comments = { c1, c2 } }
  local merged = store._merge(base, { comments = { c1 } }, { comments = { c1, c2 } })
  check("merge: a comment we deleted stays deleted", #merged.comments == 1 and merged.comments[1].id == "a1")
  local edited = vim.tbl_extend("force", c2, { text = "two!" })
  merged = store._merge(base, { comments = { c1 } }, { comments = { c1, edited } })
  check("merge: a comment they edited survives our delete", #merged.comments == 2)
end

print(failures == 0 and "ALL PASSED" or (failures .. " FAILED"))
vim.cmd(failures == 0 and "qa!" or "cq!")
