# Next Steps

nvcat renders Markdown and about 400 other filetypes with the user's Neovim appearance, as cat, pager and fzf
preview. Preserve that output while cutting preview latency and keeping it portable to other machines.

Reviewed: 2026-12-31

## CLI and fzf integration

- [x] **Remove `index_highlighter` once no supported Neovim lacks neovim#42735.** (p3) [chore] (added 2026-11-09) (done 2026-12-31 04:34) Builds before the
  fix (0.12 releases, dev builds before 2026-11-07) still use it. When the minimum Neovim has the fix, delete
  it, `tests/highlighter.bats` and `benchmarks/highlighter`, and the README and PERFORMANCE notes.
  Checked 2026-12-31: 0.12.7 and 0.13.0 have the fix, 0.11 never used the index, so only 0.12.0-0.12.6 still need it. It can go
  once nvcat asks for 0.12.7 where it runs on 0.12, or accepts slower tables there (the output is the same).
  Done in 0.55.0, by accepting slower tables on 0.12.0-0.12.6. `tests/highlighter.bats` stays for `index_conceal` (0.14).
- [x] **`cat` shows several files with bat.** (p2) [feature] (added 2026-12-31) (done 2026-12-31 01:19) Done in 0.49.0 and
  ~/.shell 0.279.0. For `cat conf.d/*.conf`, `~/.shell/scripts/bat-dynamic` tries
  nvcat for exactly one file; several go to bat, which has no colors for most `.conf` files. nvcat prints several files
  unpaged, with nothing between them to say which is which, and refuses `-p` and `--follow` with more than one. Decided:
  one nvim pager with a buffer per file (`L` next, `H` previous, the count in the status line); `-c` prints them with a
  heading each. bat-dynamic then passes several on.
- [x] **gen-dispatch writes its outputs in place.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 04:04) `gen-dispatch` rewrites `nvcat-dispatch` and
  `filetypes.bat.json` with `write_text`, so a preview, or a second test run in the same checkout (setup_suite regenerates
  both), can read a truncated file. Write a temporary file beside each and `os.replace` it.
  Done in 0.54.1.

## Performance

- [ ] **cuda query compilation.** (p3) [perf] (added 2026-10-31) `vim.treesitter.start` takes ~245 ms of cuda's ~300 ms (inherited
  cpp/c queries; 2026-11-03, was ~390 ms) against ~130 ms total with `--syntax regex`. Consider a per-filetype `syntax` key in filetypes.json, or
  a trimmed query.
- [ ] **Report the injected-tree race to Neovim.** (p3) [chore] (added 2026-11-07) An asynchronous parse racing a synchronous one leaves
  regions without a tree while `is_valid()` reports them parsed; only `invalidate()` repairs it. Needs a minimal
  reproduction without nvcat and render-markdown. Once fixed upstream, nvcat can drop `_ts_force_sync_parsing`.

## Rendering fidelity and larger documents

- [x] (p3) [test] (added 2026-10-26) (done 2026-12-31 04:04) Qualify transparent backgrounds, combining characters, emoji, and wide glyphs in more terminal/font combinations.
  0.21.0 tests the output cells (`tests/reference.bats`: one emission per wide glyph, combining marks on
  their base, a wide glyph wrapping whole, `49` for the default background). Left: looking at the output in
  each terminal and font, which needs a person; record the combinations in the README.
  Done in 0.54.1 with screenshots of Kitty, Alacritty (also in tmux) and xterm, two fonts each: README, "Terminals and fonts".
- [x] **Joined emoji shift the rest of their row in Alacritty, tmux and xterm.** (p3) [feature] (added 2026-12-31) (done 2026-12-31 04:34) They draw `❤️`,
  `👍🏽` and `👩‍💻` in 1, 4 or more columns where Neovim counts 2, so table borders after them are out of line (Kitty agrees with
  Neovim). In output to a terminal, nvcat could set the column after such a cluster (`CSI n G`); not in pipes, less or fzf.
  Done in 0.55.0 (`placed()` in nvcat_cli.py): save the cursor, draw, restore it and move on. Seen in Alacritty, tmux, xterm, Kitty.
- [x] **Tests run headless Neovim with no time limit.** (p2) [test] (added 2026-12-12) (done 2026-12-31 04:04) `tests/highlighter.bats` starts
  `nvim --headless ... -c "luafile check.lua" -c qall` directly (line 302, the `matchable_patterns` test; line 19 too).
  When the code under test loops, Neovim never reaches `qall`. Five such Neovims from runs on 2026-12-11 12:45-12:51
  (default, v0.11.7 and v0.12.6 builds) were orphaned when the runs were stopped and spun a core each for 12 hours,
  until killed by hand; a busy Lua loop ignores SIGTERM, so they needed SIGKILL. Wrap each in
  `timeout -s KILL N` (or a helper that does), so a hang fails its test and leaves nothing running; consider having
  the "Neovim left running" check cover these direct calls too.
  Done in 0.54.1: `headless` in `tests/highlighter.bats` kills it after 60 s. The other direct calls had a limit already.
- [x] **A run directory is sometimes still left in `/tmp`.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 04:34) 11 `/tmp/nvcat-*` without an owner in one night, about one
  per run of the full suite: empty, or with an `nvim.log` of two warnings from a Neovim that was starting ("Failed to start
  server: permission denied"). Probably it writes the log, and makes the directory again, after `cleanup_child()` has removed it
  and gone: that Neovim was not registered yet. Find which test leaves one; perhaps register the PID sooner, or have the
  child look once more a second later. `tests/robustness.bats` "a Neovim that outlives a SIGKILLed nvcat" fails when another
  run leaves one meanwhile, since `run_dirs` counts everybody's.
  Done in 0.55.0. It was the pager: its Neovim starts a server, which was not registered and wrote its log after the removal. The
  cleanup now also stops what runs in the directory; 40 pagers killed while starting left none. The directory's name has nvcat's PID.
  The one per suite run was the worker test "a worker killed outright", which also killed the process that removes the directory.
- [x] **Test on Neovim 0.12.7 and 0.13.0.** (p2) [test] (added 2026-12-31) (done 2026-12-31 04:34) Both are out, 0.13.0 as the latest release, but CI and
  `tests/nvim-versions` pin 0.11.7 and 0.12.6. Add their digests, the CI matrix entries and the README's list.
  Done in 0.55.0: pinned, in the CI matrix and the README; the suite passes on 0.11.7, 0.12.6, 0.12.7 and 0.13.0.
- [ ] **The yank color test can miss the pulse's first color.** (p3) [test] (added 2026-12-31) "a yank pulses in NvcatYank's color" failed
  once on Neovim 0.12.6 on a quiet machine, waiting for the exact first color, and then passed 15 of 15. Probably the first fade step came
  before the first redraw; if so, the test should accept any of the early steps.
- [x] **Two stale statements in the README's limits.** (p3) [docs] (added 2026-12-31) (done 2026-12-31 04:04) The end of README.md says "there is no
  persistent worker" (`NVCAT_WORKER=1` starts one) and "Released-Neovim compatibility remains unverified" (CI tests
  v0.11.7 and v0.12.6).
  Done in 0.54.1.
