local M = {}

M.defaults = {
  author = vim.env.USER or "me",
  storage = vim.fn.stdpath("data") .. "/remark",
  debounce_ms = 300,
  date_format = "%Y-%m-%d %H:%M",
  show_resolved = true,
  -- How a comment finds its code again when the exact text is gone. With ignore_whitespace, code that was
  -- only re-indented, re-wrapped or respaced still matches, as long as at least min_chars characters
  -- other than whitespace are being matched (short snippets like `end` are too common to trust).
  reattach = { ignore_whitespace = true, min_chars = 8 },
  filter = function(_) return true end,
  sign = { enabled = true, text = "◆", resolved = "✓", priority = 20 },
  sidebar = { position = "right", width = 48, focus = false, show_snippet = true },
  float = { border = "rounded", max_width = 72, max_height = 24, input_width = 60, input_height = 8 },
  highlights = {},
  -- Keys inside Remark's own buffers. Each action takes a key, a list of keys, or false.
  buffer_keymaps = {
    sidebar = { close = "q", jump = "<CR>", reply = "r", edit = "e", resolve = "x", delete = "d", refresh = "R" },
    input = { save = "<C-s>", cancel = { "q", "<Esc>" } },
    float = { close = { "q", "<Esc>" } },
  },
  keymaps = {
    add = "<leader>ma",
    show = "<leader>mo",
    reply = "<leader>mr",
    edit = "<leader>me",
    resolve = "<leader>mx",
    delete = "<leader>md",
    next = "]m",
    prev = "[m",
    list = "<leader>ml",
    toggle = "<leader>mt",
    sidebar = "<leader>ms",
  },
}

M.options = vim.deepcopy(M.defaults)

function M.setup(opts)
  M.options = vim.tbl_deep_extend("force", M.defaults, opts or {})
  if opts and opts.keymaps == false then M.options.keymaps = false end
end

--- Keys configured for `action` in `group` of buffer_keymaps, as a list ({} when disabled).
function M.keys(group, action)
  local bk = M.options.buffer_keymaps
  local v = type(bk) == "table" and type(bk[group]) == "table" and bk[group][action]
  if not v then return {} end
  return type(v) == "string" and { v } or v
end

--- "<key> label" using the first configured key, or nil when the action has none.
function M.hint(group, action, label)
  local k = M.keys(group, action)[1]
  return k and (k .. " " .. label) or nil
end

local function fg(name)
  local hl = vim.api.nvim_get_hl(0, { name = name, link = false })
  return hl.fg
end

-- Short option keys -> highlight groups. `highlights = { range = {...} }` in setup()
-- takes any nvim_set_hl definition (colors, bold/italic/underline*, or `link`);
-- full group names (e.g. RemarkRange) work as keys too.
local groups = {
  range = "RemarkRange",
  resolved = "RemarkResolved",
  sign = "RemarkSign",
  sign_resolved = "RemarkSignResolved",
  side_header = "RemarkSideHeader",
  side_author = "RemarkSideAuthor",
  side_meta = "RemarkSideMeta",
  side_snippet = "RemarkSideSnippet",
}

function M.highlights()
  local function defaults(name, val)
    val.default = true
    vim.api.nvim_set_hl(0, name, val)
  end
  defaults(groups.range, { underdashed = true, sp = fg("DiagnosticWarn") })
  defaults(groups.resolved, { underdotted = true, sp = fg("Comment") })
  defaults(groups.sign, { link = "DiagnosticWarn" })
  defaults(groups.sign_resolved, { link = "Comment" })
  defaults(groups.side_header, { link = "Title" })
  defaults(groups.side_author, { link = "Identifier" })
  defaults(groups.side_meta, { link = "Comment" })
  defaults(groups.side_snippet, { link = "Special" })

  for key, def in pairs(M.options.highlights or {}) do
    local name = groups[key] or (key:match("^Remark") and key)
    if name then
      vim.api.nvim_set_hl(0, name, vim.deepcopy(def))
    else
      vim.notify("Remark: unknown highlight '" .. key .. "'", vim.log.levels.WARN)
    end
  end
end

return M
