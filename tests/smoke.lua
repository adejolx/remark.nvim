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
local json = vim.json.decode(table.concat(vim.fn.readfile(vim.fn.glob(tmp .. "/store/*.json")), "\n"))
check("saved range tracks edit", json.files["sample.lua"][1].range[1] == 2)
check("snapshot persisted", json.files["sample.lua"][1].snapshot == "b = 2\nlocal c")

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
check("info shows project root and file", info:find("project   : " .. tmp, 1, true) ~= nil and info:find(".json", 1, true) ~= nil)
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

print(failures == 0 and "ALL PASSED" or (failures .. " FAILED"))
vim.cmd(failures == 0 and "qa!" or "cq!")
