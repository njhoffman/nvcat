# nvcat

Render Markdown to ANSI terminal output using Neovim, Tree-sitter, and render-markdown.nvim. It also renders
about 40 config and source filetypes that bat has no syntax for, using Tree-sitter or Neovim regex syntax.
The command captures rendered characters and styles, including headings, icons, nested lists, code backgrounds,
and tables. Formerly `mdpreview` (renamed in 0.10.0).

The current version is in [VERSION](VERSION) and printed by `nvcat --version` (`-v`); each release has a matching
annotated Git tag (`vX.Y.Z`).
See [CHANGELOG.md](CHANGELOG.md), [TODO.md](TODO.md), [SYNTAX.md](SYNTAX.md) (filetype coverage), and the
[release process](docs/RELEASING.md).

## Requirements

Runtime (`just check`, or `nvcat --check`, verifies these and prints the versions found):

| Dependency | Required | Tested with | Notes |
|---|---|---|---|
| Linux with Landlock | yes | kernel 6.17, ABI 7 | x86-64; `sandbox = "optional"` renders without Landlock, with a warning |
| Python | yes | 3.13.7 | 3.11 or later (`tomllib`); run as `/usr/bin/python3` |
| msgpack (Python) | yes | 1.0.3 | `apt install python3-msgpack`, or `just deps` (pip, user install) |
| Neovim | yes | 0.11.7, 0.12.6, 0.12.7, 0.13.0, v0.14.0-dev-5+ga130e44f5a | 0.11 or later; older versions are refused. `tests/nvim-versions` runs the suite on released versions |
| render-markdown.nvim | yes | v8.15.0-3-g980585a | any plugin manager; found under `plugin_dirs` |
| mini.icons | no | v0.18.0-8-g5d58117 | icons need a Nerd Font |
| Tree-sitter parsers | no | | Neovim bundles markdown and markdown_inline; code fences and other filetypes need their parsers |
| bat | no | 0.27.0 | fallback renderer and `nvcat-dispatch` |
| less | no | 668 | `--pager less` (the default pager is the built-in Neovim one) |

Development (`just check-dev`; the recipes need [just](https://github.com/casey/just)): bats 1.5 or later, `script` (util-linux), fzf, git; curl for `tests/nvim-versions`.

Tree-sitter parsers must match the Neovim that loads them: a parser built for a newer Tree-sitter ABI (or
any parser file that fails to load) gives one warning and regex syntax for that language instead of an error.

Dependencies are read from an existing installation; no plugin manager runs.

## Install

```sh
just check     # dependencies and resolved configuration
just install   # generate nvcat-dispatch, symlink it and nvcat into ~/.local/bin (PREFIX=... to change), then
               # install the man pages nvcat(1) and nvcat-dispatch(1) (just man)
just completions  # the shell completions
just uninstall
```

The commands are linked, not copied: nvcat finds `nvcat_cli.py`, `nvcat_spec.py`, `nvcat_help.py`, `completions.py`, `profile.lua`, `pager_ui.lua`, `readonly.py`, `config.py`,
`filetypes.*` and `queries/` next to its real path, so keep the checkout in place. `nvcat-dispatch` and
`filetypes.bat.json` are generated on each machine from its bat and are not tracked; run `just dispatch` (or
`just install` again) after updating the checkout or changing bat's config, and `nvcat --check` warns while
the router is missing or older than its tables. `just test`, `just bench` and `just dispatch` run the tests,
the benchmarks and the dispatch generator.

## Configuration

nvcat reads `~/.config/nvcat/config.toml` (or `$NVCAT_CONFIG`); every key is optional and
`NVCAT_<KEY>` environment variables override single keys. See [config.example.toml](config.example.toml).
Without a file it finds plugins in lazy.nvim's and the packpath's directories, uses
`~/.local/share/nvim/site` for parsers when present, Neovim's default colorscheme, and render-markdown's
default options. Point `theme` (a Lua file returning a table with `apply()`, with `lua_path` for its modules)
or `colorscheme`, and `markdown_options` (your editor's render-markdown config file, or a file returning the
options) at an editor setup to match its appearance. With `NVIM_APPNAME` set, that setup's plugins and parsers come first.

Without a `theme`, the colors suit the terminal's background: nvcat asks the terminal it prints to, then reads `COLORFGBG`, then takes
it for dark. An fzf preview has no terminal to ask, so with a light one set `background = "light"`. For a terminal without 24-bit
color, `color_depth = "256"` or `"16"` picks the nearest color of those (in printed output; the nvim pager sees to its own).

```sh
nvcat --check        # resolved settings and their sources, versions, warnings; exit 1 if something required is missing
nvcat --check --all  # also compile the queries of every installed parser (code fences can use any; slow)
```

Missing optional pieces are skipped with a warning in `--check`; a missing Neovim or render-markdown is an
error. `--check` also compiles the Tree-sitter highlights and injections queries of each `filetypes.json`
language and lists those shown with regex syntax.

A query written for a different version of its parser ("Invalid node type") does not stop a render: that
language loses Tree-sitter highlighting (a whole file of it uses Vim's regex syntax instead) and one warning on
stderr names the query file. Update the parser and its queries together, usually by pointing `parser_dir` at
the directory that has both.

## Usage

Run from the checkout or after `just install`:

```sh
./nvcat README.md
./nvcat --columns 120 README.md
./nvcat --columns 80 --lines 24 README.md
./nvcat --start-line 20 --lines 40 README.md
./nvcat README.md config.kdl       # one after another, without paging
cat README.md | ./nvcat            # no file: stdin when it is not a terminal (or pass -)
helm template . | ./nvcat -c --filetype yaml
./nvcat --filetype tmux ~/.tmux.conf
./nvcat --paging=always README.md
./nvcat --syntax regex config.kdl   # Vim's regex syntax instead of Tree-sitter
./nvcat --timings README.md         # per-phase timings and peak memory on stderr
./nvcat --filetype auto notes.w     # Neovim detects by content; bat when it is not an nvcat filetype
./nvcat --filetype any main.py      # anything Neovim can highlight; bat for the rest
./nvcat --filetypes                 # filetype, table, globs and content-detected globs of every filetype
```

Without `--filetype`, a Vim modeline in the file's first or last line that names a filetype nvcat's Neovim
can highlight (a syntax file, or a Tree-sitter parser with a highlights query) decides first, over the name
and bat's claims, even for languages nvcat otherwise leaves to bat (`# vim:syn=bash:ft=` renders as bash): `ft=`/`filetype=`, else `syn=`/`syntax=`, in either of Vim's
forms (`# vim: ft=markdown`, `/* vim: set filetype=tmux : */`; also `vi:`, `ex:` and `vim600:`). Only the
filetype is read; Neovim's own modeline handling stays off, since a modeline can set any option. A modeline
naming a filetype Neovim cannot highlight is ignored. A modeline with only `syn=` renders that filetype with
Vim's regex syntax (as `--syntax regex` would), since that is what Neovim shows; this also applies when
`--filetype` names the same filetype, as `nvcat-dispatch` passes it. An explicit `--syntax regex` always wins. `nvcat-dispatch` reads the same
two lines. Otherwise the file's name is matched against [filetypes.json](filetypes.json), then the generated
[filetypes.regex.json](filetypes.regex.json) (Neovim's regex-syntax filetypes that bat has no syntax for),
then the `last` entries of filetypes.json (case-insensitively, so `README.MD` is Markdown); then Neovim's own
detection is used, then Markdown. Last, a file without an extension that nothing matched goes by its `#!` line. Names bat claims ([filetypes.bat.json](filetypes.bat.json), such as
`go.sum`) skip the tables and go straight to Neovim's detection. Some generated globs (`*.w`, `*.bas`,
`.cshrc`, ...) are ones Neovim assigns by content; nvcat renders whatever Neovim picks for them, and
`--filetype auto` (used by `nvcat-dispatch`) renders the file only when Neovim's choice is one of nvcat's
filetypes and hands it to bat otherwise, without a notice. `--filetype any` chooses as `nvcat FILE` does, but hands a file whose
filetype Neovim cannot highlight (no syntax file and no Tree-sitter parser with a highlights query), or does not
know, to bat instead of showing it as Markdown, and the few types bat colors better (CSV, TSV, JSX, `.gitignore`, git
config); with `--fallback=none` it exits 1, so a caller can run its own bat. Input with a NUL byte in its first 8 KiB is binary and goes to the bat
fallback. A symbolic link is matched by
its own name first and by its target's name when its own matches nothing. stdin is Markdown unless
`--filetype` or a modeline in its first or last line says otherwise.

Several files open in one [pager](#paging) when they are taller than the screen together (`-p`: always), one at a time:
`L` shows the next and `H` the previous. With `-c`, or when they fit, they are printed one after another, each as nvcat
prints it alone; on a terminal and in an fzf preview a line with its name goes before each, and a pipe gets the text
alone. The options apply to every file. One that cannot be read does not stop the rest, and nvcat then exits 1.
`--follow` takes one file (`Alt-f` follows the one shown).

### Help, man pages and shell completion

`nvcat --help` (or `nvcat -h`), `nvcat COMMAND --help` (or `nvcat help COMMAND`) and `nvcat-dispatch --help` describe
every command, switch and value; they wrap to `$FZF_PREVIEW_COLUMNS`, then `$COLUMNS`, then the terminal (at most 100
columns, 80 when none is known), and do nothing else, so fzf-tab can preview them. `nvcat manpage [nvcat |
nvcat-dispatch]` prints the man pages, `just man` installs them. All of these, and the completions, come from one
description in `nvcat_spec.py`, which also builds the argument parser; `just docs` rewrites the blocks below from it.

`nvcat help TOPIC` prints a page for each value a switch or command takes (`nvcat help never` covers `--paging`,
`--color` and `--hyperlinks`) and for each filetype of the filetype tables (`nvcat help markdown`), and `nvcat help
--list` lists them, tab-separated, with their summaries. The completions describe every command, switch, value and
filetype with the same summaries, and fzf-tab previews a value with its topic page.

<!-- help:nvcat start: generated by just docs from nvcat_spec.py -->

```text
nvcat - Print a file as Neovim shows it: a cat, a pager and an fzf preview

Usage:
  nvcat [switches] [FILE ...]
  nvcat --check [--all]
  nvcat --filetypes
  nvcat COMMAND [ARGUMENT]

Commands:
  completion  Print a shell completion script for bash, zsh or fish
  manpage     Print the man page of nvcat or nvcat-dispatch, in roff
  help        Print the help of a command, or a topic: a switch value or a
              filetype

Arguments:
  FILE  A file or a pipe such as <(command). Several open in one nvim pager,
        where L and H show the next and previous file; with -c they print one
        after another, each under its name
  -     stdin, which is also read without a FILE when it is not a terminal

Switches:
  -h, --help                   Print this help and exit
  -v, --version                Print the version and exit
  --filetype=FILETYPE          The Neovim filetype to render as; auto: Neovim
                               detects, and bat takes a filetype outside nvcat's
                               tables; any: as without it, and bat takes a file
                               Neovim cannot highlight or bat colors better
                               (FILETYPE, auto, any; default: a modeline, the
                               file's name, Neovim's detection, then markdown)
  --columns=N                  Output width (default: the fzf preview's or
                               terminal's)
  --lines=N                    Print one viewport of N rows instead of the
                               complete document
  --all                        Print the complete document, Markdown up to 1000
                               screen rows; with --check, compile every
                               installed parser's queries too
  --start-line=N               The first source line of a viewport (default: 1)
  --highlight-line=N           Highlight source line N. A viewport without
                               --start-line has it in the middle, and the nvim
                               pager opens at it
  -n, --number                 Line numbers of the source, blank on rows that
                               only the rendering has
  -p WHEN, --paging=WHEN       Page the complete document; auto pages it on a
                               terminal outside fzf and Neovim when it is taller
                               than the screen. Alone: always (auto, always,
                               never; default: auto)
  -c, --cat                    Print without paging, as --paging=never (the last
                               of the two wins)
  -f, -t, --follow, --tail     Page the file and reload it as it changes,
                               staying at the end while the cursor is on the
                               last line, like less +F. Needs the nvim pager, a
                               terminal and one file
  --statusline=STYLE           The nvim pager's status line: a style, or a
                               format such as '{file}{=}{line}/{lines}
                               {percent}' with the tokens {icon} {file} {files}
                               {filetype} {size} {line} {lines} {column}
                               {percent} {search} {tail} {wrap} {=}. Alone:
                               default. Alt-s hides it (default, full,
                               powerline, none; default: the statusline setting,
                               then default)
  --scrollbar, --no-scrollbar  A scrollbar in the nvim pager, or none (default:
                               the scrollbar setting, then shown)
  --pace=RATE                  Print to a terminal at a readable pace, RATE
                               visible characters a second, instead of paging;
                               alone or on: 800. Pipes and fzf previews are not
                               paced (on, off, RATE; default: the pace setting,
                               then off)
  --pager=PAGER                The pager for the complete document: nvim, the
                               built-in Neovim pager; less, less -R; or a pager
                               command line (nvim, less, COMMAND; default: the
                               pager setting, then nvim)
  --color=WHEN                 Color and other escape sequences in the output;
                               auto: on a terminal, in fzf previews and in
                               Neovim (auto, always, never; default: the color
                               setting, then off with NO_COLOR, then always)
  --hyperlinks=WHEN            OSC 8 hyperlinks for Markdown links; auto: on,
                               unless a pager command other than less may show
                               the output (auto, always, never; default: the
                               hyperlinks setting, then auto)
  --budget=SECONDS             Seconds for the complete document, or the first
                               screen of it outside Markdown, before the
                               fallback; 0: no limit (default: 5)
  --fallback=RENDERER          What renders the input once a size, row, --budget
                               or --timeout limit is reached (bat, none;
                               default: bat)
  --nvim=PATH                  The Neovim executable (default: the nvim setting,
                               then nvim on PATH)
  --check                      Print the resolved settings and dependency
                               versions, compile the Tree-sitter queries of the
                               filetype table's languages, then exit; exit 1
                               when something required is missing
  --timeout=SECONDS            Seconds Neovim may take for one render step
                               before the fallback (default: 8)
  --syntax=ENGINE              The highlighting engine; auto: Tree-sitter when
                               the language has a highlights query, else Vim's
                               regex syntax; regex: always Vim's regex syntax,
                               and Markdown without render-markdown (auto,
                               regex; default: auto)
  --filetypes                  List the filetypes nvcat handles, then exit:
                               filetype, table, globs and the globs Neovim may
                               detect as it, tab-separated
  --ansi                       Show the ANSI colors that the input has, and
                               man's bold and underline, instead of a
                               filetype's; every other escape sequence is
                               dropped. Input from a pipe that has colors gets
                               this by itself, unless --filetype names what it
                               is
  --timings                    After rendering, print the time of each phase and
                               the peak memory to stderr
  --timings-json               As --timings, as one JSON object

Environment:
  NVCAT_CONFIG         The config file (default: ~/.config/nvcat/config.toml)
  NVCAT_KEY            Overrides one setting, such as NVCAT_PAGER, NVCAT_COLOR
                       or NVCAT_PACE
  NVCAT_WORKER         1: fzf previews from a Neovim that stays running; 0:
                       never (nvcat-dispatch: 1)
  NVCAT_WORKER_IDLE    Seconds the worker waits for a preview, then exits
                       (default: 600)
  FZF_PREVIEW_COLUMNS  With FZF_PREVIEW_LINES, an fzf preview: its width and
                       height, and no pager
  NO_COLOR             No color, unless --color or the color setting asks for it

Files:
  ~/.config/nvcat/config.toml  The settings; nvcat --check shows them,
                               config.example.toml lists them
  $XDG_RUNTIME_DIR/nvcat       The preview worker's socket directory

Examples:
  nvcat README.md
      Render a Markdown file with your theme, paged when it is taller than the
      terminal
  nvcat -c conf.d/*.conf
      Print several files, each under its name; without -c, page them
  nvcat -c --filetype=diff <(git diff)
      Render a command's output as a diff, without paging
  nvcat --columns=80 --lines=24 --start-line=40 README.md
      One 80x24 screen from source line 40, as a preview
  nvcat --check
      Show the resolved settings, the dependencies, and what is missing

Run nvcat COMMAND --help for details.
```

<!-- help:nvcat end -->

<!-- help:nvcat-dispatch start: generated by just docs from nvcat_spec.py -->

```text
nvcat-dispatch - Render a file with nvcat, or with bat when bat colors it better

Usage:
  nvcat-dispatch [--print] [--] FILE

Description:
  A fast bash router generated from nvcat's filetype tables and this machine's
  bat (just dispatch): a modeline naming one of nvcat's filetypes wins, then the
  file's name. nvcat renders the complete document without paging, within 2
  seconds; anything else, and any nvcat error, goes to bat. It is fzf's
  previewer in fzf --preview 'nvcat-dispatch {}'.

Arguments:
  FILE  The file to render
  --    Ends the switches, for a FILE named --print or starting with -

Switches:
  -h, --help  Print this help and exit
  --print     Print the filetype nvcat would render FILE as, without rendering;
              exit 1 when bat takes it. auto: Neovim detects by content

Environment:
  NVCAT         The nvcat command (default: nvcat)
  BAT           The bat command (default: bat)
  NVCAT_WORKER  0: render without the preview worker (default: 1)
  NVCAT_COLOR   Color in bat's output too (auto, always, never; default: none
                with NO_COLOR)

Examples:
  nvcat-dispatch README.md
      Render with nvcat, or with bat for a file bat handles better
  nvcat-dispatch --print justfile
      Show the filetype nvcat would use for a justfile

See also:
  nvcat(1), bat(1), fzf(1)
```

<!-- help:nvcat-dispatch end -->

`nvcat completion bash|zsh|fish` prints one completion script for nvcat and nvcat-dispatch: the commands, the switches
with their descriptions and values, and the filetypes of this machine's tables (asked for when you press Tab).
`completions` is another name for the command, and a lone `nvcat completion` opens a file of that name if there is one.

`just completions` installs them for the shells on this machine (run it again after updating nvcat), or wire them up by
hand:

```sh
source <(nvcat completion bash)                                     # in ~/.bashrc
source <(nvcat completion zsh)                                      # in ~/.zshrc, after compinit (before it, nothing is registered); or save as _nvcat on $fpath
nvcat completion fish > ~/.config/fish/completions/nvcat.fish
```

### Output modes

nvcat emits either the **complete document** or one **viewport**:

| | Complete document | Viewport |
|---|---|---|
| Chosen by | `--all`; also the default when none of `--lines`, `--start-line` or `$FZF_PREVIEW_LINES` is given | `--lines N`, `--start-line N`, or `$FZF_PREVIEW_LINES` (fzf previews without `--all`); `--highlight-line N` puts line N in the middle |
| Rows emitted | every screen row of the rendered document; Markdown up to 1,000 | at most the viewport height (`--lines`, else `$FZF_PREVIEW_LINES`, else the terminal height) |
| Time limit | `--budget` (default 5 s) overall and `--timeout` (default 8 s) per render step, then the bat fallback | `--timeout` per render step, then the bat fallback |
| Paging | `--paging=auto` pages it when it is taller than the terminal (see [Paging](#paging)) | never paged; `--paging=always` with `--lines` or `--start-line` is an error |

Both modes load and parse the whole file, but a viewport draws only one screen, so it is faster on longer
documents (see the [benchmarks](SYNTAX.md#markdown-rendering-benchmarks)) and is the safer choice for very
large tables, which can exceed the complete-output budget.

Scrolling works differently in each mode:

- **Complete document.** Scroll in the pager, or in the fzf preview window (mouse, `shift-up`/`shift-down`).
  The output is static: wrapping was done by Neovim at the width given, so resizing needs a fresh render
  (`--bind 'resize:refresh-preview'` in fzf).
- **Viewport.** The output is exactly one screen; scrolling the fzf preview reveals nothing more. To show
  another part, run again with a different `--start-line`. `--start-line` counts **source lines**, not screen
  rows: wrapped lines, rendered tables, and render-markdown's virtual rows (heading padding, code borders)
  take more or fewer screen rows than source lines, so stepping `--start-line` by the viewport height does not
  move by exactly one screen.
- **Jumping to a line in fzf** (for example a grep match): with a viewport, pass the line number as
  `--highlight-line {2}`, which marks the match and puts it in the middle of the rows as drawn, or as `--start-line {2}` to make it
  the first row (see [fzf](#fzf) for splitting a match safely). With the
  complete document, fzf's `--preview-window '+{2}'` offset counts screen rows, so it drifts from the source
  line wherever rows wrap or are added.

### Paging

`--paging=auto` (the default) pages the complete document when stdout is a terminal and the document is
taller than the screen, and prints it otherwise. It always prints when stdout is piped, for a viewport
(`--lines`, `--start-line`), inside fzf previews (`FZF_PREVIEW_COLUMNS`/`FZF_PREVIEW_LINES` set), and inside
Neovim terminal buffers (`$NVIM` set), which covers Telescope's previewer even though it provides a terminal.
`--paging=always`, or `-p` or `--paging` alone, pages even short documents; `--paging=never` (or `-c`/`--cat`) always prints. When
both `--cat` and `--paging` are given, the last one wins.

The pager is chosen by `--pager`, else the `pager` config key (`NVCAT_PAGER`), else `nvim`:

- **`nvim`** (default): the document opens in a read-only Neovim on your terminal, with the same profile,
  theme, and render-markdown options as the printed output. render-markdown stays live, Neovim search,
  motions, and yanking work (a yank goes to the clipboard, unless it names a register), and resizing the terminal re-wraps
  the text. There is no 1,000-row limit and no `--budget`, since Neovim only draws what is on screen. The raw Markdown of the cursor line is
  not revealed, but for a table row whose cells wrap, while it is selected or has a match of the search. Keys added on top of Neovim's: `q`, `Ctrl-d` and `Alt-Shift-{` quit, `space`/`f` and `b` page down/up, `u`
  scrolls half a page up, `;` opens the command line as `:` does, `Esc` clears search highlights `Alt-w` turns wrapping off and on, `Alt-n` line numbers (relative, with the
  line's own at the cursor), `Alt-b` the scrollbar, and `Ctrl-/` or `Ctrl-Shift-/` (also `Alt-/`
  and `Alt-?`, which some terminals are set to send for them) lists the keys in a small window, with those of `pager_init`;
  the same keys, `q` or `Esc` close it. Keys that would edit
  the text (`i`, `a`, `o`, `x`, `d`, `p` and the rest) do nothing. `Ctrl-o` and `:w` quit and print the document, as `--cat`
  would. `Ctrl-e` opens the file in your editor at the cursor's line (the `editor` config key, by default the `nvim`
  one), and when the editor quits the pager shows the saved file where it was; a document from stdin cannot be edited. `gx` opens the link at
  the cursor in your browser (`xdg-open`), when its scheme is one of `link_schemes`. The `pager_init` config key names a Lua file whose `apply()` runs after those keys are set, for
  smooth scrolling or keys of your own (see [examples/pager-init.lua](examples/pager-init.lua)). `--columns` does not apply: the pager uses the terminal's width. In auto mode,
  nvcat first renders one screen to measure the document, so a short document is printed instead of
  opening the pager. When stdout is not a terminal, `--paging=always` prints.

  `-f`/`--follow` (or `-t`/`--tail`) opens the pager at the end of the file and reloads it as it changes, like `less +F` or
  `tail -f`: while the cursor is on the last line the view stays at the end; moving up pauses that and `G` or
  `F` resumes it. A truncated, replaced or recreated file is reloaded. `Alt-f` stops following and starts again, and
  also starts it in a pager opened without `--follow` (not for stdin). It needs the `nvim` pager, a terminal
  and a file (not stdin), cannot be combined with `--paging=never`, `--lines` or `--start-line`, and is not
  subject to the 10 MiB input limit.

  **Piped input** opens the pager with its first screenful and goes on arriving there, so `make 2>&1 | nvcat` shows the output as it is
  written. After `G` the view stays at the end. `q` ends the writer, and `Ctrl-o` prints what has come. Input that ends within 0.15 s
  of the first screenful is handled whole, as a file is. The pager takes up to 100 MiB of it.

  **Jupyter notebooks** (`.ipynb`) are shown as Markdown: the text, the code in its language's colors, and each cell's output up to 50
  lines. An image is a placeholder, `[image/png]`. Line numbers and `--start-line` count the lines of that Markdown. `--syntax regex`,
  `--highlight-line` and `--follow` show the file's JSON, and so does a file that is no notebook. In the pager, `Ctrl-e` cannot edit one.

  **Colored input** from a pipe keeps its ANSI colors, unless `--filetype` names what it is, so nvcat can be `GIT_PAGER` (also with
  delta), `PAGER` or `MANPAGER`. Colors 0 to 15 are the theme's `terminal_color_N`. Every other escape sequence is dropped. A file's
  escape sequences are shown as text, except with `--ansi`.

  Several files are buffers of one pager: `L` shows the next and `H` the previous (with a count, that many on), round the
  ends, unless `pager_init` maps those keys itself. A file opens when it is first shown and keeps its place; the status
  line shows which of how many it is (`󰈢 2/9`). `Ctrl-e` edits the one shown, `Ctrl-o` prints them all, `:w` the one shown, and `Alt-f` follows
  the one shown while it is shown. An external pager takes one file only, so with `--pager less` or without color several
  files are printed, and `--paging=always` is an error. A binary file, or one over 10 MiB, is a one-line notice in the pager.

  The cursor stays in the middle of the screen (`scrolloff` is 999), so paging back works from anywhere; `pager_init` can
  set another value.

  A status line at the bottom shows the file, which of several files it is, the search count, whether tail and wrapping are on, the line and the
  position in the file; `Alt-s` hides and shows it. `--statusline` (or the `statusline` config key) picks it:
  `default`; `full`, which adds the filetype, size and column; `powerline`, the same in colored blocks with powerline
  separators; `none`; or a format of your own, whose tokens are `{icon}`, `{file}`, `{files}`, `{filetype}`, `{size}`, `{line}`,
  `{lines}`, `{column}`, `{percent}`, `{search}`, `{tail}`, `{wrap}` and `{=}` (the rest goes to the right), as in
  `--statusline='{file}{=}{line}/{lines} {percent}'`. A scrollbar at the right edge shows where the view is,
  brighter while it scrolls, with a mark on each row that has search matches (`⠂` for one up to `⠿` for six or more) and
  the letter of each mark set with `m`; it hides while the whole file is in view, and `--no-scrollbar` (or
  `scrollbar = false`) turns it off, and `Alt-b` hides and shows it. `NvcatKey` is the color of the keys that `Ctrl-/` lists. Icons and separators are Nerd Font glyphs; set
  `nerd_font = false` for a terminal without one. The highlight groups `NvcatStatusLine`, `NvcatPowerA`, `NvcatPowerB`,
  `NvcatPowerC`, `NvcatScrollbar`, `NvcatScrollbarScrolling`, `NvcatScrollbarSearch`, `NvcatScrollbarCurrent` (the match at the cursor)
  and `NvcatScrollbarMark` (by default your theme's satellite.nvim groups, where it has them), and
  `NvcatYank` (the color a yank pulses in, by default `VisualAlt` or `IncSearch`) can be set from `pager_init`. Each
  token is drawn in a color of its own, from `NvcatStatusIcon`, `NvcatStatusFile`, `NvcatStatusFiles`, `NvcatStatusFiletype`,
  `NvcatStatusSize`, `NvcatStatusPosition` (line, lines and column), `NvcatStatusPercent`, `NvcatStatusSearch`,
  `NvcatStatusTail` and `NvcatStatusWrap`. By default these take their colors from your theme (`Directory`,
  `Type`, `Comment`, `Constant`, `MoreMsg`, `IncSearch`, `WarningMsg` and `DiagnosticOk`), over the status line's
  background; in `powerline`, the indicators on the right are colored. `wrap = false` starts the pager without
  wrapping.
- **`less`**: the rendered output is piped into `less -R` (`$LESS` applies). less runs with
  `LESSHISTFILE=-` because Landlock blocks writes outside the run directory, and with
  `LESSUTFCHARDEF=e000-f8ff:p,f0000-ffffd:p,100000-10fffd:p` (unless you set your own) so it shows Nerd Font
  icons in the Private Use Areas instead of `<U+F0CA3>`.
- **any other value**: a pager command line that reads ANSI text on stdin, run like less.

Ctrl-C is left to the pager.

### Paced output

`--pace` prints to a terminal a line at a time instead of opening the pager, so a document scrolls by at a speed you can
follow. Each line waits in proportion to the text in it, so long paragraphs linger and blank lines pass quickly:

```sh
nvcat --pace notes.md       # 800 visible characters per second
nvcat --pace=300 notes.md   # slower
nvcat --pace=off notes.md   # overrides the config key
```

The `pace` config key and `NVCAT_PACE` set it for every run. Ctrl-C stops it. Only a terminal is paced: a pipe, a file
or an fzf preview gets the output at once. `--pace` cannot be combined with `--paging=always` or `--follow`; when the
config key is what turned it on, those two page as usual. Rendering happens first, so a slow file still starts late.

### Color

Output has color by default, also when piped, because previewers such as lf, yazi and `| less -R` read a pipe.
`--color never`, the `color` config key or `NVCAT_COLOR` turn it off, and with none of them set a non-empty `NO_COLOR`
does. Without color you get the text as Neovim laid it out, with no escape sequences; icons and table borders are
text, so they remain. `auto` means on a terminal, in fzf previews
and in Neovim terminal buffers. With color off the `nvim` pager gives way to `less`, since Neovim's screen would be in
color, except for `--follow`, which needs it. In `nvcat-dispatch`, the bat branch reads `NVCAT_COLOR` and `NO_COLOR`
but not the config file.

`--help` has color too: on a terminal or with `CLICOLOR_FORCE=1`, never with `NO_COLOR`; `--color=always` or `never`
decides first. Help reads no settings, so a broken config file does not break it.

### Terminal safety

nvcat filters what a previewed file could send to your terminal. Neovim's grid shows control characters as text; output
that comes through bat has them removed, both in the fallback and in `nvcat-dispatch`, by `--strip-ansi` (bat 0.25.0 or
later; older versions lose this in the router, and `gen-dispatch` warns) and a filter of nvcat's own, and links with
control bytes stay plain text. Error messages show control characters in file names as `\xNN`. `--pager` commands get
what nvcat prints.

### Underlines and hyperlinks

Besides colors, nvcat keeps bold, italic, reverse, strikethrough, and the underline styles with their color.
Curly, double, dotted and dashed underlines (spelling and diagnostic highlights, for instance) are written as
`4:3`, `4:2`, `4:4` and `4:5`, and an underline color as `58:2::R:G:B`. These colon forms are standard; a
terminal without them shows a plain underline or ignores them.

Markdown inline links and autolinks become OSC 8 hyperlinks, clickable in terminals that support them, with one
`id` per URI so that a link wrapped over rows stays one link. `less -R` (tested with 668) and fzf previews (since
0.55 by fzf's changelog, tested with 0.74) pass them on. Reference links stay plain text: Neovim's highlights query attaches no URL to
them. So does a link whose URL has a control byte, which could otherwise send escape sequences to the terminal
(in the `nvim` pager too). Only `http`, `https` and `mailto` links become hyperlinks, because rendering hides the target
behind the text: `[release notes](file:///etc/passwd)` stays plain text, as does a link with no scheme, which a terminal
could not open. The `link_schemes` config key (`NVCAT_LINK_SCHEMES`) sets the list, or `all` allows any.
`--hyperlinks` (or the `hyperlinks` config key, `NVCAT_HYPERLINKS`) chooses: `auto` (the default) emits
them unless a pager command other than less may show the output (a terminal, a complete document, outside fzf and
Neovim), which might print them as text; `always` and `never` do what they say. In the `nvim` pager, Neovim emits the links itself.

### Limits and fallback

When a render reaches one of these limits, the file is shown with bat instead (`--language=markdown` for
Markdown, bat's own detection otherwise), with a one-line notice on stderr naming the limit:

| Limit | Applies to | Change it with |
|---|---|---|
| Input over 10 MiB | both modes; Neovim is not started, and bat's output is printed as it comes, also from endless stdin | fixed |
| Under 12 columns (Neovim's minimum) | both modes; Neovim is not started | `--columns` |
| Over 1,000 screen rows (Neovim's maximum `lines`) | complete output of Markdown, or a single line of another file | `--lines` renders a viewport; the `nvim` pager has no row limit |
| Over `--budget` seconds (default 5; `0` disables it) | complete output; outside Markdown, its first screen | `--budget` |
| Neovim silent for `--timeout` seconds (default 8) | both modes, each render step | `--timeout` |

The same happens when Neovim reports an error while rendering, such as one in render-markdown: the notice then says what it was.

A viewport falls back to the same viewport of bat's output (`--start-line` and the height select bat's lines),
so fzf previews show text instead of an error. Complete fallback output is paged like a normal render; with
the `nvim` pager it goes to `less -R`, since it is already ANSI text. `--fallback=none` reports the limit as an
error (exit 1) instead, as does a missing or failing bat. Very large Markdown tables
hit this: Neovim's Tree-sitter highlighter does per-line work for every injected tree, and each table cell is
one tree (see [docs/upstream](docs/upstream/neovim-treesitter-injection-cost.md)). `nvcat-dispatch`
uses `--budget=2` so fzf previews stay responsive.

Complete output of anything but Markdown is printed screen by screen as Neovim draws it, so a long file shows at once and
has no row limit. If that fails partway, nvcat says so and exits with status 3, and what it has printed stays. With an
external pager or `--pace`, the output is complete before any of it shows, and `--budget` covers all of it.

Input is not streamed. The whole of it is read into memory and loaded into one Neovim buffer, and
Tree-sitter parses all of it, even for a one-screen viewport, so time and memory grow with the input size,
not the output. A 40-row viewport of plain prose, measured 2026-10-31 under load 6 (times are high):

| Input | Time | Neovim peak RSS |
|---|---|---|
| 0.1 MiB | 0.6 s | 25 MiB |
| 1 MiB | 1.8 s | 80 MiB |
| 5 MiB | 6 s | 320 MiB |
| 9.9 MiB | 13 s | 615 MiB |

Large files are therefore not a supported use: the practical limit is time, well before the 10 MiB cap, and
Markdown tables cost much more per byte than prose (see above). Complete Markdown output stops at 1,000 rows, roughly
a few hundred source lines of prose.

### Syntax engine

`--syntax auto` (the default) highlights with Tree-sitter when the language has a highlights query and with
Vim's regex syntax files otherwise. `--syntax regex` always uses the regex syntax; for Markdown that also
skips render-markdown, so the raw Markdown is shown with Vim's markdown syntax. It is mainly a comparison and
an escape hatch for a slow or broken parser (Tree-sitter's query compilation dominates some filetypes, see
[docs/PERFORMANCE.md](docs/PERFORMANCE.md)). The built-in pager honours it too.

Neovim's Tree-sitter highlighter visits every syntax tree of a Markdown document for each line it draws, and there is one per
inline span and table cell. Neovim 0.12.7, 0.13 and later make that cheap
([neovim#42735](https://github.com/neovim/neovim/pull/42735)); on 0.12.0 to 0.12.6 a long table takes up to 3.7 times as long
(600 rows: 2.3 s instead of 0.63 s), with the same output.

Neovim 0.14 also searches those trees for the height of each line. nvcat answers that from an index by row. It patches
private Neovim internals, checks each one first and stays off when one has changed. `highlight_index` in `--timings` shows
`on`, `off`, `not needed` or why it is unavailable, and `NVCAT_HIGHLIGHT_INDEX=0` turns it off.

### Worker for fzf previews

fzf previews through `nvcat-dispatch` come from a worker: one Neovim that stays running, so that moving through a list does
not start one per file. `NVCAT_WORKER=0` turns that off, and `NVCAT_WORKER=1` turns it on for `nvcat` itself:

```sh
NVCAT_WORKER=1 fzf --preview 'nvcat {}'
```

A repeat preview takes about 80 ms where a fresh one takes about 390 ms on the benchmark samples; the first of a filetype
saves less, because Neovim still loads its queries. Output is byte-identical. It applies inside an fzf preview to
`nvcat FILE` and to `--all`, `--paging=never`, `--budget` and `--filetype`, which covers `nvcat-dispatch`; any other flag
renders the usual way. Through the router the gain is smaller on long documents, because complete output still draws every
row. The first preview starts the worker and renders by itself, and whatever the worker cannot serve (a binary or oversized
file, an error, a worker busy for 2 s beyond any budget) renders the usual way, so a failure costs time and not output. A
document over its budget goes straight to the fallback.

The worker listens on a socket in `$XDG_RUNTIME_DIR/nvcat`, else `/tmp/nvcat-worker-UID`: a directory only you can enter,
and it refuses other users' connections. It restarts Neovim when the theme, config, parsers or `NVCAT_*` variables change or
past 200 MiB, stops a preview whose client has gone, and exits when nvcat is updated, or after `NVCAT_WORKER_IDLE` seconds
without a request (default 600). While it runs it holds about 80-100 MiB. `benchmarks/worker` measures all this against a fresh nvcat.

### Timings

`--timings` prints, after the output, how long each phase took and the peak memory, on stderr; stdout is
unchanged. `--timings-json` prints the same as one JSON object for scripts. Phases: Python imports, config,
input, Neovim startup (split into Neovim's own start, the profile, and each setup step: theme, render-markdown,
icons, query tuning), `open` (edit, filetype, parser load, `vim.treesitter.start`, which compiles the queries,
and the synchronous parse, or the regex syntax load), `injected languages` (the share of parse, and of render or
redraw under frames, that loads parsers and queries for embedded languages), frames (the first frame and any resize rounds for
complete output, with render-markdown's render, the wait in Neovim's event queue, and Neovim's redraw summed
over all ready callbacks; `ready_callbacks` counts those), ANSI encoding,
close, and output. `rpc handling (python)` is the part of the waits that Python spent decoding redraw events,
not extra time. The Neovim pager is not timed. Timings are printed on failures too.

Install with `just install` (see [Install](#install)).

## fzf

```sh
printf '%s\n' ./*.md |
  fzf --preview 'nvcat --all -- {}' \
      --preview-window 'right:75%:nowrap' \
      --bind 'resize:refresh-preview'
```

fzf quotes `{}` for the shell, so names with spaces, quotes, `|` or `$` arrive intact; the `--` keeps a
name that starts with `-` from being read as an option. To preview grep matches, split them on a tab rather
than `:`, which filenames can contain (`c:d.md` would otherwise become the file `c`):

```sh
rg --line-number --with-filename --field-match-separator=$'\t' PATTERN |
  fzf --delimiter '\t' --preview 'nvcat --highlight-line {2} -- {1}'
```

Names containing a tab or newline cannot be represented as fzf lines this way.

`--all` emits the complete document for scrolling. Omit it for a single viewport, sized using
`FZF_PREVIEW_COLUMNS` and `FZF_PREVIEW_LINES` (see [Output modes](#output-modes)). Neovim performs wrapping; refreshing on resize recomputes layout.
For a mixed-file preview, use `nvcat-dispatch`: it sends Markdown and the other filetypes in
[SYNTAX.md](SYNTAX.md) to nvcat and everything else to bat, and falls back to bat if nvcat fails:

```sh
fzf --preview 'nvcat-dispatch -- {}' --preview-window 'right:75%:nowrap' --bind 'resize:refresh-preview'
nvcat-dispatch --print -- path/to/file   # print the filetype; exit 1 when bat would handle it
```

`--` ends the options, so a file named `--print` or starting with `-` is still a file.
[examples/fzf-files](examples/fzf-files) is a complete file picker built this way (`examples/fzf-files DIR`):
fd or find lists the files, the preview follows resizes, and `ctrl-/` moves or hides it.

For a glob Neovim assigns by content, `--print` prints `auto` and the file goes to `nvcat --filetype auto`,
which costs a Neovim start before bat takes over when the content is not one of nvcat's filetypes.

The script is a generated bash `case` (a few milliseconds, no Neovim or Python start-up); the generated
filetypes sit in a second stage that bash only parses for files the first stage does not match. It is built
on each machine (`just install` or `just dispatch`, which run `./gen-dispatch`), since it embeds that
machine's bat syntaxes and `--map-syntax` globs; without bat it routes nvcat's filetypes only. Regenerate it
after editing [filetypes.json](filetypes.json) or changing bat's syntaxes or `--map-syntax` config. The test
suite generates its own (tests/setup_suite.bash). Run `./gen-filetypes` (which also regenerates SYNTAX.md's
coverage lists) first when Neovim, its syntax files or parsers, or bat change (`just filetypes` runs both);
`tests/dispatch.bats` fails while filetypes.regex.json is stale. See
[development and integration notes](docs/DEVELOPMENT.md).

## Benchmarks

```sh
benchmarks/run            # waits for load <= 0.6 x CPUs, records, updates SYNTAX.md
benchmarks/run --dry-run  # print the table only
benchmarks/compare v0.27.0 --sample large --mode viewport  # a ref against the working tree; records nothing
```

Renders four generated samples ([benchmarks/](benchmarks/): small, medium, large, and a code-fence-heavy
one; regenerate them with `benchmarks/generate.py`) in complete, viewport, and fzf mode (fzf's preview
variables, which is the time to the first usable preview), appends the medians of wall time, startup and peak
Neovim and Python RSS to `benchmarks/history.tsv`, and rewrites the comparison table in
[SYNTAX.md](SYNTAX.md#markdown-rendering-benchmarks) against the average of all earlier runs. Run it after
every change. To check whether one change made a difference, also on a machine in use, use `benchmarks/compare`: the
two trees take turns, and a row counts as slower or faster only when the middle 50% of the differences is on one side
of zero. It also says whether the output changed. The samples and modes run round-robin, so a burst of load from another process spreads over
all rows; a run is printed but not recorded (exit 3) when the load ends above the gate or startup, which does
not depend on the document, is over 1.5 times its median of the last five runs. `--record-noisy` records it
anyway, for a startup that really changed.

```sh
benchmarks/filetypes                    # every filetypes.json entry; records; several minutes
benchmarks/filetypes --only cuda,astro  # some filetypes
benchmarks/filetypes --quick --check    # fixtures only, compare with the baseline, record nothing
```

Times each filetype on its fixture and on that fixture repeated to 500 lines with hyperfine: complete output,
`--syntax regex`, a viewport, bat, and `nvcat-dispatch`, plus one `--timings-json` run for the phase
split. Results go to `benchmarks/filetypes.tsv` and [docs/PERFORMANCE.md](docs/PERFORMANCE.md). `--check`
exits 1 when a filetype got slower than the baseline by 25% and 50 ms (`--threshold`, `--min-ms`). Needs
hyperfine. `just bench-filetypes` runs it.

## Tests

CI runs the suite on a clean Ubuntu 24.04 against Neovim 0.11.7, 0.12.6, 0.12.7 and 0.13.0 (`tests/ci-setup` pins the tools
and plugins),
with only the parsers Neovim bundles. A nightly run does the same with Neovim's nightly build, and
with the plugins' newest commits.

```sh
bats tests/
```

`just test` runs the same. Files: `dispatch.bats` (routing, with stub commands), `render.bats` (every table
filetype through the configured Neovim), `pager.bats` (the built-in Neovim pager, driven in a pty),
`paging.bats` (external pagers), `fallback.bats` (every limit), `config.bats`, `timings.bats` (`--timings`,
`--syntax`), `dependencies.bats` (query mismatches, missing dependencies), `inputs.bats` (extension case,
symbolic links, unreadable and empty inputs), `version.bats`,
`benchmarks.bats` (the benchmark scripts), `completions.bats` (shell completion; fish only where it is installed), `help.bats` (help, man pages and their agreement with the parser and completions),
`attributes.bats` (underline styles, hyperlinks),
`reference.bats` (the reference documents at 40, 80 and 120 columns; wide, combining and emoji cells),
`robustness.bats`
(tails, viewports, filenames, stdin, modelines, errors, terminal round trip, signal cleanup, immutability,
sandbox), `languages.bats` (code-fence colors), and `fzf.bats` (a real fzf session; skipped without fzf).
Python helpers live in `tests/helpers/`; fixtures in `tests/fixtures/`. Tests that need a configured theme
skip without one.

## Code highlighting

Label fenced blocks with `c`, `cpp`, `rust`, `bash`, `go`, `python`, `javascript`, or `sql`:

````markdown
```rust
let message = "hello";
```
````

Verified aliases include `c++`, `cxx`, `cc`, `sh`, `shell`, `js`, and `py`.
Single-backtick spans retain inline-code styling without identifying a programming language.

## Architecture and limits

Python starts a private embedded Neovim with `profile.lua`, temporary XDG directories, and plugin managers
disabled. The profile loads selected editor settings and parser/query pairs. After render-markdown signals
readiness, Python converts the RGB screen grid into ANSI output and closes Neovim.

`readonly.py` restricts filesystem writes with Linux Landlock to the per-run `/tmp/nvcat-*` directory
(and terminal devices), which is also `TMPDIR` for Neovim and external pagers. A Neovim that renders to a pipe or a preview, or
prints, also has no TCP (Landlock ABI 4) and cannot signal or reach by abstract socket a process outside (ABI 6); the pagers do, for clipboard tools. A small child forked before
the sandbox removes that directory once nvcat exits, however it exits. The query extension handles C++ fence labels.
Each invocation starts a new Neovim, except fzf previews with [the worker](#worker-for-fzf-previews) on. Width is limited to 10–500 columns;
input over 10 MiB and complete Markdown output over 1,000 screen rows fall back to bat (see
[Limits and fallback](#limits-and-fallback)). A viewport still loads the whole input file.

### Terminals and fonts

Looked at on 2026-12-31 (0.55.0), printed with `nvcat -c` on a terminal background unlike the theme's, with Noto Color Emoji and
Noto Sans CJK for what the font lacks:

| Terminal | Hack Nerd Font | DejaVuSansM Nerd Font |
|---|---|---|
| Kitty 0.45.0 | all right | all right, but for one Nerd Font icon (U+F015) drawn as another glyph |
| Alacritty 0.18.0-dev | right, but for joined emoji | the same, and combining marks are drawn beside their letter |
| Alacritty 0.18.0-dev in tmux | right, but for joined emoji | not looked at |
| xterm 407 | right, but for joined emoji | the same, with gaps in the line above a code block |

Right means: the terminal's own background shows wherever the theme sets none, and CJK, full-width and half-width
characters, emoji, flags, combining marks, Nerd Font icons and box drawing keep table borders aligned. Joined emoji are
those of several code points: with a variation selector (`❤️`), a skin tone (`👍🏽`) or a joiner (`👩‍💻`). Neovim gives each
two columns, as Kitty does; the others draw their parts one by one, narrower or wider. What nvcat prints on a terminal keeps the rest of the
row in place all the same, by moving the cursor past each, and shows only the first part of one drawn too wide. Output to a pipe, a file,
fzf or an external pager has no cursor movements, so there the rest of the row is shifted.

CI runs the test suite against the Neovim releases listed under [Requirements](#requirements) and, each night, against
Neovim's nightly build.
