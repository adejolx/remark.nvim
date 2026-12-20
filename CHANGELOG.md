# Changelog

## Unreleased

- Delete a single comment, including the one that started a thread: `:Remark delete` on a thread with replies asks which comment, or the whole thread. A deleted comment stays deleted when several Neovim instances merge, unless the other instance changed it.
- `:Remark export [all] [path]` writes the project's open threads (or all) as markdown with file, line, code and replies, so coding agents and other tools can read them.
- Closing the last code window of a tab, or `:bdelete` on the buffer the sidebar describes, closes the sidebar too. If another buffer is still open it takes the window; otherwise Neovim exits instead of being left on a lone sidebar.
- Several Neovim instances can work on one project. Each comment thread is now its own file, instances only write the threads they changed, and threads changed in both places are merged (comments from both sides are kept). Changes made elsewhere appear on focus or buffer switch. Stores from earlier versions are converted automatically.
- Renaming a buffer in the editor (`BufFilePost`) moves its comments at once when the old path no longer exists; a `:saveas` copy leaves them with the original.
- Comments follow renamed or moved files. When a file with no comments of its own is opened, a missing stored path whose comments all re-appear in it hands them over; ambiguous or weakly supported matches never move.
- Comments survive reformatting. When the exact text is gone, the buffer is searched again ignoring whitespace, so re-indented, re-wrapped or respaced code keeps its comment. Short snippets are not matched this way (`reattach.min_chars`, default 8), exact matches always win, and ties still orphan. Turn it off with `reattach = { ignore_whitespace = false }`.
- Security hardening: storage data is validated on load, so malformed or hostile files can no longer crash Neovim; unreadable files are moved aside instead of overwritten; storage is created `0700`/`0600`; saves use a private temp file per process and report failures.
- Removed the inline end-of-line preview (`virt_text` option and its highlight groups). The sidebar is the way to read comments.
- `:Remark add some text` keeps the text's spacing.
- NUL bytes are stripped from comment text; they broke `:Remark show` and `:Remark list`.
- Bounded exhaustive verification suite (`verify/`, see VERIFICATION.md).
- Fix: a stored range outside the buffer could be accepted as still matching when Neovim clamped it to text equal to the snapshot. `anchor.matches` now checks bounds explicitly.
- `:Remark info` shows the storage directory, the project's root and file, and comment counts.
- `:checkhealth remark` checks the Neovim version and storage directory, and lists every project with saved comments.
- README section on where comments are stored.
- `buffer_keymaps` option: configure the keys inside the sidebar, input float and thread float.
- `<Plug>(remark-...)` mappings for building custom keymaps without `setup()` keymaps.
- Commands and `<Plug>` mappings used before `setup()` no longer install the default keymaps.
- Sidebar keys follow `setup()` changes the next time it opens.

## 0.1.0

Initial release.

- Threaded comments anchored to a line or selection with extmarks.
- Reply, edit, resolve and delete; next/previous navigation; project-wide quickfix list.
- Sidebar that follows the active buffer, plus a float for the thread under the cursor.
- Per-project JSON persistence with debounced async writes.
- Re-attachment to the nearest exact match when a file changed while closed; orphan handling and `:Remark prune`.
- Configurable signs, inline preview, sidebar, float, keymaps and highlight groups.
