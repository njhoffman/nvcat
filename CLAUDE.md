# CLAUDE.md

nvcat prints files as Neovim draws them (Markdown through render-markdown.nvim, about 400 filetypes through Tree-sitter or
regex syntax), as a `cat`, a pager and an fzf preview. Python starts an isolated Neovim, reads its screen over MessagePack
RPC and writes ANSI. bat is the fallback.

Read before changing something: [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) (which file does what, profiling, filetype tables),
[docs/PERFORMANCE.md](docs/PERFORMANCE.md) (measurements, what was tried), [docs/RELEASING.md](docs/RELEASING.md) (what counts as
minor or patch), [TODO.md](TODO.md) (open work, and why finished work was done as it was).

## Commands

```sh
just test                       # the whole suite
just test tests/pager.bats      # one file; bats -f 'REGEX' tests/pager.bats for one test
just test-defaults              # the suite as without a config file
tests/nvim-versions             # the tests that depend on Neovim, on each pinned release; CI runs all on each
just check                      # dependencies and resolved settings
just docs                       # README's help blocks, after a change to nvcat_spec.py
just dispatch                   # nvcat-dispatch, after a change to filetypes.json
just filetypes                  # filetypes.regex.json and SYNTAX.md's generated sections
benchmarks/run                  # before each commit that changes nvcat; waits for a quiet machine
benchmarks/compare REF          # a Git ref against the working tree, also on a busy machine
benchmarks/filetypes --check    # after a change to profile.lua, the filetype tables or parser handling
./nvcat --timings FILE          # where a render's time goes; profile before optimizing
```

## Rules

- **Generated, never edited by hand:** `nvcat-dispatch` and `filetypes.bat.json` (not tracked), `filetypes.regex.json`, README's
  help blocks, SYNTAX.md's generated and benchmark sections, `benchmarks/history.tsv`.
- **Switches are described once,** in `nvcat_spec.py`. The parser, `--help`, man pages, completions and README come from it.
- **Neovim runs with nvcat's own `profile.lua`,** never the user's init. It reads only the modules the config names.
- **nvcat never changes its input.** Landlock (`readonly.py`) confines writes to the run directory, `/tmp/nvcat-PID-*`.
- **The run directory and every Neovim go away however nvcat ends,** SIGKILL included. `run_directory()` forks a cleanup process for
  that. Pass each new Neovim to `register_child()`, and fork under `signals_held()` where the PID must not be lost.
- **The document is untrusted.** Its control bytes and links must not reach the terminal as escape sequences.
- **Output to a pipe, a file or fzf has no cursor movements.** They are only for output printed straight to a terminal
  (`Renderer.terminal`).
- **The worker (`NVCAT_WORKER=1`) prints the same bytes as nvcat without it.** When it cannot answer in time, the client renders.
- **Patches to private Neovim internals** (`index_conceal`) check each internal first and stay off when one has changed.
- Supported are Neovim 0.11 and later. The tested releases are named in `tests/nvim-versions`, `.github/workflows/ci.yml`,
  `tests/ci-setup` and the README: change them together.
- Indent with 2 spaces, in Python too. Comments say why, not what.

## Tests

- Tests need bats 1.5 or later (`just check-dev`). They use a pty and real Neovims, so much of what can go wrong is timing. Wait for a
  condition, never for a fixed time, and count work rather than milliseconds.
- **A test that fails once and passes on a rerun is not explained by load.** Look for the race: a pause at the
  suspected point should make it fail every time.
- In `tests/helpers/pager_session.py`, a step's text must be drawn after its keys. Neovim does not redraw what is already on the
  screen: use `seen:TEXT` where the step before may have drawn it.
- The cleanup process has the same command line as nvcat or the worker. `pkill -f` kills both, and the run directory stays.
- A shell starts `( ... ) &` with Ctrl-C ignored, and the Ctrl-C tests then fail. Run parts of the suite in parallel with `xargs -P`.
- To check for leftovers, look for `/tmp/nvcat-PID-*` whose PID is gone.
