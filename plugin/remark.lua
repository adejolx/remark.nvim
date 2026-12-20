if vim.g.loaded_remark then return end
vim.g.loaded_remark = true

vim.api.nvim_create_user_command("Remark", function(o)
  require("remark").command(o)
end, {
  nargs = "*",
  range = true,
  desc = "Remark: anchored code comments",
  complete = function(_, line)
    if line:match("^%S+%s+%S*$") then return require("remark").complete() end
  end,
})

-- <Plug> mappings for custom keymaps, e.g.
--   vim.keymap.set({ "n", "x" }, "<leader>c", "<Plug>(remark-add)")
local function plug(name, modes, fn)
  vim.keymap.set(modes, "<Plug>(remark-" .. name .. ")", function()
    local remark = require("remark")
    remark._ensure()
    fn(remark)
  end, { desc = "Remark: " .. name })
end
plug("add", "n", function(r) r.add_lines() end)
plug("add", "x", function(r) r.add_visual() end)
for _, name in ipairs({ "sidebar", "show", "reply", "edit", "resolve", "delete", "next", "prev", "list", "toggle", "prune", "export", "info" }) do
  plug(name, "n", function(r) r[name]() end)
end
