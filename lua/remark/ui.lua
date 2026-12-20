local api = vim.api
local config = require("remark.config")

local M = {}
M.ns = api.nvim_create_namespace("remark")

local function preview(thread)
  local o = config.options.virt_text
  local c = thread.comments[1]
  if not c then return "" end
  local txt = c.text:match("^[^\n]*")
  if vim.fn.strchars(txt) > o.max_width then txt = vim.fn.strcharpart(txt, 0, o.max_width) .. "…" end
  local n = #thread.comments
  return o.prefix .. txt .. (n > 1 and (" +" .. (n - 1)) or "")
end

-- Places (or, with `id`, updates) the single extmark that carries a thread's
-- range highlight, sign, and end-of-line preview. Returns the extmark id.
function M.set_mark(buf, thread, r, id)
  local o = config.options
  local done = thread.resolved
  local opts = {
    id = id,
    end_row = r[3],
    end_col = r[4],
    hl_group = done and "RemarkResolved" or "RemarkRange",
    invalidate = true,
    strict = false,
  }
  if o.sign.enabled then
    opts.sign_text = done and o.sign.resolved or o.sign.text
    opts.sign_hl_group = done and "RemarkSignResolved" or "RemarkSign"
    opts.priority = o.sign.priority
  end
  if o.virt_text.enabled then
    opts.virt_text = { { preview(thread), done and "RemarkVirtTextResolved" or "RemarkVirtText" } }
    opts.virt_text_pos = "eol"
  end
  return api.nvim_buf_set_extmark(buf, M.ns, r[1], r[2], opts)
end

function M.float(threads)
  local o = config.options
  local lines = {}
  for i, t in ipairs(threads) do
    if i > 1 then
      vim.list_extend(lines, { "---", "" })
    end
    if t.resolved then vim.list_extend(lines, { "_✓ resolved_", "" }) end
    if t.orphaned then vim.list_extend(lines, { "_⚠ orphaned: original text not found_", "" }) end
    for _, c in ipairs(t.comments) do
      lines[#lines + 1] = ("**%s** · %s%s"):format(c.author, os.date(o.date_format, c.ts), c.edited and " (edited)" or "")
      vim.list_extend(lines, vim.split(c.text, "\n", { plain = true }))
      lines[#lines + 1] = ""
    end
  end
  table.remove(lines)

  local buf = api.nvim_create_buf(false, true)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = "markdown"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].modifiable = false

  local width = 20
  for _, l in ipairs(lines) do width = math.max(width, vim.fn.strdisplaywidth(l)) end
  width = math.min(width + 1, o.float.max_width, vim.o.columns - 4)
  local height = 0
  for _, l in ipairs(lines) do height = height + math.max(1, math.ceil(vim.fn.strdisplaywidth(l) / width)) end
  height = math.min(height, o.float.max_height, vim.o.lines - 6)

  local win_opts = {
    relative = "cursor",
    row = 1,
    col = 0,
    width = width,
    height = height,
    style = "minimal",
    border = o.float.border,
    title = " Remark ",
    title_pos = "left",
  }
  local hint = config.hint("float", "close", "close")
  if hint then win_opts.footer, win_opts.footer_pos = " " .. hint .. " ", "right" end
  local win = api.nvim_open_win(buf, true, win_opts)
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true

  local function close()
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
  end
  for _, lhs in ipairs(config.keys("float", "close")) do
    vim.keymap.set("n", lhs, close, { buffer = buf, nowait = true })
  end
  api.nvim_create_autocmd("WinLeave", { buffer = buf, once = true, callback = close })
  return buf, win
end

-- Multi-line input in a small float. Save and cancel keys come from buffer_keymaps.input.
function M.input(opts, cb)
  local o = config.options.float
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].filetype = "markdown"
  if opts.initial then api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(opts.initial, "\n", { plain = true })) end
  local win_opts = {
    relative = "cursor",
    row = 1,
    col = 0,
    width = math.min(o.input_width, vim.o.columns - 4),
    height = o.input_height,
    style = "minimal",
    border = o.border,
    title = " " .. opts.title .. " ",
    title_pos = "left",
  }
  local hints = vim.tbl_filter(function(h) return h end, {
    config.hint("input", "save", "save"),
    config.hint("input", "cancel", "cancel"),
  })
  if #hints > 0 then win_opts.footer, win_opts.footer_pos = " " .. table.concat(hints, " · ") .. " ", "right" end
  local win = api.nvim_open_win(buf, true, win_opts)
  vim.wo[win].wrap = true
  local done = false
  local function finish(submit)
    if done then return end
    done = true
    local text = vim.trim(table.concat(api.nvim_buf_get_lines(buf, 0, -1, false), "\n"))
    vim.cmd.stopinsert()
    if api.nvim_win_is_valid(win) then api.nvim_win_close(win, true) end
    if submit and text ~= "" then cb(text) end
  end
  local function map(modes, lhs, submit)
    vim.keymap.set(modes, lhs, function() finish(submit) end, { buffer = buf, nowait = true })
  end
  for _, lhs in ipairs(config.keys("input", "save")) do map({ "n", "i" }, lhs, true) end
  for _, lhs in ipairs(config.keys("input", "cancel")) do map("n", lhs, false) end
  vim.cmd("startinsert!")
end

return M
