# Next Steps

nvcat renders Markdown and about 400 other filetypes with the user's Neovim appearance, as cat, pager and fzf
preview. Preserve that output while cutting preview latency and keeping it portable to other machines.

Reviewed: 2026-12-31

## CLI and fzf integration

- [x] **Large tables hang rendering: `nvcat SYNTAX.md` times out.** (p1) [bug] (done 2026-10-31 20:04) Two causes, both fixed for
  viewports: Neovim's `conceal_lines` hook (dropped from the Markdown highlights query in `profile.lua`) and
  render-markdown's debounce dropping the post-resize update (`config.debounce = 0`).
- [x] **Complete output of very large tables is still too slow.** (p1) [perf] (done 2026-10-31 15:55) Mitigated: two forced redraws
  removed and the grid pre-sized (2-3x faster), and output over `--budget` falls back to bat. The underlying
  cost is in Neovim (rows x injected trees); see the two items below.
- [x] **Patch the Tree-sitter highlighter at runtime.** (p3) [perf] (done 2026-11-03 10:12) In `profile.lua`, wrap
  `TSHighlighter`'s per-line path (`for_each_highlight_state` from `on_range_impl`) with a row-indexed lookup
  of tree root ranges built once per `on_win`, so each line visits only intersecting trees. Would let
  `SYNTAX.md`-sized tables render instead of falling back. Fragile: private internals of a dev build, so
  feature-detect the fields, keep the unpatched path as fallback, and add a test that fails loudly when the
  internals change. Prefer the upstream fix if it lands.
- [x] **File the Neovim issue.** (p2) [chore] (done 2026-11-03 18:07) Filed 2026-11-03 as
  https://github.com/neovim/neovim/issues/42675 (the redraw path; the `conceal_lines` half is already #39699).
  Text and scripts in `docs/upstream/neovim-treesitter-injection-cost.md`.
- [x] **Drop `index_highlighter` once Neovim fixes #42675.** (p3) [chore] (done 2026-11-09 14:08) Keep it off for the fixed versions
  (`tests/highlighter.bats` expects `on` for 0.12+) and drop the workaround notes. Fixed by neovim#42735;
  0.35.0 detects it (`root_range` in `prepare_highlight_states`) and reports `not needed`.
- [x] **A long Markdown file spends the whole budget measuring.** (p2) [bug] (added 2026-12-11) (done 2026-12-11 07:25) `--all` on 3,200 lines of Markdown takes 6.4 s to fall
  back to bat (3.3 s through `nvcat-dispatch`): after drawing 1,000 rows, `M.info()` measures the rest, 4.3 s on Neovim 0.14.
  Pass `max_height` of `MAX_ROWS + 1` for complete output as well: the answer is "too tall" past that.
  Done in 0.37.4: 3,200 lines fall back after 1.2 s instead of 6.3 (with the next item).
- [x] **Hitting `--budget` or `--timeout` wastes another second.** (p2) [bug] (added 2026-12-11) (done 2026-12-11 07:25) `Renderer._close` sends `qa!` and waits up to 1 s for a
  Neovim that is busy, which is why the limit was hit (`close` 1005 ms in `--timings`). Kill it at once in that case.
  Done in 0.37.4: `Renderer.waiting` tells that a wait was cut short, and `_close` then kills.
- [x] **After one query warning the worker serves nothing.** (p2) [bug] (added 2026-12-11) (done 2026-12-11 08:25) `M.reset()` keeps `M.warnings`, and the worker refuses any render
  that has warnings, so one file with a broken query makes every later preview render twice until the worker restarts.
  Confirmed on one Neovim: a kdl warning came back for a justfile. Clear them in `reset()`, but report each again when it recurs.
  Done in 0.37.7.
- [x] **Three inputs end in a Python traceback.** (p3) [bug] (added 2026-12-11) (done 2026-12-11 08:25) `--pager ' '` (IndexError in `hyperlinks()`), `nvcat '~nosuchuser/x'`
  (RuntimeError, `expanduser()` outside the `try` in `input_path`) and `plugin_dirs = 3` in the config (TypeError).
  Done in 0.37.7.
- [x] **nvcat killed while starting can leave its `/tmp/nvcat-*` directory.** (p3) [bug] (added 2026-12-11) (done 2026-12-11 11:07) 1 of 60 runs sent SIGKILL during startup left
  one, and fzf cancels previews all the time. Probably Neovim writing `nvim.log` while the cleanup child removes the directory,
  before its PID is registered. Retry the removal, or register the PID sooner.
  Done in 0.39.0: the removal is retried, and the cleanup process starts before the directory is made. None left by 1,200
  runs killed at random times.
- [x] **Non-Markdown stdin falls back to bat as Markdown.** (p3) [bug] (added 2026-12-11) (done 2026-12-11 11:07) Input with `vim: ft=lua` over a limit is shown by bat from
  `stdin.md`, with Markdown colors. Pass `--language`, or name the file after the filetype.
  Done in 0.39.0 (`--language`, where bat knows it).
- [x] **The worker misses some environment changes.** (p3) [bug] (added 2026-12-11) (done 2026-12-11 08:25) `client_variable` in `nvcat_client.py` leaves out `XDG_DATA_HOME` and
  `PATH`, which decide the plugins, the parsers and the `nvim` found, so a running worker keeps the old ones. From reading.
  Done in 0.37.7 for `XDG_DATA_HOME`. Not `PATH`: shells differ in it, and each change would restart the worker.
- [x] **A terminal over 500 columns or under 10 is refused.** (p3) [bug] (added 2026-12-11) (done 2026-12-11 08:25) `COLUMNS=600 nvcat FILE` prints "Supported dimensions".
  Clamp a detected size; refuse only an explicit `--columns` or `--lines`.
  Done in 0.37.7.
- [x] **Use the worker for fzf previews by default?** (p3) [feature] (added 2026-12-11) (done 2026-12-11 11:54) large.md takes 135 ms from a warm worker against 700. A decision:
  it keeps a Neovim of up to 200 MiB running for 10 minutes, so perhaps only in `nvcat-dispatch` and `examples/`.
  Done in 0.40.0: on for previews through nvcat-dispatch, `NVCAT_WORKER=0` turns it off; an updated nvcat gets a new worker.
- [x] **`nvcat <(command)` fails.** (p3) [feature] (added 2026-12-11) (done 2026-12-11 11:07) Process substitution and other pipes give "broken symbolic link to pipe". Read
  them as stdin is read.
  Done in 0.39.0, for the pipes of a shell; a named pipe, which can block, is still refused.
- [x] **nvcat takes one file.** (p3) [feature] (added 2026-12-11) (done 2026-12-11 12:38) `nvcat a b` is a usage error, where cat and bat print both.
  Done in 0.41.0: one after another, without paging.
- [x] **DEVELOPMENT.md lists only some of the code.** (p3) [docs] (added 2026-12-11) (done 2026-12-11 11:26) The runtime table lacks `config.py`, `filetypes.py` and the worker's
  two files, and the syntax check parses `nvcat` and `readonly.py`, not `nvcat_cli.py`.
  Done in 0.39.1.
- [x] **Help in the help format, with a man page and completions from one spec.** (p2) [feature] (added 2026-12-12) (done 2026-12-12 00:39)
  `nvcat --help` is argparse's layout and reads the config for its color; nvcat-dispatch has no help; there is no man
  page. Bring both commands to help-format v1 (`~/.claude/CLAUDE.md`): help, man page, README usage and the bash, zsh
  and fish completions generated from one spec, with a test that fails when one drifts.
  Done in 0.46.0: `nvcat_spec.py`, `nvcat_help.py`, `tests/help.bats`.
- [x] **Remove `index_highlighter` once no supported Neovim lacks neovim#42735.** (p3) [chore] (added 2026-11-09) (done 2026-12-31 04:34) Builds before the
  fix (0.12 releases, dev builds before 2026-11-07) still use it. When the minimum Neovim has the fix, delete
  it, `tests/highlighter.bats` and `benchmarks/highlighter`, and the README and PERFORMANCE notes.
  Checked 2026-12-31: 0.12.7 and 0.13.0 have the fix, 0.11 never used the index, so only 0.12.0-0.12.6 still need it. It can go
  once nvcat asks for 0.12.7 where it runs on 0.12, or accepts slower tables there (the output is the same).
  Done in 0.55.0, by accepting slower tables on 0.12.0-0.12.6. `tests/highlighter.bats` stays for `index_conceal` (0.14).
- [x] **Non-numeric fzf size variables give a raw ValueError.** (p3) [bug] (done 2026-10-31 18:40) `int(os.environ["FZF_PREVIEW_COLUMNS"])`
  in `nvcat` main() prints `invalid literal for int()`; report which variable was bad instead.
- [x] **less shows Nerd Font icons as `<U+F0CA3>`.** (p1) [bug] (done 2026-10-31 16:27) less treats Private Use Area code points as
  non-printable; `page()` now sets `LESSUTFCHARDEF` for those ranges unless the user has one.
- [x] (p2) [feature] (done 2026-10-31 14:55) Add `--version` and keep its output consistent with the release tag.
- [x] (p3) [docs] (done 2026-10-31 14:55) Provide a checked-in mixed-file fzf integration example with bat fallback and resize refresh.
  `examples/fzf-files`.
- [x] (p2) [test] (done 2026-10-31 14:55) Verify Markdown aliases, uppercase extensions, symlinks, empty files, and renderer failures.
- [x] (p2) [bug] (done 2026-10-31 14:55) Review selection parsing for filenames containing literal pipes or display separators.
  nvcat parses no selection; fzf quotes `{}`. A leading `-` needed `--` in the README example, and grep
  matches are split on a tab instead of `:` (`tests/fzf.bats`).
- [x] **nvcat-dispatch takes a file named `--print` as its flag.** (p3) [bug] (done 2026-11-03 02:48) `gen-dispatch` checks
  `$1 == --print` and accepts no `--`; have it skip a leading `--` and document `nvcat-dispatch -- {}`.
- [x] (p2) [docs] (done 2026-10-31 14:55) Clarify full-document versus viewport behavior and how scrolling interacts with each mode.
- [x] (p2) [feature] (done 2026-10-31 14:55) Define readable fallbacks for input, row, and timeout limits.
- [x] **`cat` sends only Markdown to nvcat.** (p2) [bug] (done 2026-11-02 19:59) The `cat` alias runs `~/.shell/scripts/bat-dynamic`,
  which hard-codes `*.md | *.markdown | *.mdown | *.mkd` and never consults `nvcat-dispatch`, so
  `cat justfile` (and every other filetypes.json entry, plus `.mdwn`/`.mkdn`) goes to bat as plain text even
  though `nvcat-dispatch --print justfile` answers `just`. Fix in bat-dynamic (dotbare): ask
  `nvcat-dispatch --print "$1"` and exec `nvcat --all --filetype "$ft"` on a match. Done in bat-dynamic
  (~/.shell 0.50.0; `--` before the file since 0.62.1).
- [x] **Filetype from modelines.** (p2) [feature] (done 2026-11-03 11:42) `notes.txt` ending in `# vim: ft=markdown` goes to bat:
  `profile.lua` sets `modeline=false` (a modeline can set any option) and `vim.filetype.match` ignores
  modelines. Parse `vim:`/`vi:`/`ex:` modelines for `ft`/`filetype` (else `syn`/`syntax`) ourselves, in both
  `nvcat-dispatch` and `filetypes.detect()`, passing only the filetype. Done in 0.17.0: first and last line,
  the modeline beats the name and bat's claims, `syn=` when there is no `ft=`, and a filetype nvcat does not
  render is ignored. The router reads files under 512 lines with `mapfile` (a `tail` fork cost 2-3 ms).
  0.18.0: "does not render" became "Neovim cannot highlight", after `fzfrc`'s `# vim:syn=bash:ft=` went to
  bat as plain text (bash is bat's, not one of nvcat's filetypes).
- [x] **examples/fzf-files without a generated router.** (p3) [bug] (done 2026-11-03 20:13) Since 0.16.0 a checkout has no
  `nvcat-dispatch` until `just install` or `just dispatch`; the example then shows a "No such file" error
  in every preview. Check for it at start and print the command to run (or run `./gen-dispatch`).
  Done in 0.23.0: it says what to run and exits 1 before fzf starts.
- [x] **`--lines 1` always times out.** (p2) [bug] (done 2026-11-03 18:07) Neovim's smallest grid is two rows ('lines' minimum 2), so
  `wait_ready` waits for a one-row frame that never comes and the render falls back to bat after `--timeout`
  (any file; also in 0.18.0). A one-line fzf preview window hits it. Attach and resize with at least two rows
  and emit the requested count, with a test for `--lines 1`.
  Done in 0.21.1: the grid has at least two rows (`MIN_GRID_ROWS`) and one is emitted.
- [x] **A Markdown link can inject terminal escapes.** (p1) [bug] (done 2026-11-03 18:07) Since 0.21.0 `ansi()` writes the `url` from
  Neovim's highlight into the OSC 8 sequence unfiltered, and the URL comes from the document. A link such as
  `[x](http://a/<ESC>]0;PWNED<BEL>b)` reaches the terminal with its control bytes intact, so previewing an
  untrusted file can set the window title or send any other sequence, and BEL or `ESC \` ends the OSC early.
  Reproduced 2026-11-03. Omit the hyperlink for a URL with C0, DEL or C1 bytes, whatever `--hyperlinks` says,
  and test ESC, BEL and ST in inline links and autolinks.
  Done in 0.21.1: such a link stays plain text (`CONTROL_BYTES`, `tests/attributes.bats`), and
  `filter_link_urls` in `profile.lua` drops those URLs in the `nvim` pager (`tests/pager.bats`).
- [x] **A Neovim that dies at start can exit 0 with no output.** (p2) [bug] (done 2026-11-03 18:48) A request written to a Neovim that had
  exited raised `BrokenPipeError`, and so did `process.stdin.close()` in `_close()`; the top-level handler took it for a
  closed stdout and exited 0. About 1 run in 10 with a stub that exits at once (6 of 60, 2026-11-03), so a blank
  preview with no bat fallback, and `tests/dependencies.bats` flaked.
  Done in 0.21.2: both report "Neovim exited before completing the preview" with its stderr (60 of 60).
- [x] **`PYTHONSAFEPATH` breaks nvcat.** (p2) [bug] (done 2026-11-03 18:48) `PYTHONSAFEPATH=1` removes the script's directory from `sys.path`, so
  every run ended in `ModuleNotFoundError`, `--version` included (0.18 too, through `import config`).
  Done in 0.21.2: the entry point adds the directory of its real path. `gen-dispatch` and `gen-filetypes` still
  need it unset.
- [x] **`auto` hyperlinks are off when no pager runs.** (p3) [bug] (done 2026-11-03 20:13) `hyperlinks()` checks only the configured
  pager, so `NVCAT_PAGER=more` drops links from piped output, `--lines` viewports and fzf previews too. Use
  `wants_pager()`, which already knows these cases.
  Done in 0.23.0: `hyperlinks()` asks `wants_pager()`.
- [x] **OSC 8 URLs are not normalized.** (p3) [bug] (done 2026-11-03 20:13) The OSC 8 convention limits a URI to bytes 32-126, but
  non-ASCII URLs go out raw, bidi controls such as U+202E included. `[t](<http://c/a b>)` keeps its angle brackets
  and space, so the link is wrong. Strip the brackets and percent-encode the rest.
  Done in 0.23.0: `link_target()` strips the brackets and percent-encodes the rest; `filter_link_urls` does the same
  in the `nvim` pager.
- [x] **A wrapped link is several links.** (p3) [feature] (done 2026-11-03 20:13) A link wrapping over rows gets a separate OSC 8 pair on
  each row, so terminals underline and hover only one part. Add an `id=` per link, per the OSC 8 convention.
  Done in 0.23.0: one `id=` per URI. In the `nvim` pager Neovim writes its own `id`.
- [x] **Verify the README's hyperlink support claims.** (p3) [docs] (done 2026-11-03 20:13) "fzf previews (0.54 and later)" and the list
  of terminals came from memory, not a test; only less 668 was checked. Add OSC 8 to `tests/fzf.bats` or
  reword.
  Done in 0.23.0: fzf's changelog says 0.55, not 0.54; `tests/fzf.bats` checks OSC 8 with an id through fzf 0.74. The README no
  longer names terminals, since none was tested, and gives less 668 as tested instead of "566 and later".
- [x] **Run the fish completion test.** (p3) [test] (done 2026-11-06 10:19) `nvcat completions fish` (0.23.0) has never been loaded in fish: it
  was not installed where it was written, so `tests/completions.bats` skips it. Run that test where fish is installed.
- [x] **Install completions with `just install`.** (p3) [feature] (done 2026-11-06 10:19) `nvcat completions SHELL` only prints a script; each
  user wires it up by hand. Consider a `just completions` that writes it to the shell's standard directory.
- [x] **requirements.txt still says `make deps`.** (p3) [docs] (done 2026-11-03 20:13) It is `just deps` since 0.13.0.
- [x] **Output shown through bat can carry a file's terminal escapes.** (p2) [bug] (done 2026-11-03 21:19) Neovim's grid makes them harmless, but
  bat passes them on: a file with `ESC]0;...BEL` reaches stdout unchanged through `nvcat-dispatch` for a filetype nvcat
  does not handle, and through the fallback over the size limit (reproduced 2026-11-03, bat 0.26.1). The exposure is
  that of plain `cat` or `bat`, but previewing untrusted files is what nvcat is for. `bat --strip-ansi=always` removes
  them there; add it to `fallback_bat()` and `gen-dispatch`, check bat's minimum version for the flag, and test both.
  Done in 0.24.0: bat's flag only acts with color or decorations on and leaves BEL and C1, so nvcat also filters: in Python in
  the fallback, with `sed` in the router. Older bats lose the flag in the router, with a warning from `gen-dispatch`.
- [x] **Error messages print file names raw.** (p2) [bug] (done 2026-11-03 21:19) `nvcat: {argument}: no such file` and the broken-link message
  write control bytes from a name (or a link's target) to stderr, so a crafted name in a directory sends escapes when it
  fails to open (both reproduced 2026-11-03). Escape control characters where errors are printed, including what
  Neovim wrote to stderr.
  Done in 0.24.0: `SafeStderr` wraps `sys.stderr`, which covers argparse and tracebacks as well. The router filters bat's stderr.
- [x] **No way to turn color off.** (p2) [feature] (done 2026-11-03 21:19) `nvcat file | grep x` and `nvcat file > out` carry SGR codes, and
  `NO_COLOR` is ignored, unlike bat and most cat-like tools. Add `--color auto|always|never` and honor `NO_COLOR`. `auto`
  has to keep color in fzf previews, whose stdout is a pipe, and `nvcat-dispatch` has to keep working.
  Done in 0.24.0: default stays always, by decision, so previewers that read a pipe keep working; `auto` is opt-in.
- [x] **Decide which link schemes are clickable.** (p3) [feature] (done 2026-11-06 10:19) `[text](file:///etc/passwd)`, `javascript:` and `ssh://`
  all become hyperlinks, and rendering hides the target behind the text. Consider allowing only http, https and mailto by
  default, with a setting for more. A trade-off, not a clear bug: terminals differ in what they open and whether they ask.
- [x] **Sourcing the zsh completion before compinit prints an error.** (p3) [bug] (done 2026-11-05 23:24) `source <(nvcat completions zsh)` without
  compinit says `command not found: compdef`. The README says to load it after compinit, but the script can check for
  `compdef` and stay quiet, as generated scripts usually do.
- [x] **stdin ignores modelines.** (p3) [feature] (done 2026-11-05 23:39) `printf '# vim: ft=lua\n...' | nvcat -` renders Markdown, because stdin is
  always Markdown and only named files read modelines. Read the modeline from the saved stdin too; `--filetype` remains the
  way to override it.
- [x] **The generated router has unreachable patterns.** (p3) [chore] (done 2026-11-05 23:39) `shellcheck` gives 32 warnings on `nvcat-dispatch`,
  among them `*/*_log` after `*_log` (line 66), which can never match. `gen-dispatch` could drop globs a previous pattern
  of the same `case` covers, for a shorter script and a clean lint.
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

- [x] **One screen of a 600-row Markdown table takes 5 s.** (p2) [bug] (added 2026-12-11) (done 2026-12-11 06:32) `tests/render.bats` "a
  viewport of a 600-row table renders" (`--timeout 3`) fails with Neovim `v0.14.0-dev-5+ga130e44f5a`; `--lines 24`
  took 5.3 s, the complete output (`--all`) 1.8 s. 0.35.1 does the same; check whether the Neovim upgrade brought
  `conceal_lines` or the injection cost back (`highlight_index` is not applied on this build).
  Cause (bisected 2026-12-11 with scratch builds): Neovim PR #42370, conceal-aware 'wrap' (merge 7ad3506fa0, 2026-10-31). Its
  6b98b23694 runs the Tree-sitter `_on_conceal` for each line whose height is measured: a parse plus a walk over all
  injected trees. `M.info()` in `profile.lua` measures the whole document twice, even for a viewport. The merge's parent
  renders the table's viewport in 287 ms, the merge in 3750. Upstream knows the cost (neovim#41913, #36030, both open).
  Done in 0.37.3: a viewport passes `max_height`, one row past the screen. Output identical to 0.37.2 on 291 files (693
  renders); large.md viewport 1836 to 696 ms, in a worker 1618 to 135.
- [x] **Complete output pays Neovim's per-line conceal hook.** (p2) [perf] (added 2026-12-11) (done 2026-12-11 07:45) The same `_on_conceal` costs 362 of
  large.md's 1340 ms with `--all`. It came with e6c73a72e6 in the same PR (1013 to 1431 ms). Dropping the hook is not an option (tried 2026-12-11): it
  is what lets Neovim wrap by the visible width, and without it 76 of the files tried wrapped early, counting hidden `**` and
  link URLs. Its cost is a parse and a walk over all injected trees per row; a faster hook has to keep the same marks.
  Prototype that keeps the output: for a single row, `prepare_highlight_states` takes the trees from an index by row, rebuilt
  when `on_changedtree` fires, instead of walking them all. large.md `--all` 1392 to 1100 ms, the 600-row table 1387 to 825;
  no differences over 291 files. Like `index_highlighter` it patches private functions, so it needs the same feature checks.
  Done in 0.37.5 (`index_conceal`), also invalidated by edits. Output identical on 291 files (1,036 renders).
- [x] **Injected queries cost 180-460 ms per Markdown render.** (p2) [perf] (added 2026-12-11) (done 2026-12-11 13:03) Compiling them is the largest cost
  left in a viewport: JavaScript about 107 ms, SQL 105, Rust 95, Bash 72, Python 50. Highlights are about two thirds, injections a
  third. Dropping the nested injections queries saves 60-180 ms but changes the output. Neovim now also compiles highlights
  eagerly when a child tree is added. `NVCAT_WORKER=1` avoids recompiling.
  Done in 0.41.1 as far as output allows: injection patterns that require a word the document lacks are left out
  (`matchable_patterns`). code.md viewport 480 to 370 ms, a TypeScript file 325 to 220, large.md 360 to 330. The rest is
  the cost of the patterns that can match; the worker pays it once.
- [x] **The next benchmark baseline would be the regressed one.** (p2) [chore] (added 2026-12-11) (done 2026-12-11 06:13) 0.37.1 removed
  `benchmarks/history.tsv`. Restored from `0293d52` in 0.37.2.
- [x] **One screen compiles every fenced language in the document.** (p1) [perf] (added 2026-12-11) (done 2026-12-11 07:25) The installed `markdown` injections query
  marks `html_block` as `injection.combined`, and with any combined pattern Neovim (0.11 to 0.14) scans the whole document for
  injections, whatever range is asked for. Without it, large.md `--lines 40` takes 426 instead of 706 ms, medium.md 413 instead
  of 697, code.md 518 instead of 682. `tune_markdown_queries` in `profile.lua` can drop it with `rewrite_query`. Text stays the
  same; a lone closing tag (`</details>`) loses a color (28 of 1036 renders), so keep the pattern when the document has HTML.
  Done in 0.37.4, without the color change: for a viewport of a document with no line that could start an HTML block, `profile.lua`
  clears the query's `has_combined_injections`. Output identical on 291 files (1,039 renders). Documents with HTML are as before.
- [x] **A long document starts Neovim twice in the terminal.** (p2) [perf] (added 2026-12-11) (done 2026-12-11 08:44) With `--paging=auto`, `run()` renders a screen to see
  whether the document fits, then starts the pager from nothing. First text of large.md after 1413 ms against 820 with
  `--paging=always`, nvcat_cli.py 476 against 333. Skip the probe when the source is clearly taller than the screen (non-Markdown:
  more lines than rows; Markdown can hide lines, so use a margin). The probe also vets `--filetype auto`, which must stay.
  Done in 0.37.8: no probe past the screen, or past four screens for Markdown and where Neovim detects the filetype.
- [x] **Complete output shows nothing until all of it is ready.** (p2) [feature] (added 2026-12-11) (done 2026-12-11 10:19) `nvcat-dispatch` previews use `--all`, so an fzf
  preview of large.md waits about 1.4 s where its first screen takes 0.7. Write the first screen when it is drawn, then the rest;
  fzf shows a preview as it arrives. Decide what happens when the rest hits a limit, since bat cannot replace rows already printed.
  Done for everything but Markdown in 0.38.0 (`Renderer.pages`): screen by screen, so no row limit and no rest to hit it.
  Not for Markdown, tried 2026-12-11: the first screen of large.md came 0.15 s sooner and all of it took 2.6 s instead of 1.1; a
  page renders only its part of a table, so long tables change their column widths; and Neovim 0.14.0-dev-5 crashed in 5 of 6
  runs on README.md (a failed assertion in its marktree, `itr->x->ptr[itr->i]->parent == itr->x`; 0.11.7 and 0.12.6 in none).
- [x] **Setting the filetype twice costs about 20 ms.** (p2) [perf] (added 2026-12-11) (done 2026-12-11 08:11) `:edit` detects the filetype and runs its autocommands, then
  `load()` and `highlight()` in `profile.lua` set it again. Setting it only when it differs: small.md 402 to 380 ms, output the
  same over the corpus; 17 ms of each 50-70 ms worker render. Check filetypes nvcat overrides (helm, htmldjango, i3config).
  Done in 0.37.6 (`set_filetype`). Output identical on 291 files (1,036 renders).
- [x] **argparse imports Python's color support on every start.** (p2) [perf] (added 2026-12-11) (done 2026-12-11 08:11) On 3.14 each `add_argument` calls `_get_formatter`,
  which imports `_colorize`, `dataclasses` and `inspect`, though `HelpParser` turns color off. A stubbed `_colorize` saves 17-21 ms
  (init.lua 144 to 127). Override `_get_formatter` in `HelpParser` while options are being added; parsing common previews without
  argparse would save about 15 more.
  Done in 0.37.6 (`ValidationFormatter`), which keeps the checks of the help strings.
- [x] **A document over 1,000 rows is rendered in full, then discarded.** (p2) [perf] (added 2026-12-11) (done 2026-12-11 08:44) `--all` on a 6,000-line Python file takes 700 ms
  to print what bat prints in 257. Outside Markdown every line takes at least a row, so a longer file can go to bat at once.
  The fallback also runs `bat --help` each time (7 ms, `bat_strips_ansi`); `gen-dispatch` could record the answer.
  Done in 0.37.8 (`require_fit`), except for `bat --help`.
- [x] **A viewport parses the whole of a non-Markdown file.** (p2) [perf] (added 2026-12-11) (done 2026-12-11 08:44) `highlight()` calls `parse(true)`, every injection
  included. Parsing only the rows around the view takes a 2,800-line Lua file from 287 to 207 ms and a 6,000-line Python file from
  271 to 248, same output on both. Use the real top line, and check languages with combined injections.
  Done in 0.37.8: from the top line to a little past the screen. Output identical on 343 files of about 50 languages (1,002
  renders, at the top, the middle and the end).
- [x] **CI and the tests do not notice a slower Neovim.** (p2) [test] (added 2026-12-11) (done 2026-12-11 10:19) CI runs 0.11.7 and 0.12.6 only, and the 0.14 slowdown went six
  weeks unseen. Add a nightly job that may fail, and a test that counts work instead of time (calls to the highlighter's
  conceal hook, languages loaded for one screen), which load cannot disturb. `benchmarks/run` could say when Neovim changed.
  Done in 0.38.1. The counts showed the index of 0.37.5 rebuilt 545 times in one complete render; fixed (`parse_ahead`).
- [x] **The worker wipes the last document while the next one waits.** (p3) [perf] (added 2026-12-11) (done 2026-12-11 11:26) `nvcat.reset()` takes 15-18 ms at the start of a
  50-70 ms preview. Run it after replying.
  Done in 0.39.1: a preview 0.3 s after the last takes 75 ms instead of 96.
- [x] **Neovim is closed before the output is written.** (p3) [perf] (added 2026-12-11) (done 2026-12-11 11:07) `run()` waits for `qa!` (3-15 ms) before `emit()`. Write first, or
  kill Neovim, which has nothing to save (justfile fixture 224 to 216 ms).
  Done in 0.39.0: killed. About 2 ms for a small file, 45 for large.md.
- [x] **Python's share of complete output.** (p3) [perf] (added 2026-12-11) (done 2026-12-11 11:26) On 890 rows, decoding the grid takes 80 ms and `ansi()` 71. `ansi()` builds a
  list for each trailing blank cell and looks up the highlight again; a "visible when blank" flag per highlight avoids it. Not tried.
  Done in 0.39.1, with one shared tuple per run of cells too: 124 to 25 ms on large.md.
- [x] **Performance docs describe an older Neovim.** (p3) [docs] (added 2026-12-11) (done 2026-12-11 12:24) `docs/PERFORMANCE.md` and the generated parts of
  `SYNTAX.md` were measured on v0.13.0-dev-1915 with bat 0.26.1; the machine has v0.14.0-dev-5 and bat 0.27.0. The README's
  tested versions stop at 0.13.0-dev too.
  Done in 0.40.1.

- [x] **"routing is fast" tests fail on a busy machine** (p3) [test] (added 2026-11-27) (done 2026-12-11 11:26)
  `routing is fast` (`fastest -lt 20` ms) and `routing a file nvcat does not handle stays fast`
  (`-lt 30` ms) fail at load 18-24 (2026-11-27, other suites running), with plain bats as well as
  through test-progress (0.35.1 routes `just test` through it). They time wall-clock runs, so
  load decides them: compare against a baseline measured in the same run, or skip them when
  the load average is above a threshold.
  Done in 0.39.1: they count processor time. With 24 busy loops, 16 ms where the clock says 22; 12 and 11 when quiet.

- [x] **Track Markdown benchmark averages.** (p2) [perf] (done 2026-10-31 15:59) `benchmarks/run` records small/medium/large/code samples
  in `benchmarks/history.tsv` and updates the SYNTAX.md table; run it after every change.
- [x] **Benchmark render time per filetype.** (p2) [perf] (done 2026-10-31 17:22) Time every `filetypes.json` entry with hyperfine (fixture
  plus a larger realistic file each): Tree-sitter vs regex syntax, `--all` vs a viewport, against bat on the
  same file, and the dispatch overhead. Rough one-off timings on 2026-10-31 at 80 columns: most filetypes
  100-350 ms, markdown about 530 ms, astro about 710 ms, cuda about 950 ms (likely parser or injection
  loading). Record results in a doc and add a check that flags regressions. Also: a plain 5,000-line list
  takes over 8 s at the 4,096-row grid even without tables. (0.8.0: that was a stall, not slowness; Neovim
  clamps the grid to 1,000 rows and nvcat waited for a taller frame.)
  Done: `benchmarks/filetypes` (`--check` flags regressions), results in docs/PERFORMANCE.md.
- [x] **Startup cost about 10-15 ms more than in 0.7.0.** (p3) [perf] (done 2026-10-31 20:44) Not the Tree-sitter guards (loading
  `vim.treesitter` costs about 2.5 ms and render-markdown loads it anyway) but the 0.8.0 row-limit check's
  `nvim_get_option_value("lines")` round trips after attaching and after each resize: 102.7 against 95.2 ms
  median on the kdl fixture (12 interleaved runs, load 1.5). Removed in 0.10.1.
- [x] **grid_scroll copies the whole grid.** (p3) [perf] (added 2026-10-31) (done 2026-12-11 12:24) `Renderer.event` deep-copies every row on each
  `grid_scroll`, O(rows x columns) per scroll; at 1,000 rows this adds up. Copy only the scrolled region.
  Measured 2026-11-05: no `grid_scroll` events in complete or viewport renders of large.md, SYNTAX.md, or a document that
  resizes, since the grid is sized before the view moves. Nothing to gain until a render path scrolls; the branch has no test.
  Done: since 0.39.1 cells are shared tuples, so the copy is one list of references per row.
- [x] (p2) [perf] (done 2026-10-31 14:55) Measure startup, first usable fzf content, total render time, and peak memory on representative documents.
  `benchmarks/run` records an fzf mode, startup and peak RSS of Neovim and Python.
- [x] (p2) [perf] (done 2026-10-31 14:55) Profile before optimizing; identify theme loading, parser loading, rendering, and RPC costs separately.
  `--timings`/`--timings-json`; findings in docs/PERFORMANCE.md.
- [x] **Redraw once per Markdown frame.** (p2) [perf] (done 2026-11-05 23:24) render-markdown calls `on.render` three times per frame and
  each schedules a full `redraw` (`ready_callbacks` in `--timings`, still 3). With the highlighter index
  (0.15.0) redraw is 214 ms and render-markdown 246 ms of large.md's 672 ms (2026-11-03), down from 1.2 s of
  2 s. Trace which events fire them, then notify once per token after the explicit update, keeping the tail
  and viewport tests green.
  Done differently (0.26.0): the trace showed the later redraws take 0.1 ms; the waste was a forced update running
  every handler twice, so that update is no longer forced (`render_passes` 1). See docs/PERFORMANCE.md.
- [x] **Injected-language loading is unattributed.** (p3) [perf] (done 2026-11-06 10:44) astro spends ~140 ms in `parse` loading the
  TypeScript and CSS parsers and queries; time `language.add`/query loads for injections as their own phase.
  Done in 0.32.0: `injected languages` under open and frames. page.astro: 135 of 136 ms of parse and 120 of 123 ms of
  redraw, about 255 ms of its ~430 ms in Neovim. README.md: 204 ms. Loading, mostly queries, is the cost to attack here.
- [ ] **cuda query compilation.** (p3) [perf] (added 2026-10-31) `vim.treesitter.start` takes ~245 ms of cuda's ~300 ms (inherited
  cpp/c queries; 2026-11-03, was ~390 ms) against ~130 ms total with `--syntax regex`. Consider a per-filetype `syntax` key in filetypes.json, or
  a trimmed query.
- [x] **Cut Python's fixed startup.** (p3) [perf] (done 2026-11-03 15:11) Python compiles the 1,010-line `nvcat` script on every run
  (7 ms; a script gets no `.pyc`), and imports take ~20-24 ms (argparse, tomllib for the config). Move the
  code into a module that the `nvcat` entry point imports, so it is cached, and consider skipping tomllib when
  no config file exists. Worth about 5-10 ms per fzf preview, a quarter of the 16-23 ms nvcat costs a small file
  over the Markdown-only v0.1.0.
  Done in 0.20.0: `nvcat_cli.py` plus a 6-line entry point (7-9 ms less per start), tomllib only with a
  config file.
- [x] **benchmarks/run records noisy runs.** (p3) [perf] (done 2026-11-03 15:09) Its gate is the 1-minute load average (at most 0.6 per
  CPU), which a burst from another process slips under: on 2026-11-03 two runs had to be reverted by hand
  (startup 84-124 ms against 35-45 ms). Keep the threshold, and also refuse to record a run whose startup
  median is far above the recent history, or interleave the samples so a burst spreads across all of them.
  Done in 0.19.0: both. Round-robin rounds, and exit 3 without recording when the load ends above the gate
  or startup is over 1.5x its median of the last five runs (`--record-noisy` overrides).
- [x] (p3) [perf] (done 2026-10-31 14:55) Trial an optional persistent Neovim worker if startup dominates, with cancellation and cleanup tests.
  `benchmarks/run` then records warm-worker results as their own mode, apart from fresh starts.
  0.33.0: `NVCAT_WORKER=1`, `tests/worker.bats`, and `benchmarks/worker` for its measurements. Warm-worker results in
  `benchmarks/run` remain open below.
- [x] **`benchmarks/run` has no warm-worker mode.** (p3) [perf] (done 2026-11-06 18:12) `benchmarks/worker` reports only; record worker latency in the history.
  Done in 0.34.2: the modes `worker` and `worker-all`.
- [x] **The worker does not cover `--all` or `nvcat-dispatch`.** (p3) [perf] (done 2026-11-06 17:34) The router calls `--all --paging=never --budget=2 --filetype`,
  so previews through it render fresh. Needs complete output in the worker, with its budget and output checked against fresh.
  Done in 0.34.0; `benchmarks/worker --part output-router` and `--part router`.
- [x] **Growing a short grid can leave a paragraph unrendered.** (p3) [bug] (done 2026-11-07 18:42) Complete output from a 40-row grid of `large.md`
  (888 lines) lost the inline highlights of 5 to 31 paragraphs in about half the runs, on 0.11.7, 0.12.6 and 0.13-dev.
  The cause is a race in Neovim: the highlighter's asynchronous parse and render-markdown's synchronous one leave
  paragraphs without their injected inline tree while the parser reports them valid. Only a grid shorter than the line
  count reaches it, which `complete_height` already prevents. Done in 0.34.3: a screen grab parses synchronously;
  `tests/highlight_wait.bats` starts from 40 rows.
- [x] **The pager may lose inline highlights the same way.** (p3) [bug] (done 2026-11-07 19:35) It did: after a jump or a scroll that brings many
  paragraphs into view, about one move in a hundred drew a paragraph's raw `**bold**` for a second or more (12 runs of
  60 random moves on `large.md`, with asynchronous parsing). Done in 0.34.4: the pager parses synchronously too, which
  redraws its moves no slower; `--follow` keeps asynchronous parsing for its reloads.
- [ ] **Report the injected-tree race to Neovim.** (p3) [chore] (added 2026-11-07) An asynchronous parse racing a synchronous one leaves
  regions without a tree while `is_valid()` reports them parsed; only `invalidate()` repairs it. Needs a minimal
  reproduction without nvcat and render-markdown. Once fixed upstream, nvcat can drop `_ts_force_sync_parsing`.
- [x] **`benchmarks/run` cannot tell a load timeout from a failure.** (p3) [chore] (done 2026-11-05 23:24) Waiting out `--max-wait` exits 1,
  like a failed render, while `benchmarks/highlighter` exits 2 for the same case. Exit 2 here too. On
  2026-11-03 other processes held the load at 8-23 for the whole 15 minutes.
- [x] **Add a `benchmarks/compare REF` for busy machines.** (p3) [perf] (done 2026-11-06 00:06) `benchmarks/run` refused three runs in a row on
  2026-11-03, and 0.22.0 and 0.23.0 have no history rows. Twice the check became a hand-written script timing two trees in
  alternation, which load affects equally. Make that a tool: a ref against the working tree, per sample and mode, with
  enough rounds to tell noise from change (9 rounds showed +14% on a row that 24 showed as -7%). It reports only, and does
  not replace recorded runs.
- [x] **The benchmark's `vs average` mixes every version.** (p3) [chore] (done 2026-11-05 23:24) `benchmarks/run` averages all earlier rows in
  `benchmarks/history.tsv`, including versions from before the large speedups and runs at load 4. On 2026-11-06 large/complete
  showed -56% against that average, but only -5% against the previous best (848 ms). Added `Recent` and `vs recent` columns (median of the
  last 5) beside the average, which stays.

## Rendering fidelity and larger documents

- [x] **Logs are monochrome under a theme without `@log.*` groups.** (p3) [bug] (done 2026-11-06 10:31) The `log` parser's query uses its own captures
  (`@log.number`, `@log.level.error`), which Neovim links to nothing. The editor links them in
  `~/.config/nvim/after/ftplugin/log.lua`, which nvcat does not load, so only a theme that sets them (`nord-nick`) gets
  color: `tests/fixtures/log/app.log` has 1 color with no config, and `tests/helpers/theme.lua` has to set them too. Only
  a machine with this hand-built parser is affected; without it `syntax/log.vim` links to standard groups. Fix: the
  same links with `default = true` after the theme in `profile.lua`, or standard captures in the grammar's query.
  Done in 0.31.1: the links, in `profile.lua`, for `log` only. Standard captures in the query restyled nord-nick, because
  layered captures merge attributes. Output under nord-nick is byte-identical for both log fixtures; 4 colors with no config.
- [x] (p3) [test] (done 2026-10-31 14:55) Compare all reference features at multiple widths, including footnotes, wiki links, HTML comments, and code labels.
  Done in 0.21.0: `tests/reference.bats` at 40, 80 and 120 columns with render-markdown's defaults, plus
  no line wider than the output. It found the cursor row shown as raw Markdown under render-markdown's
  default anti-conceal (fixed). Code labels past a `code.min_width` wider than the output are cut off, as
  in Neovim.
- [x] (p3) [test] (added 2026-10-26) (done 2026-12-31 04:04) Qualify transparent backgrounds, combining characters, emoji, and wide glyphs in more terminal/font combinations.
  0.21.0 tests the output cells (`tests/reference.bats`: one emission per wide glyph, combining marks on
  their base, a wide glyph wrapping whole, `49` for the default background). Left: looking at the output in
  each terminal and font, which needs a person; record the combinations in the README.
  Done in 0.54.1 with screenshots of Kitty, Alacritty (also in tmux) and xterm, two fonts each: README, "Terminals and fonts".
- [x] **Joined emoji shift the rest of their row in Alacritty, tmux and xterm.** (p3) [feature] (added 2026-12-31) (done 2026-12-31 04:34) They draw `❤️`,
  `👍🏽` and `👩‍💻` in 1, 4 or more columns where Neovim counts 2, so table borders after them are out of line (Kitty agrees with
  Neovim). In output to a terminal, nvcat could set the column after such a cluster (`CSI n G`); not in pipes, less or fzf.
  Done in 0.55.0 (`placed()` in nvcat_cli.py): save the cursor, draw, restore it and move on. Seen in Alacritty, tmux, xterm, Kitty.
- [x] (p3) [feature] (done 2026-10-31 14:55) Preserve additional underline attributes and assess terminal hyperlink support.
  Done in 0.21.0: underline styles as `4:2`-`4:5` with `58:2::R:G:B` colors, and OSC 8 links from the
  `url` Neovim attaches to Markdown links (`--hyperlinks auto|always|never`). less 668 passes both through.
- [x] (p3) [feature] (added 2026-10-26) (done 2026-12-11 10:19) Investigate complete-document export beyond one enlarged grid without duplicating or skipping virtual rows.
  Done outside Markdown in 0.38.0, and rejected for it; see "Complete output shows nothing until all of it is ready".
- [x] (p2) [docs] (done 2026-10-31 14:55) Define memory and parsing limits before claiming streaming or large-file support.
  README "Limits and fallback": no streaming, viewport time and memory by input size. Table-heavy input is
  measured by `benchmarks/highlighter` (a 600-row table, 0.15.0).
- [x] **The routing speed tests fail under load.** (p3) [test] (done 2026-11-05 23:30) `tests/dispatch.bats` holds "routing is fast" to an
  absolute 20 ms average and "routing a file nvcat does not handle stays fast" to 30 ms. On 2026-11-03 the first
  failed at load 17, and both at load 20+ (the first passed alone at 4.7). Compare with a baseline measured in
  the same test, such as a `bash -c :` start, or use a looser limit.
  Done differently (0.26.1): the fastest of 20 routings, since load only adds time; the ratio to `bash -c :` swung from
  3x to 17x under load. Passes with 32 spinning processes.
- [x] **"Neovim left running" can blame an unrelated nvcat.** (p3) [test] (done 2026-11-05 23:30) `embedded_nvims()` matches every embedded
  Neovim using this checkout's `profile.lua` on the machine, and the installed `nvcat` links to this checkout, so a
  render from another shell during a test probably explains the one failure of `--syntax regex reaches the
  pager` on 2026-11-03 (5 of 5 passed alone). Track only descendants of the test's own nvcat.
  Done differently (0.26.1): a session tag in the environment, because a leaked Neovim is reparented and would stop
  being a descendant, which is the case these checks must catch.
- [x] **fzf sometimes does not exit in `tests/fzf.bats`.** (p3) [test] (done 2026-11-06 10:31) Once on 2026-11-03, fzf had not exited 10 s after
  ESC at the end of the session test, at load 3 (`TimeoutExpired` in `fzf_session.py`); every rendering check before
  it passed. It then passed 6 of 6, as did 0.21.0. Cause unknown: find out whether a preview ignores cancellation.
  Likely the test, not nvcat (0.31.1): it stopped reading the terminal after ESC, and fzf blocks on a full terminal. Two
  unread repaints hung fzf for 10 s every time, and with a reader it exited in under 0.2 s. The test now keeps reading.
  That the 2026-11-03 failure was this is inferred: it was not caught in the act.
- [x] **Run `tests/nvim-versions` for 0.19.0-0.21.x.** (p2) [test] (done 2026-11-03 18:48) `docs/RELEASING.md` requires it for each release;
  it did not run for these, and its `DEFAULT_TESTS` lacked `attributes` and `reference`.
  Done in 0.21.2: both added; v0.11.7 190 of 190 and v0.12.6 191 of 191 ok, 1 skipped each.
- [x] **The suite runs only on a configured machine.** (p3) [test] (done 2026-11-06 10:19) There is no CI, and most test files use the
  developer's `config.toml`, theme and render-markdown options; a default-options bug hid behind that until
  0.21.0. `just test-defaults` (0.27.1) runs the suite with no config file, and `.github/workflows/ci.yml` (0.31.0) on a
  clean Ubuntu with pinned tools. Only the parsers Neovim bundles are installed, so tests that need others skip there.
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

## Filetype support

- [x] **bat 0.27 claims `config.cue`, so its fixture test fails.** (p3) [test] (added 2026-12-11) (done 2026-12-11 08:25) `tests/dispatch.bats`
  "fixtures route to the filetype named by their directory": `nvcat-dispatch` hands `tests/fixtures/cue/config.cue` to
  bat. Rename the fixture or set `prefer_over_bat` on the `cue` entry in `filetypes.json`.
  Done in 0.37.7 with `prefer_over_bat`, also for `just`: bat 0.27 shows justfiles as Makefiles.

- [x] **SYNTAX.md has no regeneration script.** (p3) [chore] (done 2026-11-03 02:27) The Neovim-vs-bat comparison in `SYNTAX.md`
  was produced by an ad hoc Lua/Python scan plus hand review of extension collisions. `./gen-filetypes` now
  regenerates the generated regex-filetypes table and carries the collision overrides (`NOT_COVERED`); the
  two pool sections ("treesitter filetypes not in bat", "regex syntax filetypes not in bat") are still
  hand-made. Extend gen-filetypes to write them too.
- [x] **Content-detected regex filetypes are not routed.** (p3) [feature] (done 2026-11-03 02:11) About 45 regex-syntax filetypes
  bat lacks reach Neovim only through detection functions (`.w` cweb/progress, `.e` eiffel/specman, `.bas`,
  `.csh`, `.def`, `*.inc`, ...), so `gen-filetypes` skips them. Option: generated entries with a `detect`
  flag that dispatch hands to nvcat without `--filetype`, letting Neovim choose by content (needs a "no
  filetype found -> bat" path instead of the Markdown default).
- [x] **nvcat without --filetype ignores bat's claims.** (p3) [bug] (done 2026-11-03 02:11) `nvcat go.sum` renders as the generated
  `hercules` (and `nvcat nginx.conf` as `conf`) while `nvcat-dispatch` sends both to bat; `filetypes.detect`
  does not know bat's patterns. Have gen-dispatch emit the claimed globs into a JSON file nvcat checks, or
  document nvcat-dispatch as the bat-aware entry point.
- [x] **Generated globs can hit binary formats.** (p3) [chore] (done 2026-11-03 02:11) Neovim maps `*.mo` (gettext catalogs), `*.bc`
  (LLVM bitcode) and `*.pdb` statically; the NUL check sends these to bat, but costs an nvcat start first.
  Consider a SKIP list in gen-filetypes for known binary extensions.
- [x] (p3) [feature] (done 2026-10-31 14:55) Evaluate whether Neovim-specific source rendering adds value beyond the current bat integration.
- [x] (p3) [feature] (done 2026-10-31 14:55) If needed, add filetype detection or `--filetype`, on-demand parsers, and a general render-ready signal.
- [x] (p3) [perf] (done 2026-10-31 14:55) Compare startup, parsing time, and memory against the Markdown-only profile before enabling broader support.
  Done 2026-11-03 against v0.1.0 ([PERFORMANCE.md](docs/PERFORMANCE.md#against-the-markdown-only-release)):
  16-23 ms more fixed startup, all Python (script compilation, tomllib); same memory; 2-4x faster on
  larger documents.
- [x] **systemd entry is unreachable through dispatch.** (p3) [feature] (done 2026-10-31 14:55) bat's INI syntax claims `*.service`,
  `*.timer` and the other unit extensions, so `gen-dispatch` sends them to bat. Neovim's systemd syntax is
  more specific; set `"prefer_over_bat": true` on the entry in `filetypes.json` if it should win.
- [x] **Rename the project now that it is not Markdown-only.** (p3) [chore] (done 2026-11-03 11:06) Done in 0.10.0 (mdpreview to
  nvcat, repository `njhoffman/nvcat`, no compatibility aliases). `nvcat` renders ~40 filetypes.
  Candidates: `nvcat` (short, "cat through Neovim"), `nvim-cat` (matches the `nvcat` repo name),
  `nvpreview`, `vimprint`, `screencat` (describes the grid capture). Renaming touches the executable,
  `nvcat-dispatch`, the `nvcat_ready` RPC event, the `_G.nvcat` Lua module, the temp-dir prefix,
  docs, and the PATH links; keep an `nvcat` symlink for one release.
- [x] **Dispatch carries machine-specific paths.** (p3) [chore] (done 2026-11-03 11:18) `nvcat-dispatch` embeds bat's version and
  `--map-syntax`/home-directory globs from this machine's bat config; another machine must run
  `./gen-dispatch`, and `tests/dispatch.bats` fails until it does. Done in 0.16.0: neither file is tracked,
  `just install` generates them, the suite generates its own, and `nvcat --check` warns when stale.
- [x] **filetypes.regex.json and SYNTAX.md are generated from this machine.** (p3) [chore] (done 2026-11-06 10:19) `./gen-filetypes`
  derives them from the local Neovim, its syntax files and parsers, and bat, and `tests/dispatch.bats` checks
  they are current, so another machine fails that test. Unlike the router they are worth committing (they are
  the documented coverage); consider skipping the check unless Neovim and bat match the versions recorded in
  the file.
  Seen on 2026-11-03: installing a parser made the "generated sections are current" test fail on a clean commit until the
  counts in SYNTAX.md were regenerated, so the test depends on the machine and not only on the change under test.
- [x] **Render tests depend on this machine's Neovim setup.** (p2) [test] (done 2026-10-31 19:50) `tests/render.bats` needs the
  personal parsers and theme; skip it with a clear message when `find_paths()` reports missing dependencies.

## Completed

### Completion data (2026-12-12) (completed 2026-12-12)

- [x] **Completion data, the help-format v1 addendum.** (p2) [feature] (added 2026-12-12) (done 2026-12-12 06:23) The
  "Completion data" rule now in `~/.claude/CLAUDE.md`'s --help format (settled with the fzf-tab
  session on 2026-12-12; fzf-tab's list and preview show it):
  - Every item `nvcat`'s zsh completion offers has a description and something to preview:
    subcommands their line-1 summary and their help, switches their Switches entry, and literal
    values (fields, tags, modes, names from the tool's data) a one-line summary in the list and a
    page of their own, `nvcat help TOPIC`: help-format v1 (line 1 `nvcat TOPIC - summary`, Usage,
    Description, Examples), fast and side-effect free, an unknown topic exits non-zero.
  - The data lives in the same spec as the help, man page and completions; a test fails when an
    item lacks its summary or its page.
  - Subcommands and switches in separate completion groups (zsh tags), never one mixed group.
  - Where `nvcat` has fields: the forms exact and the same everywhere, `FIELD:VALUE` filters
    (`~FIELD:VALUE` excludes), `FIELD=VALUE`, `FIELD=+VALUE` and `FIELD=-VALUE` assign.
  - Every Examples entry a whole command starting with `nvcat`, copyable as typed (quoted values
    quoted), its explanation line under it at indent 6: fzf-tab's examples group (shell 0.232.0)
    offers them as completions filtered by the words typed, the explanation as the description.
  `nvcat-dispatch` too.
  Done in 0.47.0.

### Pager keys and display (completed 2026-12-11)

- [x] **`-t`/`--tail` as aliases of `-f`/`--follow`.** (p2) [feature] (added 2026-12-11) (done 2026-12-11 16:05)
  Done in 0.42.0.
- [x] **Alt-t toggles tail (follow) mode in the pager.** (p2) [feature] (added 2026-12-11) (done 2026-12-11 16:09) Needs the file watch to exist for any
  file, not only under `--follow`.
  Done in 0.42.0.
- [x] **Alt-w toggles word wrap in the pager.** (p2) [feature] (added 2026-12-11) (done 2026-12-11 16:07)
  Done in 0.42.0.
- [x] **Editing keys do nothing in the pager.** (p2) [feature] (added 2026-12-11) (done 2026-12-11 16:07) `i`, `a`, `o`, `x` and the other keys that
  would edit map to `<Nop>`, so no "Cannot make changes" message. `d` too (decided 2026-12-11).
  Done in 0.42.0.
- [x] **Ctrl-e opens the file in the user's own Neovim for editing.** (p2) [feature] (added 2026-12-11) (done 2026-12-11 16:15) Not for stdin.
  Decided 2026-12-11: at the current line, and the pager comes back on the saved file when it quits.
  Done in 0.42.0.
- [x] **Ctrl-d and Alt-Shift-{ quit the pager; Ctrl-o quits and prints the document, as `--cat` would.** (p2)
  [feature] (added 2026-12-11) (done 2026-12-11 16:15) Ctrl-d is half a page down today (less's and Vim's key).
  Done in 0.42.0.
- [x] **Escape clears search highlights.** (p2) [feature] (added 2026-12-11) (done 2026-12-11 16:07)
  Done in 0.42.0.
- [x] **Yanked text pulses, like tiny-glimmer.nvim.** (p3) [feature] (added 2026-12-11) (done 2026-12-11 16:38)
  Done in 0.43.0.
- [x] **`--scrollbar`: a scrollbar in the pager.** (p2) [feature] (added 2026-12-11) (done 2026-12-11 16:34) Styled after the user's satellite.nvim
  setup (`░`, SatelliteBar, search marks), with Nerd Font glyphs; `nerd_font = false` in config.toml switches to plain characters (decided 2026-12-11).
  Done in 0.43.0.
- [x] **`--statusline[=default|full|powerline|none|FORMAT]`: a status line in the pager.** (p2) [feature] (added 2026-12-11) (done 2026-12-11 16:34)
  FORMAT uses `{tokens}` (decided 2026-12-11). Default on and minimal: file, line, total, percent, tail and wrap indicators, Nerd Font icons. Alt-s toggles it.
  Done in 0.43.0.
- [x] **The new pager options in the config file.** (p2) [feature] (added 2026-12-11) (done 2026-12-11 16:34) `config.toml` already exists; it gains
  statusline, scrollbar, wrap and tail keys, so they are set once.
  Done in 0.43.0.

### Portability and repeatable validation (completed 2026-10-31)

- [x] (p1) [refactor] (done 2026-10-31 14:55) Replace hardcoded editor, theme, plugin, and parser paths with explicit configuration and sensible defaults.
- [x] (p2) [feature] (done 2026-10-31 14:55) Provide a sample appearance profile so another user can run the tool without this personal Neovim setup.
- [x] (p1) [chore] (done 2026-10-31 14:55) Declare runtime and development dependencies; provide a reproducible installation method.
- [x] (p1) [test] (done 2026-10-31 14:55) Turn the historical harnesses into tests that resolve paths from the checkout and use temporary output directories.
- [x] (p2) [test] (done 2026-10-31 14:55) Add self-contained fixtures for Markdown structures, all supported code languages, aliases, Unicode, and long lines.
- [x] (p2) [test] (done 2026-10-31 14:55) Retain checks for complete-document tails, stdin, unusual filenames, modelines, cancellation, and source immutability.
- [x] (p2) [test] (done 2026-10-31 14:55) Exercise parser/query mismatches and missing dependencies with actionable errors.
- [x] (p2) [test] (done 2026-10-31 14:55) Test released Neovim versions and declare the supported minimum.
  0.11 (`tests/nvim-versions`); 0.10 cannot load current ABI-15 parsers and is refused in one line.
- [x] **`--check` with any other option demands a file.** (p3) [bug] (done 2026-10-31 20:04) Only a bare `--check` (and `--check --all`)
  bypasses argparse's required `file`, so `nvcat --check --nvim X` fails with a usage error.
- [x] **Landlock allows writes to all of /tmp.** (p3) [refactor] (done 2026-10-31 19:50) `readonly.py` grants full write rights on
  `/tmp` rather than only the per-run `nvcat-*` directory; scope the rule to that directory.
- [x] (p2) [docs] (done 2026-10-31 14:55) Document the Linux/Landlock requirement and remove experiment-only helper entrypoints.

### Replacing nvimpager (completed 2026-11-03)

- [x] **Remove the old nvimpager on or after 2026-11-07.** (p2) [chore] (done 2026-11-03 11:06) Done 2026-11-03, early on request:
  binary, man page, runtime, state, source checkout, `~/.config/nvimpager` (untracked in dotbare), the deploy
  recipe and the remaining references (~/.shell 0.62.2, tmux 0.27.1). With the rename to nvcat (0.10.0)
  its aliases and scripts move to nvcat (`vimcat`/`vc`, `vimpage`, `vimtail`/`vt`, fzf-tab, lesspipe, tmux
  `viewer.sh`); nvimpager stays installed for a week as a fallback. Then delete `~/.config/nvimpager`, `~/.shell/deploy/recipes/nvimpager.sh` and the
  installed binary, and untrack them in dotbare.
- [x] **Replace nvimpager uses and aliases with nvcat.** (p2) [chore] (done 2026-11-03 02:48) Depends on paging mode below.
  `~/.shell/aliases/nvimpager.sh` defines `nvimpager` (wrapper), `vimcat`/`vc`, `vimpage`, `vimtail`/`vt`
  (`vt.nvim-log`, `vt.syslog`, ...), `vc.syn FT`, and `vc.tmux-keys` (stdin with `ft=tmux`). Other callers:
  `~/.shell/scripts/{vim-fzf-preview.sh,bat-list-preview,grc-list}`, `~/.shell/scripts/tools/vim-preview/`,
  `~/.shell/zsh/{functions.zsh,plugin-configs/fzf-tab.zsh}`, `~/.shell/aliases/programs/hyperfine.sh`, and
  tmux (`conf.d/{patterns,tools}.conf`, `scripts/{viewer,nvim-layout}.sh`; `@pattern_nvimpager` pane
  detection must match the new command name). Then drop the deploy recipe
  (`~/.shell/deploy/recipes/nvimpager.sh`, `catalog.tsv`). Mapping: `-l/--language` -> `--filetype`,
  `-c` -> cat mode, `-p` -> paging mode. Gap: `-t/--tail` (follow a growing log) has no equivalent; decide
  whether nvcat gets a follow mode or `vimtail` stays on nvimpager. Done in ~/.shell 0.33.0 (aliases in `aliases/nvcat.sh`, `vimtail` on
  `nvcat -f`); only the deploy recipe and commented hyperfine examples still name nvimpager, for the removal
  item above.
- [x] **Add a paging mode through less.** (p2) [feature] (done 2026-10-31 15:10) Render the complete document (as `--all` does) and pipe
  it into `${NVCAT_PAGER:-less -R}`; respect `$LESS`, and keep wide glyphs and RGB sequences intact.
  Output over the row limit (1,000 since 0.8.0) should fall back to a clear error rather than a truncated page.
- [x] **Embedded Neovim pager.** (p3) [feature] (done 2026-10-31 16:40) Done in 0.6.0 as the default `--pager nvim`: Neovim runs on the
  terminal with the same profile (no RPC attach needed), read-only, with live render-markdown, search,
  re-wrap on resize, and less-style keys; `--pager less` or `pager = "less"` keeps less.
- [x] **Follow mode in the Neovim pager.** (p3) [feature] (done 2026-10-31 19:50) A tail/follow mode (`:checktime` on a timer, keep the
  view at the end) to replace `vimtail`; see the nvimpager item above. Done: `-f`/`--follow` (inotify plus a
  1 s poll). Not done: following with `--pager less`, which only ever receives finished output.
- [x] **The Neovim pager relies on render-markdown internals for its first frame.** (p3) [refactor] (done 2026-10-31 19:50)
  `profile.lua` calls `require("render-markdown.core.ui").updater.new(...):run()` so the first frame is
  rendered; `update()` defers through `vim.schedule` and shows raw text once. Falls back to `update()` if the
  internal changes; ask upstream for a synchronous render API.
- [x] **Pager query warnings are untested.** (p3) [test] (done 2026-10-31 19:50) `M.pager` in `profile.lua` shows Tree-sitter query
  warnings with `vim.notify`, but `tests/pager.bats` never breaks a query. Add a case with a broken
  `queries/lua/highlights.scm` under `NVCAT_PARSER_DIR` and assert the notification and the regex fallback.
- [x] **Auto paging by default.** (p2) [feature] (done 2026-10-31 15:10) Decided: `--paging=auto|always|never` (matching bat), default
  `auto`: page with less when stdout is a terminal and the render is taller than the screen, otherwise cat.
  Treat `$FZF_PREVIEW_COLUMNS`/`LINES` and a `$NVIM` parent (Neovim terminal buffers, where Telescope's
  previewer gives the command a real TTY) as cat. `nvcat-dispatch` keeps forcing cat output.

### Releases (completed 2026-10-31)

- [x] **No version file.** (p2) [chore] (done 2026-10-31 14:55) The version exists only as tag `v0.1.0` and README text. Add a
  top-level `VERSION` (and have `--version` read it) so bumps have one source of truth.
- [x] **README states a stale version.** (p3) [docs] (done 2026-10-31 18:40) `README.md:8` says `0.6.0` / `v0.6.0` while `VERSION` is
  `0.7.0`. Point at `VERSION` and `nvcat --version` instead of repeating the number, so bumps cannot drift.
