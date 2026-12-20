# remark.nvim

Google Docs / Notion-style comments for Neovim. Select code, attach a threaded comment, and the comment stays on that text as you edit. Read and manage everything from a sidebar.

- **Anchored to text, not line numbers.** Each thread is a single extmark, so Neovim moves it as you edit. There are no `TextChanged` autocmds and no per-keystroke work.
- **Threads.** Reply, edit, resolve and delete. Resolved threads dim, or hide entirely.
- **Sidebar.** A split listing every thread in the current buffer. It follows the file you're in and scrolls to the thread under your cursor.
- **Survives restarts, edits and renames.** Threads are saved as JSON, one file per thread, written asynchronously and debounced. If a file changes on disk while it's closed, comments re-attach to their text when it can be found, and are marked orphaned when it can't. If a file is renamed or moved, its comments follow it.
- **Lazy.** Buffers attach on `BufWinEnter`. Files you never open cost nothing.
- **Customizable.** Signs, sidebar placement, float styling, keymaps and every highlight group.

Comments are local to your machine. They are not synced and are not shared with collaborators.

## Where your comments are stored

Comments live outside your projects, in one folder per project, with one small JSON file per comment thread:

```
~/.local/share/nvim/remark/<hash-of-project-root>/<thread-id>.json     (stdpath('data') .. '/remark')
```

Nothing is written inside your repositories, so comments never show up in `git status`. Because filenames are hashed, use these to find them:

- `:Remark info` prints the storage directory, the current project's root and folder, and how many comments it holds.
- `:checkhealth remark` lists every project that has saved comments, with its root, thread count and folder.

To back up, move or delete comments, copy or remove the folders. Change the location with the `storage` option. Deleting or moving a project folder leaves its folder behind; `:checkhealth remark` flags those.

## Sharing comments with a coding agent

`:Remark export` writes the project's unresolved threads to a markdown file: file and line, the commented code, and the replies. The default is `comments.md` in the project's storage folder (`:Remark info` shows it); pass a path to write elsewhere, and `all` to include resolved threads.

```
:Remark export                      " storage folder, unresolved only
:Remark export all ~/notes/r.md     " include resolved, custom path
```

Point an agent at the file, or in a `CLAUDE.md`: "Open review comments are exported to `<path>`; read them before starting." Comments stay local; nothing is sent anywhere. The export holds copies of your code, so a path inside a repo can end up in `git status`.

## Security and privacy

- **No network, no external commands.** The plugin never makes a request, spawns a process, or evaluates anything it reads. Comment text is only ever displayed.
- **What is stored.** Comment text, author, timestamps, the project's path, and a copy of the commented code (used to find it again after a file changes). Treat the storage folder like Neovim's swap and undo files. It isn't encrypted.
- **Permissions.** The folder is created with mode `0700` and files with `0600`. A folder that already exists keeps its permissions, so check it if an older version created it (`chmod 700 ~/.local/share/nvim/remark`).
- **Untrusted files.** Everything read from disk is validated field by field. A malformed entry is skipped with a notice, never allowed to crash Neovim. A thread file that can't be read is ignored and never overwritten. A single-file store from an earlier version that can't be parsed is moved aside as `<name>.json.corrupt-<time>`.
- **Safe writes.** Each save goes to a private temporary file and is renamed into place, so a crash can't leave a half-written file.
- **Several instances.** Each thread is its own file, and an instance only rewrites the threads it changed. When two instances changed the same thread, comments from both are kept and the other instance's replies, edits and resolves are merged in rather than overwritten. Other instances' changes show up when you focus Neovim or switch buffers, with no restart.

## Requirements

Neovim 0.10 or newer. Developed and tested on 0.13.

## Installation

With the built-in `vim.pack` (Neovim 0.12+):

```lua
vim.pack.add { 'https://github.com/adejolx/remark.nvim' }
require('remark').setup {}
```

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{ 'adejolx/remark.nvim', opts = {} }
```

`setup()` is required: it registers the autocmds and keymaps.

## Usage

Select text (or put the cursor on a line), press `<leader>ma`, write the comment, and press `<C-s>` to save.

| Key (default)       | Action                                                  |
| ------------------- | ------------------------------------------------------- |
| `<leader>ma` (n, x) | Comment on the current line / selection                 |
| `<leader>ms`        | Toggle the sidebar                                      |
| `<leader>mo`        | Open the thread(s) under the cursor in a float          |
| `<leader>mr`        | Reply                                                   |
| `<leader>me`        | Edit a comment                                          |
| `<leader>mx`        | Toggle resolved                                         |
| `<leader>md`        | Delete a comment, or the whole thread                   |
| `]m` / `[m`         | Next / previous comment in the buffer                   |
| `<leader>ml`        | Put every comment in the project in the quickfix list   |
| `<leader>mt`        | Show / hide all comment highlights and signs            |

- **Input float:** `<C-s>` saves; `q` or `<Esc>` (normal mode) cancels.
- **Thread float:** `q` or `<Esc>` closes it.
- **Sidebar:** `<CR>` jumps to the comment, `r` reply, `e` edit, `x` resolve, `d` delete, `R` refresh, `q` close.

If the cursor is on a line with more than one thread, you're asked which one to act on.

### Commands

```
:Remark add [text]     comment on the current line, or on a range (:'<,'>Remark add)
:Remark sidebar        toggle the sidebar
:Remark show           float with the threads under the cursor
:Remark reply | edit | resolve | delete
:Remark next | prev    jump between comments
:Remark list           quickfix list for the whole project
:Remark toggle         show / hide highlights and signs
:Remark prune          delete orphaned threads
:Remark export [all] [path]   write open threads as markdown (see below)
:Remark info           show where this project's comments are stored
```

`:Remark add some text` creates the comment directly, without the input float.

## Configuration

Everything is optional. These are the defaults:

```lua
require('remark').setup {
  author = vim.env.USER,                              -- name stamped on comments
  storage = vim.fn.stdpath 'data' .. '/remark',       -- where the JSON is kept
  debounce_ms = 300,                                  -- delay before writing to disk
  date_format = '%Y-%m-%d %H:%M',                     -- os.date format
  show_resolved = true,                               -- false hides resolved threads
  reattach = { ignore_whitespace = true, min_chars = 8 }, -- re-find code after reformatting
  filter = function(buf) return true end,             -- return false to skip a buffer

  sign = { enabled = true, text = '◆', resolved = '✓', priority = 20 },
  sidebar = { position = 'right', width = 48, focus = false, show_snippet = true },
  float = { border = 'rounded', max_width = 72, max_height = 24, input_width = 60, input_height = 8 },

  highlights = {},                                    -- see below
  buffer_keymaps = {                                  -- keys inside Remark's own windows
    sidebar = { close = 'q', jump = '<CR>', reply = 'r', edit = 'e', resolve = 'x', delete = 'd', refresh = 'R' },
    input = { save = '<C-s>', cancel = { 'q', '<Esc>' } },
    float = { close = { 'q', '<Esc>' } },
  },
  keymaps = {
    add = '<leader>ma',
    sidebar = '<leader>ms',
    show = '<leader>mo',
    reply = '<leader>mr',
    edit = '<leader>me',
    resolve = '<leader>mx',
    delete = '<leader>md',
    next = ']m',
    prev = '[m',
    list = '<leader>ml',
    toggle = '<leader>mt',
  },
}
```

- `keymaps = false` binds nothing. Set a single entry to `false` to drop just that key.
- `sidebar.focus = true` moves the cursor into the sidebar when it opens.

### Keymaps

There are three ways to change keys, from lightest to fullest:

```lua
-- 1. Rebind or drop individual global keys
keymaps = { add = '<leader>cc', delete = false }

-- 2. Bind nothing, and map the <Plug> mappings yourself
keymaps = false
-- (elsewhere)
vim.keymap.set({ 'n', 'x' }, '<leader>cc', '<Plug>(remark-add)')
vim.keymap.set('n', '<leader>cs', '<Plug>(remark-sidebar)')

-- 3. Change the keys inside the sidebar and floats
buffer_keymaps = {
  sidebar = { close = { 'q', '<C-c>' }, jump = '<CR>', delete = false },
  input = { save = '<C-s>', cancel = '<Esc>' },
  float = { close = 'q' },
}
```

- In `buffer_keymaps`, each action takes one key, a list of keys, or `false` to disable it. A list replaces the default list. It doesn't add to it. `buffer_keymaps = false` disables them all, so make sure you can still close the windows.
- The key hints in the float footers follow your configuration.
- `<Plug>` mappings: `(remark-add)` (normal and visual), `(remark-sidebar)`, `(remark-show)`, `(remark-reply)`, `(remark-edit)`, `(remark-resolve)`, `(remark-delete)`, `(remark-next)`, `(remark-prev)`, `(remark-list)`, `(remark-toggle)`, `(remark-prune)`, `(remark-export)`. They exist as soon as the plugin loads, with or without `setup()`.

### Highlights

`highlights` takes any [`nvim_set_hl`](https://neovim.io/doc/user/api.html#nvim_set_hl()) definition: colors, `bold`, `italic`, `underline`, `undercurl`, `underdashed`, or `link`. Overrides are re-applied after `:colorscheme`.

```lua
highlights = {
  range = { undercurl = true, sp = '#e5c07b' },
  side_header = { fg = '#7aa2f7', bold = true },
  side_snippet = { italic = true, link = 'Comment' },
}
```

An override replaces that group's whole definition. Groups you don't set keep their defaults, which follow your colorscheme.

| Key                  | Group                    | Used for                          |
| -------------------- | ------------------------ | --------------------------------- |
| `range`              | `RemarkRange`            | the commented text                |
| `resolved`           | `RemarkResolved`         | the commented text, once resolved |
| `sign`               | `RemarkSign`             | the sign-column marker            |
| `sign_resolved`      | `RemarkSignResolved`     | the marker, once resolved         |
| `side_header`        | `RemarkSideHeader`       | sidebar thread header (`◆ L12`)   |
| `side_author`        | `RemarkSideAuthor`       | sidebar author name               |
| `side_meta`          | `RemarkSideMeta`         | sidebar dates and resolved threads |
| `side_snippet`       | `RemarkSideSnippet`      | sidebar quote of the commented code |

The groups are also defined with `default`, so `vim.api.nvim_set_hl(0, 'RemarkRange', ...)` or a colorscheme works as well.

### Statusline

`require('remark').status()` returns `"💬 N"` for the unresolved threads in the current buffer, and `""` when there are none.

## How it works

- A thread stores its range and a snapshot of the commented text. While a file is open, the extmark alone keeps it in place.
- Positions and snapshots are refreshed when you save, and positions again when an unmodified buffer is closed or you quit. Quitting with unsaved edits keeps the positions from before them.
- When a file is opened and a stored range no longer holds its snapshot (the file changed while it was closed), the plugin searches the buffer for the snapshot and re-attaches to the occurrence nearest the old position. If there is no exact occurrence, it looks again ignoring whitespace (spaces, tabs and line breaks), so code that was re-indented, re-wrapped or respaced is still found, provided at least `reattach.min_chars` non-whitespace characters are being matched. Exact matches always win. If the text is gone, or two occurrences are equally near, the thread is marked orphaned instead of guessing. Orphans appear in the sidebar and quickfix list with a warning, and `:Remark prune` removes them.
- Data lives in `stdpath('data')/remark/<hash-of-project-root>/` (see [Where your comments are stored](#where-your-comments-are-stored)), keyed by the git root (or the file's directory outside a repo) and the file's path relative to it.

## Limitations

- Renames made inside Neovim (`:file`, a file manager that renames the buffer) move the comments immediately when the old path is gone from disk. `:saveas` makes a copy, so the original keeps its comments. Renames made outside Neovim are followed by content instead.
- Renames and moves outside Neovim are followed by content, not by watching the file system. Comments move automatically only when every comment's text is found in the new file, the old path is gone, there is enough non-blank text to be sure (20 characters across the file's comments), and no other missing file matches equally well. Otherwise they stay with the old path. A file that was renamed and heavily edited, or whose comments are all on very short snippets, keeps its old comments rather than risk attaching them to the wrong file.
- Comments are not shared between machines or people. Copy the project's folder if you want to move them.
- Merging is per thread and per comment. If two instances move the same thread's anchor, the one that saves last decides where it sits, and if one instance deletes a thread while another has replied to it, the thread stays with the reply. Edits to one comment's text made at the same moment in two places resolve to the later save. Versions before this one kept a single file per project: it is read and converted on first use and kept as `<hash>.json.migrated`.
- Re-attaching tolerates whitespace changes only. If the code itself changed (a renamed variable, a different argument, a reordered expression), the comment is orphaned rather than moved to a guess, even when the new line looks similar. Short snippets (under `reattach.min_chars`, default 8, non-whitespace characters) are matched exactly or not at all. Matching ignores whitespace everywhere, so `a b` and `ab` are treated as the same code.

## Tests and verification

```sh
nvim --headless -u NONE --cmd "set rtp+=." -l tests/smoke.lua    # feature smoke test
nvim --headless -u NONE --cmd "set rtp+=." -l verify/run.lua     # bounded exhaustive verification
```

The anchoring and persistence logic is checked against an independent reference implementation on every input within small bounds, plus a mutation check that deliberately breaks the code. See [VERIFICATION.md](VERIFICATION.md) for the properties, what it proves within those bounds, and what it doesn't cover.

## Contributing

This is a personal project and I'm not accepting contributions. You're welcome to use it as it is, or fork it and change it. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE)
