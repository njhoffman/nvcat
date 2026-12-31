"""The one description of nvcat's and nvcat-dispatch's command lines: their commands, switches, operands and
examples. The argument parser (parser()), --help, the man pages, the README's usage blocks and the bash, zsh and
fish completions are all made from it (nvcat_help.py, completions.py), so none of them can name a switch, a value
or a command the others lack.

Light on purpose: --help imports it without nvcat_cli, so that help starts in a few tens of milliseconds."""

from pathlib import Path

import config

ROOT = Path(__file__).resolve().parent
# Neovim clamps 'lines', and so the UI grid, to 1000 rows; nvcat_cli imports these two from here.
MAX_ROWS = 1000
DEFAULT_TIMEOUT = 8
DEFAULT_BUDGET = 5.0
WORKER_IDLE = 600


def version():
  try:
    return (ROOT / "VERSION").read_text(encoding="utf-8").strip()
  except OSError:
    return "unknown"


class Switch:
  """One switch. forms: every spelling, as --help lists them (short forms first); flags: those argparse is given
  (default: forms). value: the placeholder of a value it takes; optional: the value may be left out (then only
  as --name=VALUE; nvcat_cli.bare_values also takes --paging's as the next word). values: (word, description) pairs, the values it allows, which help names and completion
  offers (an UPPERCASE word among them stands for any value of that kind); complete: what else completion offers
  (filetype, command, number). default: the default as help states it; initial: argparse's default. argparse:
  add_argument's other keywords. group: argparse's mutually exclusive group, which the zsh completion keeps apart too."""

  def __init__(self, forms, text, value=None, optional=False, values=(), complete=None, default=None, flags=None,
               group=None, initial=None, **argparse):
    self.forms, self.text, self.value, self.optional = forms, text, value, optional
    self.values, self.complete, self.default, self.group = list(values), complete, default, group
    self.initial = initial
    self.flags, self.argparse = flags or [form for form in forms if not form.startswith("--no-")], argparse

  @property
  def label(self):
    """The switch as --help writes it: -o VALUE for a short form, --name=VALUE for a long one."""
    def form(name):
      if not self.value:
        return name
      return f"{name}={self.value}" if name.startswith("--") else f"{name} {self.value}"
    return ", ".join(form(name) for name in self.forms)

  @property
  def description(self):
    """The text with its allowed values and default, as the help's last parenthesis."""
    words = [word for word, _ in self.values]
    if words and self.default is not None:
      tail = f" ({', '.join(words)}; default: {self.default})"
    elif words:
      tail = f" ({', '.join(words)})"
    elif self.default is not None:
      tail = f" (default: {self.default})"
    else:
      tail = ""
    return self.text + tail

  @property
  def words(self):
    """The literal values it allows, those completion offers by name."""
    return [word for word, _ in self.values if not word.isupper()]

  @property
  def summary(self):
    """The first sentence of the text, for completion menus."""
    return self.text.split(". ")[0].split("; ")[0].rstrip(".")


HELP = Switch(["-h", "--help"], "Print this help and exit")
# The statusline styles' descriptions, for help, completion and their topic pages.
STATUSLINE_TEXT = {"default": "the file, search count, tail, wrap, line and position",
                   "full": "default with the filetype, size and column",
                   "powerline": "full in colored blocks with powerline separators", "none": "no status line"}
WHEN = [("auto", "on a terminal, in fzf previews and in Neovim"), ("always", "also when piped"),
        ("never", "plain text")]

NVCAT_SWITCHES = [
  HELP,
  Switch(["-v", "--version"], "Print the version and exit", action="version"),
  Switch(["--filetype"], "The Neovim filetype to render as; auto: Neovim detects, and bat takes a filetype outside "
         "nvcat's tables; any: as without it, and bat takes a file Neovim cannot highlight or bat colors better",
         value="FILETYPE", complete="filetype",
         values=[("FILETYPE", ""), ("auto", "Neovim detects; bat for filetypes nvcat lacks"),
                 ("any", "as without it; bat for files Neovim cannot highlight")],
         default="a modeline, the file's name, Neovim's detection, then markdown"),
  Switch(["--columns"], "Output width", value="N", complete="number", default="the fzf preview's or terminal's",
         type="positive"),
  Switch(["--lines"], "Print one viewport of N rows instead of the complete document", value="N",
         complete="number", group="mode", type="positive"),
  Switch(["--all"], f"Print the complete document, Markdown up to {MAX_ROWS} screen rows; with --check, compile "
         "every installed parser's queries too", group="mode", action="store_true"),
  Switch(["--start-line"], "The first source line of a viewport", value="N", complete="number", default=1,
         type="positive"),
  Switch(["--highlight-line"], "Highlight source line N. A viewport without --start-line has it in the middle, and the nvim pager opens "
         "at it", value="N", complete="number", type="positive"),
  Switch(["-n", "--number"], "Line numbers of the source, blank on rows that only the rendering has", action="store_true"),
  Switch(["-p", "--paging"], "Page the complete document; auto pages it on a terminal outside fzf and Neovim when "
         "it is taller than the screen. Alone: always", value="WHEN", optional=True, nargs="?", const="always",
         choices=["auto", "always", "never"],
         values=[("auto", "on a terminal, when taller than the screen"), ("always", "always page"),
                 ("never", "print")], default="auto", initial="auto"),
  Switch(["-c", "--cat"], "Print without paging, as --paging=never (the last of the two wins)", dest="paging",
         action="store_const", const="never"),
  Switch(["-f", "-t", "--follow", "--tail"], "Page the file and reload it as it changes, staying at the end while "
         "the cursor is on the last line, like less +F. Needs the nvim pager, a terminal and one file",
         flags=["-f", "--follow", "-t", "--tail"], dest="follow", action="store_true"),
  Switch(["--statusline"], "The nvim pager's status line: a style, or a format such as "
         "'{file}{=}{line}/{lines} {percent}' with the tokens "
         + " ".join(f"{{{token}}}" for token in config.STATUSLINE_TOKENS)
         + ". Alone: default. Alt-s hides it", value="STYLE", optional=True, nargs="?", const="default",
         values=[(style, STATUSLINE_TEXT[style]) for style in config.STATUSLINE_STYLES], default="the statusline setting, then default"),
  Switch(["--scrollbar", "--no-scrollbar"], "A scrollbar in the nvim pager, or none", flags=["--scrollbar"],
         action="BooleanOptionalAction", default="the scrollbar setting, then shown"),
  Switch(["--pace"], "Print to a terminal at a readable pace, RATE visible characters a second, instead of "
         f"paging; alone or on: {config.DEFAULT_PACE:.0f}. Pipes and fzf previews are not paced", value="RATE",
         optional=True, complete="number", nargs="?", const="on", type="pace",
         values=[("on", f"{config.DEFAULT_PACE:.0f} characters a second"), ("off", "no pacing"), ("RATE", "")],
         default="the pace setting, then off"),
  Switch(["--pager"], "The pager for the complete document: nvim, the built-in Neovim pager; less, less -R; or a "
         "pager command line", value="PAGER", complete="command",
         values=[("nvim", "the built-in Neovim pager"), ("less", "less -R"), ("COMMAND", "")],
         default="the pager setting, then nvim"),
  Switch(["--color"], "Color and other escape sequences in the output; auto: on a terminal, in fzf previews and "
         "in Neovim", value="WHEN", values=WHEN, default="the color setting, then off with NO_COLOR, then always"),
  Switch(["--hyperlinks"], "OSC 8 hyperlinks for Markdown links; auto: on, unless a pager command other than less "
         "may show the output", value="WHEN", values=WHEN, default="the hyperlinks setting, then auto"),
  Switch(["--budget"], "Seconds for the complete document, or the first screen of it outside Markdown, before the "
         "fallback; 0: no limit", value="SECONDS", complete="number", default=f"{DEFAULT_BUDGET:g}", initial=DEFAULT_BUDGET,
         type="float"),
  Switch(["--fallback"], "What renders the input once a size, row, --budget or --timeout limit is reached",
         value="RENDERER", values=[("bat", "bat renders it"), ("none", "exit 1 without output")], default="bat",
         initial="bat"),
  Switch(["--nvim"], "The Neovim executable", value="PATH", complete="command",
         default="the nvim setting, then nvim on PATH"),
  Switch(["--check"], "Print the resolved settings and dependency versions, compile the Tree-sitter queries of "
         "the filetype table's languages, then exit; exit 1 when something required is missing", action="store_true"),
  Switch(["--timeout"], "Seconds Neovim may take for one render step before the fallback", value="SECONDS",
         complete="number", default=DEFAULT_TIMEOUT, initial=DEFAULT_TIMEOUT, type="positive"),
  Switch(["--syntax"], "The highlighting engine; auto: Tree-sitter when the language has a highlights query, "
         "else Vim's regex syntax; regex: always Vim's regex syntax, and Markdown without render-markdown",
         value="ENGINE", values=[("auto", "Tree-sitter, else regex syntax"), ("regex", "Vim's regex syntax")],
         default="auto", initial="auto"),
  Switch(["--filetypes"], "List the filetypes nvcat handles, then exit: filetype, table, globs and the globs "
         "Neovim may detect as it, tab-separated", action="store_true"),
  Switch(["--ansi"], "Show the ANSI colors that the input has, and man's bold and underline, instead of a filetype's; every other escape "
         "sequence is dropped. Input from a pipe that has colors gets this by itself, unless --filetype names what it is",
         action="store_true"),
  Switch(["--timings"], "After rendering, print the time of each phase and the peak memory to stderr",
         group="report", dest="timings", action="store_const", const="table"),
  Switch(["--timings-json"], "As --timings, as one JSON object", group="report", dest="timings",
         action="store_const", const="json"),
]

SHELLS = [("bash", "a script for bash-completion or ~/.bashrc"), ("zsh", "a _nvcat function for $fpath"),
          ("fish", "a script for ~/.config/fish/completions")]
PROGRAM_NAMES = [("nvcat", "nvcat(1), this command"), ("nvcat-dispatch", "nvcat-dispatch(1), the fzf preview router")]


class Command:
  """A word after nvcat that is not a file: name (and other names it answers to), its line-1 summary, usage
  lines, description, arguments and examples."""

  def __init__(self, name, summary, usage, arguments, examples, description=None, aliases=(), see_also=()):
    self.name, self.summary, self.usage, self.arguments = name, summary, usage, arguments
    self.examples, self.description, self.aliases, self.see_also = examples, description, list(aliases), see_also
    self.switches = [HELP]
    self.operands = arguments  # (word, description): what completion offers as its operand.


class Program:
  def __init__(self, name, summary, usage, switches, examples, commands=(), arguments=(), environment=(),
               files=(), description=None, see_also=(), manual=None):
    self.name, self.summary, self.usage, self.switches, self.examples = name, summary, usage, switches, examples
    self.commands, self.arguments, self.environment, self.files = list(commands), arguments, environment, files
    self.description, self.see_also, self.manual = description, see_also, manual

  def command(self, name):
    """The command called name, or None."""
    return next((command for command in self.commands if name == command.name or name in command.aliases), None)


COMPLETION = Command(
  "completion", "Print a shell completion script for bash, zsh or fish",
  ["nvcat completion bash | zsh | fish"],
  SHELLS,
  [("nvcat completion zsh > ~/.local/share/zsh/site-functions/_nvcat",
    "Save the zsh completion where compinit finds it (just completions does this for each shell)"),
   ("nvcat completion bash > ~/.local/share/bash-completion/completions/nvcat",
    "Save the bash completion where bash-completion loads it")],
  description="The script completes the commands, the switches with their values and the filetypes of this "
  "machine's tables, each with its summary (asked for when you press Tab), the help topics and files, for nvcat "
  "and nvcat-dispatch. source <(nvcat completion bash) loads it into the running shell. completions is another "
  "name for it. A lone nvcat completion opens a file of that name if there is one.",
  aliases=["completions"], see_also=["nvcat manpage"])

MANPAGE = Command(
  "manpage", "Print the man page of nvcat or nvcat-dispatch, in roff",
  ["nvcat manpage [nvcat | nvcat-dispatch]"],
  PROGRAM_NAMES,
  [("nvcat manpage | man -l -", "Read nvcat(1) without installing it"),
   ("nvcat manpage nvcat-dispatch > ~/.local/share/man/man1/nvcat-dispatch.1",
    "Install nvcat-dispatch(1) (just man installs both)")],
  description="Both pages are made from the same description as --help. A lone nvcat manpage opens a file of that "
  "name if there is one.",
  see_also=["nvcat completion"])

HELP_COMMAND = Command(
  "help", "Print the help of a command, or a topic: a switch value or a filetype",
  ["nvcat help [COMMAND | TOPIC]", "nvcat help --list"],
  [("COMMAND", "A command, as nvcat COMMAND --help prints it"),
   ("TOPIC", "A value a switch or command takes, such as never or zsh, or a filetype of nvcat --filetypes")],
  [("nvcat help never", "What never means for each switch that takes it"),
   ("nvcat help markdown", "The globs nvcat renders as markdown, and how"),
   ("nvcat help completion", "The same as nvcat completion --help"),
   ("nvcat help --list", "Every topic with its kind and summary")],
  description="A topic page says what a value means wherever nvcat takes it, with its usage and examples; each "
  "value completion offers has one, and so has each filetype of this machine's tables. A lone nvcat help prints "
  "nvcat --help; with a file named help in the directory, nvcat help WORD renders the files unless WORD is a "
  "command.",
  see_also=["nvcat --help"])
HELP_COMMAND.switches = [HELP, Switch(["-l", "--list"], "Print every topic, tab-separated: the topic, its kinds "
                                      "(value, filetype) and its summary, then exit")]
HELP_COMMAND.operands = []  # Completion offers the commands and the topics (completions.py).

NVCAT = Program(
  "nvcat", "Print a file as Neovim shows it: a cat, a pager and an fzf preview",
  ["nvcat [switches] [FILE ...]", "nvcat --check [--all]", "nvcat --filetypes", "nvcat COMMAND [ARGUMENT]"],
  NVCAT_SWITCHES,
  [("nvcat README.md", "Render a Markdown file with your theme, paged when it is taller than the terminal"),
   ("nvcat -c conf.d/*.conf", "Print several files, each under its name; without -c, page them"),
   ("nvcat -c --filetype=diff <(git diff)", "Render a command's output as a diff, without paging"),
   ("nvcat --columns=80 --lines=24 --start-line=40 README.md", "One 80x24 screen from source line 40, as a preview"),
   ("nvcat --check", "Show the resolved settings, the dependencies, and what is missing")],
  commands=[COMPLETION, MANPAGE, HELP_COMMAND],
  arguments=[("FILE", "A file or a pipe such as <(command). Several open in one nvim pager, where L and H show the next and "
              "previous file; with -c they print one after another, each under its name"),
             ("-", "stdin, which is also read without a FILE when it is not a terminal")],
  environment=[("NVCAT_CONFIG", "The config file (default: ~/.config/nvcat/config.toml)"),
               ("NVCAT_KEY", "Overrides one setting, such as NVCAT_PAGER, NVCAT_COLOR or NVCAT_PACE"),
               ("NVCAT_WORKER", "1: fzf previews from a Neovim that stays running; 0: never (nvcat-dispatch: 1)"),
               ("NVCAT_WORKER_IDLE", f"Seconds the worker waits for a preview, then exits (default: {WORKER_IDLE})"),
               ("FZF_PREVIEW_COLUMNS", "With FZF_PREVIEW_LINES, an fzf preview: its width and height, and no pager"),
               ("NO_COLOR", "No color, unless --color or the color setting asks for it")],
  files=[("~/.config/nvcat/config.toml", "The settings; nvcat --check shows them, config.example.toml lists them"),
         ("$XDG_RUNTIME_DIR/nvcat", "The preview worker's socket directory")],
  description="nvcat renders a file in an isolated Neovim with your colorscheme or theme, Tree-sitter or regex "
  "syntax, and render-markdown for Markdown, and prints the screen as ANSI text: the complete document, paged on a "
  "terminal, or one viewport for an fzf preview (fzf --preview 'nvcat-dispatch {}'). A file nvcat cannot render in "
  "time, or at all, goes to bat.",
  see_also=["nvcat-dispatch(1)", "nvim(1)", "bat(1)", "fzf(1)", "less(1)"])

DISPATCH = Program(
  "nvcat-dispatch", "Render a file with nvcat, or with bat when bat colors it better",
  ["nvcat-dispatch [--print] [--] FILE"],
  [HELP,
   Switch(["--print"], "Print the filetype nvcat would render FILE as, without rendering; exit 1 when bat takes "
          "it. auto: Neovim detects by content")],
  [("nvcat-dispatch README.md", "Render with nvcat, or with bat for a file bat handles better"),
   ("nvcat-dispatch --print justfile", "Show the filetype nvcat would use for a justfile")],
  arguments=[("FILE", "The file to render"), ("--", "Ends the switches, for a FILE named --print or starting with -")],
  environment=[("NVCAT", "The nvcat command (default: nvcat)"), ("BAT", "The bat command (default: bat)"),
               ("NVCAT_WORKER", "0: render without the preview worker (default: 1)"),
               ("NVCAT_COLOR", "Color in bat's output too (auto, always, never; default: none with NO_COLOR)")],
  description="A fast bash router generated from nvcat's filetype tables and this machine's bat (just dispatch): a "
  "modeline naming one of nvcat's filetypes wins, then the file's name. nvcat renders the complete document without "
  "paging, within 2 seconds; anything else, and any nvcat error, goes to bat. It is fzf's previewer in fzf --preview "
  "'nvcat-dispatch {}'.",
  see_also=["nvcat(1)", "bat(1)", "fzf(1)"])

PROGRAMS = {program.name: program for program in (NVCAT, DISPATCH)}


def parser():
  """nvcat's argument parser, from NVCAT_SWITCHES. -h is the help module's, which runs before it."""
  import argparse

  class ValidationFormatter(argparse.HelpFormatter):
    """What argparse checks each option's metavar with. Choosing a color theme for that, as Python 3.14 does,
    imports dataclasses and inspect: about 20 ms of every start."""

    def _set_color(self, *_):
      pass

  class Parser(argparse.ArgumentParser):
    def __init__(self, *arguments, **keywords):
      super().__init__(*arguments, **keywords)
      self.color = False

    def _get_validation_formatter(self):  # Python 3.14; earlier versions neither call it nor have a theme.
      return ValidationFormatter(prog=self.prog)

  def positive(value):
    number = int(value)
    if number < 1:
      raise argparse.ArgumentTypeError("Expected a positive integer")
    return number

  def pace(value):
    try:
      config.pace_rate(value)
    except ValueError as error:
      raise argparse.ArgumentTypeError(str(error)) from None
    return value

  types = {"positive": positive, "pace": pace, "float": float}
  result = Parser(prog="nvcat", usage="\n  ".join(NVCAT.usage), add_help=False)
  groups = {}
  for switch in NVCAT_SWITCHES:
    if switch is HELP:
      continue  # nvcat_help answers it before parsing.
    keywords = dict(switch.argparse)
    if "type" in keywords:
      keywords["type"] = types[keywords["type"]]
    if keywords.get("action") == "BooleanOptionalAction":
      keywords["action"] = argparse.BooleanOptionalAction
    if keywords.get("action") == "version":
      keywords["version"] = f"nvcat {version()}"
    if switch.value:
      keywords["metavar"] = switch.value
      if switch.words and not switch.optional and not switch.complete:
        keywords["choices"] = switch.words
    if switch.initial is not None:
      keywords["default"] = switch.initial
    target = result
    if switch.group:
      target = groups.setdefault(switch.group, result.add_mutually_exclusive_group())
    target.add_argument(*switch.flags, **keywords)
  result.add_argument("files", metavar="FILE", type=Path, nargs="*")
  return result


# Help topics: a page for each literal value that completion offers (nvcat help never), and one for each filetype
# of this machine's tables (nvcat help markdown). A value's page is built from where the switches and commands
# above take it, with the summary, introduction and examples below; a filetype's from the filetype tables.

class Use:
  """One place a topic's word is taken: label (--paging=never), what it means there, and the usage line."""

  def __init__(self, label, text, usage):
    self.label, self.text, self.usage = label, text, usage


class Topic:
  """A help topic: word, line-1 summary, its kinds (value, filetype), usage lines, the description's paragraph and
  table of uses, and its examples."""

  def __init__(self, word, summary, kinds, uses, introduction, examples, see_also=("nvcat --help",)):
    self.word, self.summary, self.kinds, self.uses = word, summary, list(kinds), list(uses)
    self.introduction, self.examples, self.see_also = introduction, list(examples), list(see_also)

  @property
  def usage(self):
    return list(dict.fromkeys(use.usage for use in self.uses))


# word: (summary, introduction, examples). Each word is checked against the switches and
# commands that take it (tests/help.bats): none may lack an entry, and none may be left over.
VALUE_TOPICS = {
  "auto": ("Let nvcat decide: a value of --filetype, --paging, --color and more",
           ("auto leaves the choice to nvcat: by what the output goes to, a terminal, a pipe, an fzf preview or "
            "Neovim, or by the file."),
           [("nvcat --paging=auto README.md", "Page README.md only when it is taller than the terminal"),
            ("nvcat --color=auto README.md | cat", "Plain text, since the output goes to a pipe"),
            ("nvcat -c --filetype=auto justfile", "Let Neovim detect the filetype; bat takes one nvcat lacks")]),
  "always": ("Always on: a value of --paging, --color and --hyperlinks",
             "always turns the behavior on whatever the output goes to, a pipe included.",
             [("nvcat --color=always README.md | less -R", "Keep the colors through a pipe to less"),
              ("nvcat --paging=always README.md", "Page README.md even when it fits on the screen, as -p does")]),
  "never": ("Always off: a value of --paging, --color and --hyperlinks",
            "never turns the behavior off, also on a terminal.",
            [("nvcat --paging=never README.md", "Print README.md without paging, as -c does"),
             ("nvcat --color=never README.md", "Plain text, also on a terminal"),
             ("nvcat --hyperlinks=never README.md", "Markdown links as text, without OSC 8 hyperlinks")]),
  "any": ("Render as Neovim would, leaving to bat what it highlights better",
          ("--filetype=any renders as without --filetype, and hands bat a file Neovim cannot highlight or bat "
           "colors better (csv, tsv, gitignore and a few more)."),
          [("nvcat -c --filetype=any justfile", "Render justfile with Neovim, or with bat when it does better")]),
  "default": ("The nvim pager's default status line",
              "The status line at the bottom of the nvim pager when no statusline setting picks another.",
              [("nvcat --statusline=default README.md", "Page README.md with the default status line")]),
  "full": ("The nvim pager's status line with the filetype, size and column",
           "The default status line with the filetype, the size and the cursor's column added.",
           [("nvcat --statusline=full README.md", "Page README.md with the full status line")]),
  "powerline": ("The nvim pager's full status line, in powerline blocks",
                ("The full status line drawn in colored blocks with powerline separators (Nerd Font glyphs; set "
                 "nerd_font = false for a terminal without them)."),
                [("nvcat --statusline=powerline README.md", "Page README.md with the powerline status line")]),
  "none": ("Nothing: no status line, or no fallback renderer",
           ("none leaves the thing out: the nvim pager's status line, or the fallback to bat once a limit is "
            "reached, so that nvcat exits 1 without output instead."),
           [("nvcat --statusline=none README.md", "Page README.md without a status line"),
            ("nvcat -c --fallback=none --budget=1 README.md", "Exit 1 instead of using bat after a second")]),
  "on": ("Print at a readable pace, the default rate of --pace",
         ("--pace=on prints to a terminal at the default rate instead of paging; pipes and fzf previews are not "
          "paced."),
         [("nvcat --pace=on README.md", "Print README.md at a readable pace")]),
  "off": ("No pacing: print at once, the default of --pace",
          "--pace=off prints without pacing, overriding a pace setting.",
          [("nvcat --pace=off README.md", "Print or page README.md at once")]),
  "nvim": ("The built-in Neovim pager, the default of --pager",
           "nvim pages the document in nvcat's own Neovim, with search, a status line, a scrollbar and --follow.",
           [("nvcat --pager=nvim README.md", "Page README.md in the built-in Neovim pager")]),
  "less": ("Page with less -R instead of the built-in Neovim pager",
           "less pages the rendered text with less -R, keeping its colors.",
           [("nvcat --pager=less README.md", "Page README.md with less")]),
  "bat": ("bat renders the input once nvcat reaches a limit, the default",
          "--fallback=bat hands the input to bat once a size, row, --budget or --timeout limit is reached.",
          [("nvcat -c --fallback=bat --budget=1 README.md", "Use bat when rendering takes over a second")]),
  "regex": ("Vim's regex syntax instead of Tree-sitter",
            "--syntax=regex highlights with Vim's regex syntax only, and renders Markdown without render-markdown.",
            [("nvcat -c --syntax=regex README.md", "Render README.md with regex syntax, without render-markdown")]),
  "bash": ("The bash completion script",
           ("nvcat completion bash prints a completion script for nvcat and nvcat-dispatch for bash-completion or "
            "~/.bashrc."),
           [("nvcat completion bash > ~/.local/share/bash-completion/completions/nvcat",
             "Save it where bash-completion loads it")]),
  "zsh": ("The zsh completion script",
          ("nvcat completion zsh prints a _nvcat function for a directory on $fpath, with a description for each "
           "command, switch, value and filetype."),
          [("nvcat completion zsh > ~/.local/share/zsh/site-functions/_nvcat", "Save it where compinit finds it")]),
  "fish": ("The fish completion script",
           "nvcat completion fish prints a completion script for ~/.config/fish/completions.",
           [("nvcat completion fish > ~/.config/fish/completions/nvcat.fish", "Save it where fish loads it")]),
  "nvcat": ("The man page nvcat(1), which nvcat manpage prints",
            "nvcat manpage nvcat prints nvcat(1) in roff, made from the same description as nvcat --help.",
            [("nvcat manpage nvcat | man -l -", "Read nvcat(1) without installing it")]),
  "nvcat-dispatch": ("The man page nvcat-dispatch(1), the fzf preview router's",
                     "nvcat manpage nvcat-dispatch prints nvcat-dispatch(1) in roff.",
                     [("nvcat manpage nvcat-dispatch | man -l -", "Read nvcat-dispatch(1) without installing it")]),
}


def value_uses():
  """{word: [Use]}: every literal value a switch or command of nvcat takes, where it takes it."""
  uses = {}
  for switch in NVCAT.switches:
    long = next((form for form in switch.forms if form.startswith("--")), None)
    for word, text in switch.values:
      if word in switch.words:
        uses.setdefault(word, []).append(Use(f"{long}={word}", text, f"nvcat {long}={word} [FILE ...]"))
  for command in NVCAT.commands:
    for word, text in command.operands:
      if not word.isupper():
        uses.setdefault(word, []).append(Use(f"{command.name} {word}", text, f"nvcat {command.name} {word}"))
  return uses


def fit(text, limit=70):
  """text cut at a word to at most limit characters."""
  if len(text) <= limit:
    return text
  return text[:limit + 1].rsplit(" ", 1)[0].rstrip(",:;")


def listed(head, items, limit=70):
  """head and as many of items as fit in limit characters, with "and N more" for the rest."""
  for count in range(len(items), 0, -1):
    rest = len(items) - count
    text = f"{head} {' '.join(items[:count])}" + (f" and {rest} more" if rest else "")
    if len(text) <= limit:
      return text
  return fit(f"{head} {len(items)} globs")


def filetype_topic(name, table, globs, detected):
  where = "filetypes.json" if table == "filetypes.json" else "the generated table (filetypes.regex.json)"
  if globs:
    summary = listed(f"The {name} filetype:", globs)
    text = f"files named {', '.join(globs)}"
  elif detected:
    summary = listed(f"The {name} filetype, by Neovim's detection:", detected)
    text = f"what Neovim detects as {name} by content"
  else:
    summary = fit(f"The {name} filetype, by Neovim's detection")
    text = f"what Neovim detects as {name}"
  introduction = (f"nvcat renders {text} as {name} ({where}), with Tree-sitter when the language has a highlights "
                  "query, else Vim's regex syntax; --filetype=" + name + " renders any input as " + name + ".")
  if detected:
    introduction += f" Neovim may also detect it by content in {', '.join(detected)}."
  return Topic(name, summary, ["filetype"],
               [Use(f"--filetype={name}", f"render as {name}", f"nvcat --filetype={name} [FILE ...]")],
               introduction,
               [(f"nvcat -c --filetype={name} -", f"Render what you type or paste as {name} (Ctrl-D ends it)"),
                (f"nvcat --filetypes | awk '$1 == \"{name}\"'", f"The globs nvcat renders as {name}")],
               see_also=["nvcat --filetypes", "nvcat help --list"])


def value_topics():
  """{word: Topic} of the values, without the filetype tables."""
  topics = {}
  for word, uses in value_uses().items():
    summary, introduction, examples = VALUE_TOPICS[word]
    topics[word] = Topic(word, summary, ["value"], uses, introduction, examples)
  return topics


def topics():
  """{word: Topic} of every topic: the values, then the filetypes. A word that is both (zsh) keeps the value's
  summary, and its page has the filetype's usage, paragraph and an example too."""
  import filetypes

  result = value_topics()
  for name, row in filetypes.listing().items():
    page = filetype_topic(name, *row)
    if name in result:
      value = result[name]
      value.kinds.append("filetype")
      value.summary = fit(f"{value.summary}, and the {name} filetype")
      value.uses += page.uses
      value.introduction += " " + page.introduction
      value.examples = (value.examples + page.examples[:1])[:5]
      value.see_also += [item for item in page.see_also if item not in value.see_also]
    else:
      result[name] = page
  return result


def topic(word):
  """The Topic of word, or None; reads the filetype tables only for a word that is not a value."""
  if word in VALUE_TOPICS:
    found = value_topics().get(word)
    try:
      import filetypes
      if found and word in filetypes.listing():
        return topics()[word]
    except OSError:
      pass
    return found
  try:
    return topics().get(word)
  except OSError:
    return None
