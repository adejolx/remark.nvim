# Verification

How remark.nvim's anchoring and persistence logic is checked, what that does and doesn't establish, and how to run it.

## Method

There is no practical formal-verification framework for Lua. The only Lua-specific verifier in the literature, BMCLua, translates a Lua subset to C for the ESBMC model checker. It can't handle code that calls the Neovim API, which is most of this plugin.

So the core logic is checked by **bounded exhaustive verification** on the real code:

- Every input within a small bound is enumerated: every buffer over the alphabet `a`, `b`, newline up to a given length, every range in it, every snapshot, and every edited buffer it might become.
- Each result is compared with an **independent oracle** ([verify/oracle.lua](verify/oracle.lua)). The oracle is deliberately naive and written differently from the plugin: it works on `(row, col)` ranges where the plugin works on byte offsets in a joined string.
- Inputs are enumerated shortest-first, so the first failure reported is a minimal counterexample.
- A mutation check runs the same properties against deliberately broken versions of the code and requires every one to be caught, which shows the properties can actually fail.

This is the "small scope hypothesis": most bugs show up on small inputs. Within the bounds it is exhaustive. It is not a proof for all inputs.

## Properties

| # | Property |
| - | -------- |
| 1 | `snapshot` returns the oracle's text for every valid range, and `find_all` returns exactly the ranges whose text equals the snapshot, in order. An empty snapshot has no occurrences. |
| 2 | `matches(buf, r, snap)` is true exactly when `r` lies inside the buffer and holds `snap`. Out-of-range ranges are rejected. |
| 3 | `relocate` returns the occurrence whose start row is nearest the old one, and `nil` when there is none or when two or more are equally near. It never guesses. |
| 4 | `end_excl` returns the exclusive end of the UTF-8 character containing a byte (1 to 4 bytes, including bytes inside a character). |
| 5 | Saving and reloading returns any comment or snapshot text unchanged, including quotes, backslashes, newlines, tabs, multibyte characters and invalid UTF-8. The one exception is that NUL bytes are removed from comment text. |
| 6 | End to end through the real code path (add, save to disk, file changes while closed, reopen): for every old buffer, every range and every new buffer, the thread is kept in place (range still valid and still holding its text), moved to the nearest unique occurrence, or orphaned. It is never attached to text that differs from its snapshot. |
| 7 | Hostile or corrupt storage files never crash the plugin. Every field of a thread and of its comments, the thread list and the file map is replaced by every junk value (wrong types, null, fractions, negatives, huge numbers, newlines, NUL, empty or duplicate ids). Each variant is loaded, attached, shown in the sidebar and float, listed and summarised without error, and whatever survives loading satisfies the invariants the rest of the plugin relies on. |
| 8 | Renamed or moved files keep their comments. A file with no comments of its own takes over a stored entry whose path no longer exists exactly when every comment's text occurs in it, there is enough non-blank text to be convincing, and only one entry qualifies. Each comment is then placed as on any reload. If the old file still exists (a copy), or two entries match equally, nothing moves. |
| 9 | The three-way merge of one thread (base, ours, theirs) keeps every comment from both sides exactly once, in time order. A comment edited on our side keeps our text, otherwise theirs, otherwise the base. `resolved` takes whichever side changed it. Range and snapshot stay ours. Checked over all combinations of add, edit and resolve on each side. |
| 10 | Two instances loading the same project, each doing nothing, replying, resolving or deleting on a shared thread and optionally adding a thread of their own, saving in either order: nothing either side added is lost, a thread survives unless it was deleted and nobody else touched it, a resolve by either side sticks, and after a refresh the first instance holds exactly what a fresh load from disk gives. |
| 11 | `find_loose` returns exactly the ranges that start and end on a non-whitespace character and whose text equals the snapshot once whitespace is removed, and `relocate` uses them only when there is no exact occurrence (an exact tie still orphans). With the option off, nothing is found. The reload property (6) is checked against the same spec, so a thread re-attached this way holds the same code up to whitespace and has its snapshot updated. |

## Running

```sh
nvim --headless -u NONE --cmd "set rtp+=." -l verify/run.lua            # quick bounds + mutation check
nvim --headless -u NONE --cmd "set rtp+=." -l verify/run.lua --deep     # larger bounds (slower)
nvim --headless -u NONE --cmd "set rtp+=." -l verify/run.lua --no-mutants
```

Run it from the repository root. It exits non-zero on any failure.

## What it found

**Out-of-range ranges.** `nvim_buf_get_text` clamps out-of-range columns instead of failing, so `anchor.matches` accepted a stale, out-of-bounds range whenever the clamped text happened to equal the snapshot. For example, a zero-width comment at column 1 survived a reload into an empty buffer, with its marker silently moved to column 0. `matches` now checks bounds explicitly.

**Hostile data.** Malformed storage entries (wrong types, a newline in an author name, a missing id, a fractional range, NUL bytes) crashed buffer attach, the sidebar and `:Remark list`. Loading now rebuilds every thread field by field and drops anything malformed. An empty-string id was also accepted until property 7 flagged it.

## Not covered

- **Neovim itself.** That extmarks move correctly as text is edited is Neovim's behavior and is assumed, not verified.
- **UI.** The sidebar, floats, signs and keymaps are covered by the smoke test in `tests/`, not by this suite.
- **Larger inputs.** Bounds are small. Large files, long lines and many threads are not enumerated.
- **Rename detection beyond the rules above.** A renamed file that was also heavily edited is not recognised; its comments stay with the old path.
- **Truly simultaneous writes.** The instance simulation runs saves one after another. Two saves of the same thread landing within the same few milliseconds could still lose one side's change; no file locking is used.
- **Real-world formatters.** The whitespace rule is verified on tiny buffers over `a`, `b`, spaces and line breaks. The minimum length (8 by default) is exercised in the smoke test, not enumerated.
