local api = vim.api
local config = require("remark.config")

local M = {}
local ns = api.nvim_create_namespace("remark_sidebar")
local group = "RemarkSidebar"

-- buf/win: the sidebar itself; src: the code buffer it describes.
local S = { buf = nil, win = nil, src = nil, lines = {}, line_thread = {}, thread_line = {}, pending = false }

local function core() return require("remark") end

function M.is_open() return S.win ~= nil and api.nvim_win_is_valid(S.win) end

local function build(st)
  local o = config.options
  local lines, spans = {}, {}
  S.line_thread, S.thread_line = {}, {}

  local function add(text, hl, thread)
    lines[#lines + 1] = text
    if hl then spans[#spans + 1] = { #lines - 1, 0, #text, hl } end
    S.line_thread[#lines] = thread
    return #lines
  end

  if not st then
    add("Buffer can't hold comments", "RemarkSideMeta")
    return lines, spans
  end

  local items = {}
  for _, t in ipairs(st.threads) do items[#items + 1] = { t = t, r = core()._live(st, t) } end
  table.sort(items, function(a, b)
    if a.r[1] ~= b.r[1] then return a.r[1] < b.r[1] end
    return a.r[2] < b.r[2]
  end)

  if #items == 0 then
    add("No comments in this buffer", "RemarkSideMeta")
    add("Select text and press " .. (o.keymaps and o.keymaps.add or ":Remark add"), "RemarkSideMeta")
    return lines, spans
  end

  for _, it in ipairs(items) do
    local t, r = it.t, it.r
    local range = r[3] ~= r[1] and ("L%d–%d"):format(r[1] + 1, r[3] + 1) or ("L%d"):format(r[1] + 1)
    local head = ("%s %s%s"):format(t.resolved and "✓" or "◆", range, t.orphaned and "  ⚠ orphaned" or "")
    S.thread_line[t] = add(head, t.resolved and "RemarkSideMeta" or "RemarkSideHeader", t)

    if o.sidebar.show_snippet and t.snapshot and t.snapshot ~= "" then
      local first = vim.trim((t.snapshot:match("^[^\n]*"):gsub("%c", " ")))
      if vim.fn.strchars(first) > 40 then first = vim.fn.strcharpart(first, 0, 40) .. "…" end
      if first ~= "" then add("  │ " .. first, "RemarkSideSnippet", t) end
    end

    for _, c in ipairs(t.comments) do
      local who = "  " .. c.author
      local meta = (" · %s%s"):format(os.date(o.date_format, c.ts), c.edited and " (edited)" or "")
      local row = add(who .. meta, nil, t)
      spans[#spans + 1] = { row - 1, 2, #who, "RemarkSideAuthor" }
      spans[#spans + 1] = { row - 1, #who, #who + #meta, "RemarkSideMeta" }
      for _, l in ipairs(vim.split(c.text, "\n", { plain = true })) do add("  " .. l, nil, t) end
    end
    add("")
  end
  return lines, spans
end

local function render_now()
  if not M.is_open() then return end
  local st = S.src and core()._state(S.src)
  local lines, spans = build(st)
  local changed = not vim.deep_equal(lines, S.lines)
  if changed then
    local keep = api.nvim_get_current_win() == S.win and api.nvim_win_get_cursor(S.win) or nil
    vim.bo[S.buf].modifiable = true
    api.nvim_buf_set_lines(S.buf, 0, -1, false, lines)
    vim.bo[S.buf].modifiable = false
    api.nvim_buf_clear_namespace(S.buf, ns, 0, -1)
    for _, s in ipairs(spans) do
      api.nvim_buf_set_extmark(S.buf, ns, s[1], s[2], { end_col = s[3], hl_group = s[4] })
    end
    S.lines = lines
    if keep then api.nvim_win_set_cursor(S.win, { math.min(keep[1], #lines), keep[2] }) end
  end

  -- Follow the code cursor: put the sidebar cursor on the thread under it.
  if st and api.nvim_get_current_win() ~= S.win and api.nvim_get_current_buf() == S.src then
    local ts = core()._threads_at(st, api.nvim_win_get_cursor(0)[1] - 1)
    local line = ts[1] and S.thread_line[ts[1]]
    if line then
      api.nvim_win_set_cursor(S.win, { line, 0 })
      vim.api.nvim_win_call(S.win, function() vim.cmd("normal! zt") end)
    end
  end
end

--- Debounced to once per event-loop tick; a no-op while the sidebar is closed.
function M.render()
  if not M.is_open() or S.pending then return end
  S.pending = true
  vim.schedule(function()
    S.pending = false
    render_now()
  end)
end

local function thread_at_cursor()
  local row = api.nvim_win_get_cursor(S.win)[1]
  for l = row, 1, -1 do
    if S.line_thread[l] then return S.line_thread[l] end
  end
end

local function act(name)
  local t = thread_at_cursor()
  local st = S.src and core()._state(S.src)
  if t and st then core()._actions[name](st, t) end
end

local function jump()
  local t = thread_at_cursor()
  local st = S.src and core()._state(S.src)
  if not (t and st) then return end
  local r = core()._live(st, t)
  local target
  for _, w in ipairs(api.nvim_list_wins()) do
    if w ~= S.win and api.nvim_win_get_buf(w) == S.src then target = w; break end
  end
  if not target then
    vim.cmd("wincmd p")
    target = api.nvim_get_current_win()
    if target == S.win then return end
    api.nvim_win_set_buf(target, S.src)
  end
  api.nvim_set_current_win(target)
  api.nvim_win_set_cursor(target, { r[1] + 1, r[2] })
end

local function ensure_buf()
  if S.buf and api.nvim_buf_is_valid(S.buf) then return end
  S.buf = api.nvim_create_buf(false, true)
  vim.bo[S.buf].buftype = "nofile"
  vim.bo[S.buf].bufhidden = "hide"
  vim.bo[S.buf].swapfile = false
  vim.bo[S.buf].filetype = "remark"
  vim.bo[S.buf].modifiable = false
  pcall(api.nvim_buf_set_name, S.buf, "remark://comments")
end

-- Re-applied on every open so changes made through setup() take effect.
local function apply_keymaps()
  for _, lhs in ipairs(S.keys or {}) do pcall(vim.keymap.del, "n", lhs, { buffer = S.buf }) end
  S.keys = {}
  local actions = {
    close = { M.close, "close sidebar" },
    jump = { jump, "jump to comment" },
    reply = { function() act("reply") end, "reply" },
    edit = { function() act("edit") end, "edit comment" },
    resolve = { function() act("resolve") end, "toggle resolved" },
    delete = { function() act("delete") end, "delete thread" },
    refresh = { render_now, "refresh" },
  }
  for name, a in pairs(actions) do
    for _, lhs in ipairs(config.keys("sidebar", name)) do
      vim.keymap.set("n", lhs, a[1], { buffer = S.buf, nowait = true, desc = "Remark: " .. a[2] })
      S.keys[#S.keys + 1] = lhs
    end
  end
end

local function set_src(buf)
  if buf == S.buf or not api.nvim_buf_is_valid(buf) then return end
  if core().attach(buf) and S.src ~= buf then
    -- :bdelete switches buffers before the old one is deleted; remember it for that moment only.
    S.prev = S.src
    vim.schedule(function() S.prev = nil end)
    S.src = buf
    M.render()
  end
end

function M.close()
  pcall(api.nvim_del_augroup_by_name, group)
  if M.is_open() then pcall(api.nvim_win_close, S.win, true) end
  S.win = nil
end

function M.open(focus)
  if M.is_open() then
    if focus then api.nvim_set_current_win(S.win) end
    return
  end
  local o = config.options.sidebar
  local prev = api.nvim_get_current_win()
  S.src = api.nvim_get_current_buf()
  if not core().attach(S.src) then S.src = nil end

  ensure_buf()
  apply_keymaps()
  vim.cmd(("%s %dvsplit"):format(o.position == "left" and "topleft" or "botright", o.width))
  S.win = api.nvim_get_current_win()
  api.nvim_win_set_buf(S.win, S.buf)
  for k, v in pairs({
    number = false, relativenumber = false, signcolumn = "no", foldcolumn = "0", list = false,
    spell = false, wrap = true, linebreak = true, breakindent = true, cursorline = true, winfixwidth = true,
  }) do
    vim.wo[S.win][k] = v
  end
  S.lines = {}

  local g = api.nvim_create_augroup(group, { clear = true })
  api.nvim_create_autocmd({ "BufEnter" }, { group = g, callback = function(a) set_src(a.buf) end })
  api.nvim_create_autocmd("CursorHold", {
    group = g,
    callback = function(a)
      if a.buf == S.src then M.render() end
    end,
  })
  api.nvim_create_autocmd("BufWritePost", { group = g, callback = M.render })
  -- Deleting the buffer the sidebar describes closes the sidebar too.
  api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
    group = g,
    callback = function(a)
      if a.buf == S.src or a.buf == S.prev then vim.schedule(M.close) end
    end,
  })
  -- When the last code window of a tab closes, the sidebar has nothing left to describe: close it too
  -- (which exits Neovim if no other buffer is open).
  api.nvim_create_autocmd("WinClosed", {
    group = g,
    callback = function()
      vim.schedule(function()
        if not M.is_open() then return end
        local others = 0
        for _, w in ipairs(api.nvim_tabpage_list_wins(api.nvim_win_get_tabpage(S.win))) do
          if w ~= S.win and api.nvim_win_get_config(w).relative == "" then others = others + 1 end
        end
        if others > 0 then return end
        -- Left alone (closing the last code window, or :bdelete, which closes windows showing the buffer).
        -- If another buffer is still open, show it where the sidebar was so Neovim isn't quit under you.
        local next_buf
        for _, b in ipairs(vim.fn.getbufinfo({ buflisted = 1 })) do
          if b.bufnr ~= S.buf and b.bufnr ~= S.src and api.nvim_buf_is_valid(b.bufnr) then
            next_buf = b.bufnr
            break
          end
        end
        if next_buf then
          local ok = pcall(api.nvim_open_win, next_buf, true, { split = "left", win = S.win })
          if ok then return M.close() end
        end
        pcall(api.nvim_win_call, S.win, function() vim.cmd("quit") end)
      end)
    end,
  })
  api.nvim_create_autocmd("WinClosed", {
    group = g,
    pattern = tostring(S.win),
    callback = function()
      S.win = nil
      pcall(api.nvim_del_augroup_by_name, group)
    end,
  })

  render_now()
  if not (focus or o.focus) and api.nvim_win_is_valid(prev) then api.nvim_set_current_win(prev) end
end

function M.toggle()
  if M.is_open() then M.close() else M.open() end
end

return M
