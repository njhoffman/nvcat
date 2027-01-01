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
- [x] **The worker prints nothing when `FZF_PREVIEW_LINES` is 0.** (p2) [bug] (added 2026-12-31) (done 2026-12-31 10:55) Reproduced: 80 columns, 0 lines, an 80-line Lua file:
  0 rows from the worker, 80 without it. `run()` in `nvcat_cli.py` reads 0 as unset (a complete document); `preview()` in
  `nvcat_client.py` passes it on as a viewport of 0 rows. The client also skips `run()`'s fitting of the size to 10-500 columns and 1,000
  rows. At 80x1500 the worker timed the client out (`cancelled` in its stats) and nvcat rendered alone. Fit the size in one place for
  both, or leave sizes out of range to nvcat, and add these sizes to the byte-identity tests in `tests/worker.bats`.
  Done in 0.55.3: the client leaves sizes outside 12-500 columns and 1-1,000 rows to nvcat.
- [x] **The worker ignores a relative `NVCAT_CONFIG`.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 12:07) Reproduced: with `NVCAT_CONFIG=rel.toml` (`color = "never"`) plain nvcat prints
  no color and the worker prints it, as it runs in `/` and finds no such file. Relative `NVCAT_THEME` and the other path keys should have the
  same problem. `client_variable()` also leaves out `PATH`, which picks the default `nvim`. Send the client's directory and resolve
  against it, or make the paths absolute in the client.
  Done in 0.56.1: the client leaves such settings to nvcat; `PATH` counts when it finds another nvim. Relative paths inside config.toml are not covered.
- [x] **Highlight a line, with context above it, for grep previews.** (p2) [feature] (added 2026-12-31) (done 2026-12-31 12:28) The README's `rg | fzf` recipe passes `--start-line {2}`: the match
  is the first row, with nothing above it and nothing marking it. bat has `--highlight-line`. Add `--highlight-line N` (a line
  highlight in Neovim) and a way to place that line in the middle of the viewport; Neovim knows the screen rows, so wrapping and
  virtual lines do not shift it as they do fzf's `+{2}`. The worker's client has to serve both switches, or these previews miss it.
  Done in 0.57.0. `--highlight-line N`, centred unless `--start-line` is given, in prints, previews, the worker and the pager.
- [x] **Read input that already has ANSI colors.** (p2) [feature] (added 2026-12-31) (done 2026-12-31 12:28) `git diff --color | nvcat` shows `^[[31mred^[[0m` as text, so nvcat cannot be `PAGER`,
  `GIT_PAGER` with delta, or `MANPAGER`, which nvimpager (that nvcat replaced) could. Parse SGR into extmarks and drop every other sequence, so
  that the terminal-safety rule holds. From nvimpager: color still on at the end of the input must be drawn (nvimpager#112); take
  colors 0-15 from the theme's `terminal_color_N` (#111); one mark per sequence is slow for delta's output (#113: 135,000 sequences in
  12,800 lines), so merge equal neighbours. Decide first: detect it, or ask for a switch.
  Done in 0.57.0. From a pipe by itself, from a file with `--ansi` (`ansi.py`). A log file's escapes still show as text by default.
- [x] **Line numbers in printed output.** (p3) [feature] (added 2026-12-31) (done 2026-12-31 12:28) The pager has `Alt-n`; `nvcat -c`, viewports and previews have nothing like `cat -n` or bat's
  `--style=numbers`. In Markdown the numbers would be source lines, blank on virtual rows. nvimpager was asked for this twice (#26, #95).
  Done in 0.57.0. `-n`, `--number`, off by default. Under bat nvcat numbers the rows itself, since bat's own config can turn its numbers off.

## Performance

- [x] **The bat fallback reads all of the output before printing any.** (p2) [perf] (added 2026-12-31) (done 2026-12-31 12:07) `fallback_bat()` in `nvcat_cli.py` captures bat's whole output and filters
  it in memory. Measured on a 150 MiB log: nothing printed after 60 s, 450 MiB in Python, and the same with `| head -1`. The files that
  take this path are the large ones. Filter and write in chunks (hold back an incomplete sequence at a chunk's end), and stop bat when
  the reader has gone. Also, stdin is copied to `/tmp` without a limit before any of this, so endless input fills it.
  Done in 0.56.1: `fallback_bat()` yields chunks of whole lines, and bat reads stdin past the first 10 MiB itself.
- [x] **An error in render-markdown waits out the whole budget.** (p2) [bug] (added 2026-12-31) (done 2026-12-31 10:55) When its render callback raises, `on.render` never fires and nvcat waits until
  `--budget` (5 s) or `--timeout` (8 s), then blames the budget. Reproduced at `--columns` 18 to 20 with the table of
  render-markdown#735 ("table unit exceeds column width"). `Renderer.pump()` already has the error in `self.errors`: once one has come and
  no frame follows shortly, fall back at once and name it. This matters for any future bug of the plugin's, not only that one.
  Done in 0.55.3 (`Renderer.check_errors()`): any error Neovim reports goes to bat at once, with its text; 0.2 s for that table.
- [x] **Several printed files start a Neovim each, one after another.** (p3) [perf] (added 2026-12-31) (done 2026-12-31 12:28) `each_file()` forks per file: 1.10 s for eight one-line Markdown files
  against 0.21 s for one (one run each). Render them in one Neovim, as the worker does between documents (`reused`, `nvcat.reset()`), or start the
  next while the current one prints. The sandbox allows one run directory per process, which one Neovim for all would satisfy.
  Done in 0.57.0. Up to four processes render ahead and print in turn. One shared Neovim would have needed one run directory for several files.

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
- [x] **The yank color test can miss the pulse's first color.** (p3) [test] (added 2026-12-31) (done 2026-12-31 14:14) "a yank pulses in NvcatYank's color" failed
  once on Neovim 0.12.6 on a quiet machine, waiting for the exact first color, and then passed 15 of 15. Probably the first fade step came
  before the first redraw; if so, the test should accept any of the early steps.
  Done in 0.57.1, in nvcat: the pulse draws its first color itself. Reproduced with a pause after the yank.
- [x] **Two stale statements in the README's limits.** (p3) [docs] (added 2026-12-31) (done 2026-12-31 04:04) The end of README.md says "there is no
  persistent worker" (`NVCAT_WORKER=1` starts one) and "Released-Neovim compatibility remains unverified" (CI tests
  v0.11.7 and v0.12.6).
  Done in 0.54.1.
- [x] **One invalid byte garbles every other non-ASCII character.** (p2) [bug] (added 2026-12-31) (done 2026-12-31 10:55) Reproduced: a UTF-8 file with a single `\xff` prints `cafÃ©` for `café` on every
  line, since 'fileencodings' falls through to latin1 for the whole file. Logs and cut-off files have such bytes. When the file is
  mostly valid UTF-8, open it with `++enc=utf-8` (Neovim then shows the bad byte as `<ff>`), and keep latin1 for files that are not UTF-8 at all.
  Cover the pager and `--follow`'s `:edit!` too.
  Done in 0.55.3 (`mostly_utf8()` in profile.lua): read again as UTF-8 when it has more valid characters than bad bytes.
- [x] **Widths of 10 and 11 columns take 5 s and end in bat.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 12:07) nvcat accepts 10-500 columns, but Neovim's smallest 'columns' is 12, so the grid
  asked for never comes. Reproduced: `--columns 10` and `11` fall back "over the budget", 12 renders. fzf previews under 12 columns are fitted
  to 10 and stall too. Render at 12 and cut the rows, as `MIN_GRID_ROWS` does for height, or make 12 the minimum.
  Done in 0.56.1: they go to bat at once, which prints at any width; cutting rows drawn at 12 would lose text.
- [x] **The default colors are for a dark background only.** (p2) [feature] (added 2026-12-31) (done 2026-12-31 12:28) Without a theme, plain text is printed in Neovim's dark-background foreground (`#E0E2EA`) on
  the terminal's own background, which is hard to read on a light terminal. An embedded Neovim has no terminal to ask, so 'background' stays dark.
  Add a `background` key (`dark`, `light`, `auto`); `auto` asks the terminal (OSC 11, with a short limit) where there is one, and reads
  `COLORFGBG` otherwise. fzf previews have no terminal to ask, so they need the key.
  Done in 0.57.0. `background = auto`, `dark` or `light`: auto asks the terminal, then reads COLORFGBG, else dark.
- [x] **Colors for terminals without 24-bit color.** (p3) [feature] (added 2026-12-31) (done 2026-12-31 12:28) `Renderer.sgr()` writes only `38;2`/`48;2`, whatever the terminal. The Linux console and other
  terminals without truecolor show wrong colors or none. Map to the 256 or 16 colors by a `color_depth` key; do not guess from `COLORTERM`
  in a pipe or a preview, where it is often missing.
  Done in 0.57.0. `color_depth = 24bit`, `256` or `16`. It does not guess from the terminal.
- [x] **Tables without a closing pipe are shown raw.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 14:46) GitHub renders `| a | b` rows with no last `|`; render-markdown does not
  (render-markdown#673, open). Reproduced with v8.15.0. Follow the issue; a fix in nvcat would have to change the text, which it must not.
  Done in 0.58.0 without changing the text: `M.open_tables()` gives render-markdown's parser the missing pipes. Remove it once #673 is fixed.
- [x] **A table on a document's first line has no top border.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 17:42) Neovim does not draw virtual lines above line 1,
  where render-markdown puts it. Where the header's cells must wrap, the whole header stays raw. Reproduced with `| a | b |` tables too.
  Done in 0.58.2: `M.show_above()` and `M.show_first()` have Neovim show those lines (`topfill`). The raw header was render-markdown's rule for the
  row with the cursor, which printed output now leaves out (`M.show_replaced_rows()`); it also hit `--start-line` on any wrapped row.
- [x] **A table row with only empty cells breaks the table and what follows.** (p2) [bug] (added 2026-12-31) (done 2026-12-31 18:24) With `|   |   |   |` as a row, all the
  table's rows are raw, and so is the next heading. The Markdown grammar makes an ERROR node of it (reproduced in plain Neovim, with its own
  parser and with an installed one), so the fix belongs there; see whether the tree can be parsed around it until then.
  Done in 0.58.3: where a parse fails, `M.mend_tables()` has the parser read such cells with a letter in them, in a text of the same length. A cell
  without even a space (`|x|||`) leaves only its own row raw.
- [x] **A table without rows has no bottom border.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 18:24) GitHub shows a header alone as a table. render-markdown draws the bottom
  border below the last row, and here the header is the first and the last.
  Done in 0.58.3: `M.border_headers()`.
- [x] **The pager shows a wrapped table row raw while the cursor is on it.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 18:24) render-markdown does so on purpose, and with
  the cursor in the middle of the screen it happens while scrolling through such a table. A search match or a selection in the row shows only
  in the raw text. Decide: keep it, or show it raw only for a search or in visual mode.
  Done in 0.58.3: raw only for a search match under the cursor and in visual mode. render-markdown's way to hide such rows made paging skip most of a
  long table, so the pager draws them in their place (`M.show_replaced_rows()`), which needs Neovim 0.13. Before it, both are as they were.
- [x] **Table rows with too few or too many cells are shown raw.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 18:54) GitHub fills up a short row with empty
  cells and drops what is too much; render-markdown leaves such a row out of the table, which breaks its box.
  Done in 0.58.4: `M.open_tables()` gives render-markdown a row with the header's number of cells, and has it drawn as one whose cells wrap. A line
  without any pipe stays text: GitHub makes a row of it, but it most often is the text below a table.
- [x] **A table row drawn whole loses a quote's text color.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 21:19) In a block quote, a row whose cells wrap, or that has too
  few or too many cells, has the color of plain text: render-markdown draws it from the cells' own highlights, without the quote's.
  Done in 0.58.5: render-markdown notes a highlight of several lines on the first of them only; `M.color_quoted_rows()` adds the quote's to the others.
- [x] **Links in a table row drawn whole cannot be clicked.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 22:50) Where a row's cells wrap, or it has too few or too many, its
  links are colored but have no OSC 8 target (in 0.58.1 too). The row is virtual text, which cannot carry an extmark's `url`; nvcat would have to
  mark the link in the highlight and put the target in when it writes the cells.
  Done in 0.58.6 for printed output and previews: `M.link_drawn_rows()` marks a link's cells with an underline color of its own, and nvcat_cli.py puts the
  target in its place. Not in the pager, which Neovim draws: it takes a `url` only for buffer text or text laid over it, and refuses one in `nvim_set_hl`.

## Pager keys and display

- [x] **Stopped following can go on for good.** (p2) [bug] (added 2026-12-31) (done 2026-12-31 10:55) In `M.follow` (`profile.lua`), a file event queues `reload(); watch()`. When `stop()` runs before that
  callback does, `watch()` starts a new watcher that nothing stops. Reproduced headless with `M.follow` itself: after `stop()` another watcher started,
  later writes still triggered it, and `M.signature` was overwritten with the old file's. So on a busy log `Alt-f` may not stop, and `L`/`H` may
  reload the file now shown when the other one changes. Set a `stopped` flag in `stop()` and check it in `reload()`, `watch()` and the
  timer. The headless reproduction makes a test that fails every time.
  Done in 0.55.3: a `stopped` flag.
- [x] **`gx` opens the browser inside the sandbox.** (p2) [bug] (added 2026-12-31) (done 2026-12-31 11:36) Neovim's default `gx` works in the pager, but what it starts inherits Landlock and nvcat's temporary
  XDG directories. Reproduced with a stand-in `xdg-open`: `XDG_CONFIG_HOME` was `/tmp/nvcat-PID-*/config` and `$HOME` was not writable. A
  browser not yet running would start with an empty profile or fail, and its files go when the pager quits. Hand the URL to the
  process outside the sandbox, as `Ctrl-e` does (`edit_loop()`), without quitting the pager; apply `link_schemes`; list the key under
  `Ctrl-/`. Until then, map `gx` to a message.
  Done in 0.56.0: the url goes through a named pipe in the run directory to `edit_loop()`, which checks it again (`open_link()`).
- [x] **Several files: a binary or oversized one opens as raw text.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 12:07) For one file `run()` sends binary input and anything over 10 MiB to bat; `several()` checks
  neither before the pager. Reproduced: `nvcat --paging=always doc.md bin.dat`, then `L`, shows the ELF bytes. Show a one-line notice in that buffer instead.
  Done in 0.56.1: a notice (`unpageable()`).
- [x] **A document exactly as tall as the terminal loses its first row.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 12:07) From the code, not reproduced: `run()` prints when `total_height <= lines`, and
  `should_page()` pages only above `lines`, but the prompt that follows takes a row or more and scrolls the top away. Page from `lines` rows
  on, and consider a key for prompts of several rows.
  Done in 0.56.1: reproduced and fixed. No key for prompts of several rows, until someone needs it.
- [x] **Show piped input in the pager as it arrives.** (p3) [feature] (added 2026-12-31) (done 2026-12-31 12:28) stdin is read to its end first, so `make 2>&1 | nvcat` shows nothing until make is done. nvimpager
  has an open pull request for this (nvimpager#114: a screenful decides between printing and paging, then a FIFO feeds the buffer). For nvcat: the process
  outside the sandbox appends to the copy, and `--follow` reads it; that would also give `--follow` for stdin.
  Done in 0.57.0. Paged once a screenful has come and the input goes on for 0.15 s; a process outside the sandbox appends to the copy.

## Portability and repeatable validation

- [x] **`~` in the `nvim` key is not expanded.** (p2) [bug] (added 2026-12-31) (done 2026-12-31 10:55) `config.example.toml` suggests `nvim = "~/.local/bin/nvim"`, which fails with "Neovim executable not found" although the
  file exists (reproduced). `nvim` is a `string` key, and only `path` keys go through `expand()` in `config.py`. From the code, `editor` and `pager` have the same
  problem. Expand `~` and variables in the first word of each, and test the example file's own values.
  Done in 0.55.3: `~` and variables, in the command's name of all three keys.
- [x] **Test against render-markdown v8.15.** (p2) [test] (added 2026-12-31) (done 2026-12-31 12:07) CI pins 8e87953 (v8.14.0-2); this machine runs v8.15.0-1, and the README still says "tested with v8.14.0-2" and mini.icons
  v0.18.0-5 (installed: -8). v8.15 adds grid tables and changes borders. Move the pins in `tests/ci-setup`, the README's table and the SYNTAX.md
  samples together, to a commit with 980585a (the fix for render-markdown#735) or the release after it. Consider running the nightly workflow
  on the plugin's main branch too, as it does for Neovim.
  Done in 0.56.1: pinned at 980585a (v8.15.0-3), and the nightly workflow has a job with the plugins' newest commits.
- [x] **nvcat does not run without Landlock.** (p3) [feature] (added 2026-12-31) (done 2026-12-31 12:28) `restrict_writes()` raises where the kernel or a container has no Landlock, and nothing renders. Decide: keep
  refusing, with a message that says so and `--check` reporting it as an error (it prints "unavailable" and then "ok"), or a `sandbox = "optional"` key
  that warns and goes on. Not silently: "never changes its input" rests on it.
  Done in 0.57.0. `sandbox = "optional"` warns and goes on. The default still refuses, and `--check` fails.
- [x] **Find plugins of a Neovim run with `NVIM_APPNAME`.** (p3) [feature] (added 2026-12-31) (done 2026-12-31 12:28) `config.defaults()` looks only under `~/.local/share/nvim`. With `NVIM_APPNAME=lazyvim` the plugins and parsers
  are in `~/.local/share/lazyvim`, and every path has to be set by hand. Use the variable for the defaults of `plugin_dirs` and
  `parser_dir`; `isolated_environment()` can go on hiding it from Neovim. The worker's client has to pass it on.
  Done in 0.57.0. Done as described.
- [ ] **neovim#43655 rewrites the hook that `index_conceal` patches.** (p3) [chore] (added 2026-12-31) The open pull request drops `_on_conceal_line`, adds conceal for 32 rows at a time and lets a
  long parse go on asynchronously. If it lands in 0.14, `index_conceal` may be unnecessary, or serve single rows nobody asks for, and
  `_ts_force_sync_parsing` may mean something else. When it merges, run `benchmarks/compare` with `NVCAT_HIGHLIGHT_INDEX=0` and drop the index if it no longer pays.
  Checked 2026-12-31 with a build of the pull request (a11f4a7, and ffe5913 but for speed), still open: the index turns itself off, 72 files print the same, and
  `_ts_force_sync_parsing` still forces one parse. It is as fast without the index as today's 0.14 with it (benchmarks/large.md 1223 and 1232 ms; today's
  without it 1817 ms). So once it merges and nvcat asks for a 0.14 with it, `index_conceal`, `parse_ahead` and their tests can go.
- [ ] **fzf did not exit on Esc once in CI.** (p3) [bug] (added 2026-12-31) In the run for 0.58.4, on Neovim 0.12.6 (`fzf: scrolling, file changes...`):
  fzf 0.74.5 was still there 10 s after the key, on a machine that was not slow. Not reproduced in about 90 runs of the test, some with the key
  sent during a render, nor in 451 of the same keys with `cat` as the preview. On a failure the test now prints fzf's processes, its answer to a
  key and its goroutines: read those first, to tell a lost key from a hang, and nvcat's part from fzf's.
  Caught once locally since, in about 790 runs in containers: fzf does not hang. All its goroutines wait for something to do, the one that reads the keys in
  a blocking `read()` of the terminal, and neither Esc nor a `z` 10 s later reaches it. No preview process was left. nvcat changes the terminal's modes
  only in the foreground, which a preview is not. The test now also prints the terminal's modes and its unread bytes: see whether it is in canonical mode.

## Terminal safety

- [x] **bat's output can carry invisible and right-to-left controls.** (p3) [bug] (added 2026-12-31) (done 2026-12-31 12:07) Neovim shows U+202E, U+2066 and U+200B as `<202e>` and so on; a file that goes to bat prints them as they
  are (reproduced through `nvcat-dispatch`), so its text can read differently from its bytes (Trojan Source). bat 0.27 has `--sanitize=always`, which
  replaces them. Use it where bat has it, else extend `UNSAFE_*` in `nvcat_cli.py` and gen-dispatch's sed scripts; a joiner inside an emoji is legitimate.
  Done in 0.56.1: nvcat's own filters replace them; `--sanitize` would show a log's colors as noise.
- [x] **Landlock could also stop network access and signals.** (p3) [feature] (added 2026-12-31) (done 2026-12-31 12:28) `readonly.py` handles file writes only. From ABI 4 it can deny TCP bind and connect, from ABI 6 signals and abstract sockets
  outside the sandbox. A renderer of untrusted documents needs none of these. The external pagers, the clipboard tools and `gx` run in it too, so check
  those first; apply it only where the ABI has it.
  Done in 0.57.0. Only for the Neovim that prints or previews; the pager keeps both.

## Filetype support

- [x] **Render `.qmd`, `.Rmd`, `.mdx` and notebooks as Markdown.** (p3) [feature] (added 2026-12-31) (done 2026-12-31 12:28) `.qmd` and `.Rmd` route to Neovim's `quarto` and `rmd`, and `.qmd` prints as raw text; `.mdx` goes to bat from the router and prints raw from
  nvcat. render-markdown can draw all three: load them with the Markdown parser, keeping `{r}` fences colored as R. `.ipynb` goes to bat as JSON;
  turning its cells into Markdown is a larger step (outputs, images), to decide on its own.
  Done in 0.57.0. `.qmd`, `.Rmd`, `.smd` and `.mdx`; notebooks are an item of their own, below.
- [x] **Render Jupyter notebooks.** (p3) [feature] (added 2026-12-31) (done 2026-12-31 14:46) `.ipynb` is JSON: nvcat would convert its cells to Markdown with
  fenced code and text outputs first. Split from the `.qmd`, `.Rmd` and `.mdx` item.
  Done in 0.58.0 (`notebook.py`), with text outputs up to 50 lines and a placeholder for each image.
