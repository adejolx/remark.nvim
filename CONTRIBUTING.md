# Contributing

remark.nvim is a personal project, and I'm not accepting contributions: no pull requests, patches or feature work.

You're welcome to:

- **Use it** as it is, under the [MIT license](LICENSE).
- **Fork it** and change it however you like. The license lets you modify and redistribute it, including under a different name. Please keep the copyright notice.

It is provided as is, with no promise of support, fixes or compatibility between versions. If you fork it and the fork is useful to you, that's the intended outcome.

To check a fork still works, run the smoke test from the repository root:

```sh
nvim --headless -u NONE --cmd "set rtp+=." -l tests/smoke.lua
```
