local M = {}

local function human(bytes)
  if bytes < 1024 then return bytes .. " B" end
  return ("%.1f KiB"):format(bytes / 1024)
end

function M.check()
  local health = vim.health
  local config = require("remark.config")
  local store = require("remark.store")

  health.start("remark.nvim")

  if vim.fn.has("nvim-0.10") == 1 then
    local v = vim.version()
    health.ok(("Neovim %d.%d.%d (0.10+ required)"):format(v.major, v.minor, v.patch))
  else
    health.error("Neovim 0.10 or newer is required")
  end

  if require("remark").configured() then
    health.ok("setup() has run")
  else
    health.warn("setup() hasn't run", { "Call require('remark').setup({}) so buffers are tracked on open" })
  end

  health.start("remark.nvim storage")
  local dir = store.dir()
  health.info("Directory: " .. dir)
  local stat = vim.uv.fs_stat(dir)
  if not stat then
    health.info("It doesn't exist yet. It is created the first time a comment is saved.")
  elseif stat.type ~= "directory" then
    health.error(dir .. " exists but isn't a directory")
  elseif vim.fn.filewritable(dir) ~= 2 then
    health.error("Directory isn't writable, so comments can't be saved")
  else
    health.ok("Directory exists and is writable")
  end

  local projects = store.scan()
  if #projects == 0 then
    health.info("No comments saved yet")
    return
  end
  health.info(("%d project(s) with saved comments:"):format(#projects))
  for _, p in ipairs(projects) do
    if p.root then
      local extra = p.orphaned > 0 and (", %d orphaned"):format(p.orphaned) or ""
      health.info(("%s: %d thread(s)%s"):format(p.root, p.threads, extra))
      health.info("    file: " .. p.path .. " (" .. human(p.bytes) .. ")")
      if not vim.uv.fs_stat(p.root) then health.warn("    project folder no longer exists: " .. p.root, { "Delete the file above if you don't need these comments" }) end
    else
      health.warn("Unreadable file: " .. p.path, { "It isn't valid Remark JSON. Delete or fix it." })
    end
  end
  if config.options.keymaps == false then health.info("Default keymaps are disabled (keymaps = false)") end
end

return M
