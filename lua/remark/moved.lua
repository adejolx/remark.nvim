-- Recovers comments after a file was renamed or moved.
--
-- Threads are stored under the file's path relative to the project root, and a rename leaves no trace
-- the plugin can see. So the check works from content: when a file that has no comments of its own is
-- opened, look for stored entries whose path no longer exists on disk, and move one over if every one
-- of its comments' text is found in this buffer. It never guesses: weak evidence or more than one
-- possible source means nothing moves.
local api = vim.api
local anchor = require("remark.anchor")

local M = {}

-- Non-blank characters of matched comment text required before comments are moved. Keeps a comment on
-- a short, common snippet (`end`, `}`) from following an unrelated new file.
M.min_evidence = 20

-- Buffers larger than this are not scanned.
M.max_lines = 20000

local function evidence(text)
  local n = 0
  for ch in text:gmatch(".") do
    if ch ~= " " and ch ~= "\t" and ch ~= "\n" and ch ~= "\r" then n = n + 1 end
  end
  return n
end

--- The relative path of the one dead stored entry (a path that no longer exists, and is not open in a
--- buffer) whose comments all re-appear in `buf`; nil when there is none or it is ambiguous.
--- `busy` is a set of relative paths currently open in buffers.
function M.find_source(proj, rel, buf, busy)
  proj.moved_checked = proj.moved_checked or {}
  if proj.moved_checked[rel] then return nil end
  proj.moved_checked[rel] = true

  local dead = {}
  for other, threads in pairs(proj.files) do
    if other ~= rel and #threads > 0 and not busy[other] and not vim.uv.fs_stat(proj.root .. "/" .. other) then
      dead[#dead + 1] = other
    end
  end
  if #dead == 0 or api.nvim_buf_line_count(buf) > M.max_lines then return nil end

  local found
  for _, other in ipairs(dead) do
    local total, all = 0, true
    for _, t in ipairs(proj.files[other]) do
      if #anchor.find_all(buf, t.snapshot) == 0 then
        all = false
        break
      end
      total = total + evidence(t.snapshot)
    end
    if all and total >= M.min_evidence then
      if found then return nil end
      found = other
    end
  end
  return found
end

return M
