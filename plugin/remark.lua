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
