#!/usr/bin/python3
"""--help, the man pages and the README's usage blocks, in help-format v1, from nvcat_spec.py.

Help does nothing else: it reads no config, starts no Neovim, writes nothing. The nvcat command imports this module
only when its arguments ask for help (-h, --help, help), before nvcat_cli, so help takes a few tens of
milliseconds; nvcat-dispatch runs it as a script: nvcat_help.py nvcat-dispatch ARGUMENT...

  nvcat_help.py PROGRAM [ARGUMENT...]   the help those arguments ask for (PROGRAM: nvcat or nvcat-dispatch)
  nvcat_help.py --readme [--check]      rewrite README.md's usage blocks; with --check, exit 1 when they are stale
"""

import os
from pathlib import Path
import re
import sys

if __name__ == "__main__":  # Run as a script by nvcat-dispatch; PYTHONSAFEPATH leaves the script's directory out.
  sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import nvcat_spec as spec  # noqa: E402

ROOT = Path(__file__).resolve().parent
HELP_FLAGS = ("-h", "--help")
MAX_LABEL = 28  # A wider label puts its description on the next line.
BOLD, ACCENT, DIM, RESET = "\x1b[1m", "\x1b[36m", "\x1b[2m", "\x1b[0m"
PLACEHOLDER = re.compile(r"(?<![\w.-])([A-Z][A-Z0-9_]+)(?![\w.-])")
SWITCH = re.compile(r"(?<![\w-])(--?[a-zA-Z][\w-]*)")


class UnknownCommand(Exception):
  pass


def width(environ=None, stdout=None):
  """$FZF_PREVIEW_COLUMNS, then $COLUMNS, then the terminal's width, at most 100; 80 when none is known."""
  environ = os.environ if environ is None else environ
  stdout = sys.stdout if stdout is None else stdout
  for name in ("FZF_PREVIEW_COLUMNS", "COLUMNS"):
    value = environ.get(name, "").strip()
    if value.isdecimal() and int(value) > 0:
      return max(min(int(value), 100), 40)
  try:
    if stdout.isatty():
      return max(min(os.get_terminal_size(stdout.fileno()).columns, 100), 40)
  except (OSError, ValueError, AttributeError):
    pass
  return 80


def wants_color(arguments=(), environ=None, stdout=None):
  """Color on a terminal or with CLICOLOR_FORCE=1, none with NO_COLOR; --color=always or never decides first."""
  environ = os.environ if environ is None else environ
  stdout = sys.stdout if stdout is None else stdout
  mode = None
  for index, argument in enumerate(arguments):
    if argument.startswith("--color="):
      mode = argument.split("=", 1)[1]
    elif argument == "--color" and index + 1 < len(arguments):
      mode = arguments[index + 1]
  if mode in ("always", "never"):
    return mode == "always"
  if environ.get("NO_COLOR"):
    return False
  if environ.get("CLICOLOR_FORCE", "0") not in ("", "0"):
    return True
  try:
    return stdout.isatty()
  except (ValueError, AttributeError):
    return False


class Paint:
  """The colors of help: headings bold, command and switch names in the accent color, placeholders and the
  closing parenthesis of a description (values, default) dim. Without color each is the text as it is."""

  def __init__(self, color):
    self.color = color

  def _wrap(self, code, text):
    return f"{code}{text}{RESET}" if self.color and text else text

  def heading(self, text):
    return self._wrap(BOLD, text)

  def accent(self, text):
    return self._wrap(ACCENT, text)

  def dim(self, text):
    return self._wrap(DIM, text)

  def words(self, text):
    """Switches in the accent color and UPPERCASE placeholders dim, in a usage line, label or example."""
    if not self.color:
      return text
    text = SWITCH.sub(lambda match: self.accent(match[1]), text)
    return PLACEHOLDER.sub(lambda match: self.dim(match[1]), text)

  def command(self, text, program):
    """A command line: the program and the word after it in the accent color, then words()."""
    if not self.color or not text.startswith(program):
      return self.words(text)
    head, _, rest = text.partition(" ")
    sub = re.match(r"[a-z][a-z-]*(?=\s|$)", rest)
    if sub:
      return f"{self.accent(head)} {self.accent(sub[0])}{self.words(rest[sub.end():])}"
    return f"{self.accent(head)} {self.words(rest)}" if rest else self.accent(head)

  def description(self, lines):
    """The wrapped lines of a description, its closing parenthesis dim, also where it wraps."""
    if not self.color:
      return lines
    whole = " ".join(lines)
    match = re.search(r"\([^()]*\)$", whole)
    if not match:
      return lines
    result, offset = [], 0
    for line in lines:
      start = max(match.start() - offset, 0)
      offset += len(line) + 1
      result.append(line if start >= len(line) else line[:start] + self.dim(line[start:]))
    return result


def wrap(text, columns):
  """Lines of at most columns characters; a longer word stays whole on its own line."""
  lines, line = [], ""
  for word in text.split():
    if line and len(line) + 1 + len(word) > columns:
      lines.append(line)
      line = word
    else:
      line = f"{line} {word}" if line else word
  return lines + [line] if line else lines or [""]


def table(rows, columns, paint, label=None):
  """A two-column table at indent 2: descriptions start in one column and wrap in it."""
  if not rows:
    return []
  label = label or paint.words
  fitting = [name for name, _ in rows if len(name) <= MAX_LABEL] or [name for name, _ in rows]
  column = min(max(len(name) for name in fitting), MAX_LABEL) + 4
  text_width = max(columns - column, 20)
  lines = []
  for name, text in rows:
    described = paint.description(wrap(text, text_width)) if text else []
    head = f"  {label(name)}"
    if len(name) > column - 4 or not described:
      lines.append(head)
      lines += [" " * column + line for line in described]
      continue
    lines.append(head + " " * (column - 2 - len(name)) + described[0])
    lines += [" " * column + line for line in described[1:]]
  return lines


def section(title, lines, paint):
  return [paint.heading(f"{title}:"), *lines] if lines else []


def paragraph(text, columns):
  return [f"  {line}" for line in wrap(text, columns - 2)]


def examples(rows, columns, paint, program):
  lines = []
  for command, text in rows:
    lines.append(f"  {paint.command(command, program)}")
    lines += [f"      {line}" for line in wrap(text, columns - 6)]
  return lines


def join(sections):
  return "\n\n".join("\n".join(lines) for lines in sections if lines) + "\n"


def switch_rows(switches):
  return [(switch.label, switch.description) for switch in switches]


def program_help(program, columns, paint):
  """A program's own help: nvcat's top level, or nvcat-dispatch's."""
  name = program.name
  sections = [
    [f"{paint.heading(name)} - {program.summary}"],
    section("Usage", [f"  {paint.command(line, name)}" for line in program.usage], paint),
  ]
  if not program.commands and program.description:
    sections.append(section("Description", paragraph(program.description, columns), paint))
  if program.commands:
    sections.append(section("Commands", table([(command.name, command.summary) for command in program.commands],
                                              columns, paint, paint.accent), paint))
  sections += [
    section("Arguments", table(program.arguments, columns, paint), paint),
    section("Switches", table(switch_rows(program.switches), columns, paint), paint),
    section("Environment", table(program.environment, columns, paint), paint),
    section("Files", table(program.files, columns, paint, str), paint),
    section("Examples", examples(program.examples, columns, paint, name), paint),
  ]
  if program.commands:
    sections.append([f"Run {name} COMMAND --help for details."])
  elif program.see_also:
    sections.append(section("See also", paragraph(", ".join(program.see_also), columns), paint))
  return join(sections)


def command_help(program, command, columns, paint):
  name = f"{program.name} {command.name}"
  return join([
    [f"{paint.heading(name)} - {command.summary}"],
    section("Usage", [f"  {paint.command(line, program.name)}" for line in command.usage], paint),
    section("Description", paragraph(command.description, columns), paint) if command.description else [],
    section("Arguments", table(command.arguments, columns, paint, paint.accent), paint),
    section("Switches", table(switch_rows(command.switches), columns, paint)
            + [f"  Global switches: {paint.command(f'{program.name} --help', program.name)}"], paint),
    section("Examples", examples(command.examples, columns, paint, program.name), paint),
    section("See also", paragraph(", ".join(command.see_also), columns), paint) if command.see_also else [],
  ])


LIST_FLAGS = ("-l", "--list")


def requested(arguments, program="nvcat"):
  """What help arguments ask for: None for the program's own help, a Command for a command's, a Topic for a topic
  page, LIST_FLAGS for the list of topics; False when they ask for no help. Raises UnknownCommand for help on a
  command or topic the program lacks."""
  program = spec.PROGRAMS[program]
  before = arguments[:arguments.index("--")] if "--" in arguments else list(arguments)
  flags = any(argument in HELP_FLAGS for argument in before)
  if program.commands and before[:1] == ["help"]:
    rest = [argument for argument in before[1:] if argument not in HELP_FLAGS]
    if rest and rest[0] in LIST_FLAGS:
      return LIST_FLAGS
    command = program.command(rest[0]) if rest else None
    if not flags and not command and os.path.exists("help"):
      return False  # Files, the first named help, as for a lone `nvcat completion`.
    if not rest:
      return program.command("help") if flags else None
    if command:
      return command
    if topic := spec.topic(rest[0]):
      return topic
    raise UnknownCommand(f"unknown command or topic {rest[0]!r} (nvcat help --list lists the topics)")
  if not flags:
    return False
  return program.command(before[0]) if before and program.commands else None


def topic_help(topic, columns, paint):
  """A topic's page: line 1 nvcat TOPIC - summary, Usage, Description (a paragraph, then where the word is taken),
  Examples and See also."""
  uses = [(use.label, use.text) for use in topic.uses]
  return join([
    [f"{paint.heading(f'nvcat {topic.word}')} - {topic.summary}"],
    section("Usage", [f"  {paint.command(line, 'nvcat')}" for line in topic.usage], paint),
    section("Description", paragraph(topic.introduction, columns) + table(uses, columns, paint), paint),
    section("Examples", examples(topic.examples, columns, paint, "nvcat"), paint),
    section("See also", paragraph(", ".join(topic.see_also), columns), paint),
  ])


def topic_list():
  """Every topic, one line each: word, kinds (comma-separated) and summary, tab-separated."""
  return "".join(f"{word}\t{','.join(topic.kinds)}\t{topic.summary}\n" for word, topic in spec.topics().items())


def render(arguments, program="nvcat", environ=None, stdout=None):
  """The help text arguments ask for, or None."""
  command = requested(arguments, program)
  if command is False:
    return None
  if command is LIST_FLAGS:
    return topic_list()
  columns, paint = width(environ, stdout), Paint(wants_color(arguments, environ, stdout))
  if command is None:
    return program_help(spec.PROGRAMS[program], columns, paint)
  if isinstance(command, spec.Topic):
    return topic_help(command, columns, paint)
  return command_help(spec.PROGRAMS[program], command, columns, paint)


def main(arguments, program="nvcat"):
  """Print the help arguments ask for and return 0; None when they ask for none; 2 for an unknown command."""
  try:
    text = render(arguments, program)
  except UnknownCommand as error:
    sys.stderr.write(f"{program}: {error}\n")
    return 2
  if text is None:
    return None
  try:
    sys.stdout.write(text)
    sys.stdout.flush()
  except BrokenPipeError:
    os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
  return 0


# The man pages.

def roff(text):
  """Text as roff shows it: backslashes, hyphens that copy as hyphens, and no line read as a request."""
  lines = str(text).replace("\\", "\\e").replace("-", "\\-").split("\n")
  return "\n".join("\\&" + line if line.startswith((".", "'")) else line for line in lines)


def manpage(name="nvcat"):
  program = spec.PROGRAMS[name]

  def bold(text):
    return f"\\fB{roff(text)}\\fR"

  def item(label, text):
    return [".TP", label, roff(text)]

  def switch_label(switch):
    forms = []
    for form in switch.forms:
      if switch.value:
        separator = "=" if form.startswith("--") else " "
        forms.append(f"{bold(form)}{roff(separator)}\\fI{roff(switch.value)}\\fR")
      else:
        forms.append(bold(form))
    return ", ".join(forms)

  out = [f'.TH {roff(name.upper())} 1 "" "nvcat {roff(spec.version())}" "User Commands"',
         ".SH NAME", f"{roff(name)} \\- {roff(program.summary)}",
         ".SH SYNOPSIS"]
  for index, line in enumerate(program.usage):
    out += ([".br"] if index else []) + [roff(line)]
  if program.description:
    out += [".SH DESCRIPTION", roff(program.description)]
  if program.commands:
    out.append(".SH COMMANDS")
    for command in program.commands:
      out += [f".SS {roff(command.name)}", roff(f"{command.summary}."), ".PP", ".nf",
              roff("\n".join(command.usage)), ".fi"]
      if command.description:
        out += [".PP", roff(command.description)]
      for word, text in command.arguments:
        out += item(f"\\fI{roff(word)}\\fR" if word.isupper() else bold(word), text)
      for switch in command.switches[1:]:
        out += item(switch_label(switch), switch.description)
      if command.examples:
        out += [".PP", "Examples:"]
        for line, text in command.examples:
          out += item(bold(line), text)
  if program.commands:
    out += [".SH TOPICS", roff("nvcat help TOPIC prints a page for each value below and for each filetype of the "
                               "filetype tables (nvcat --filetypes); nvcat help --list lists them all.")]
    for word, topic in spec.value_topics().items():
      out += item(bold(word), topic.summary)
  if program.arguments:
    out.append(".SH ARGUMENTS")
    for word, text in program.arguments:
      out += item(f"\\fI{roff(word)}\\fR" if word.isupper() else bold(word), text)
  out.append(".SH OPTIONS")
  for switch in program.switches:
    out += item(switch_label(switch), switch.description)
  if program.environment:
    out.append(".SH ENVIRONMENT")
    for variable, text in program.environment:
      out += item(bold(variable), text)
  if program.files:
    out.append(".SH FILES")
    for path, text in program.files:
      out += item(f"\\fI{roff(path)}\\fR", text)
  out.append(".SH EXAMPLES")
  for line, text in program.examples:
    out += item(bold(line), text)
  if program.see_also:
    pages = []
    for page in program.see_also:
      match = re.fullmatch(r"(.+)\((\d)\)", page)
      pages.append(f"{bold(match[1])}({match[2]})" if match else bold(page))
    out += [".SH SEE ALSO", ", ".join(pages)]
  return "\n".join(out) + "\n"


# The README's usage blocks: each program's plain help at 80 columns, between markers.

README = ROOT / "README.md"


def readme_blocks(text):
  """text with each program's block replaced by its current help."""
  with open(os.devnull, "w") as nowhere:
    for name in spec.PROGRAMS:
      start, end = f"<!-- help:{name} start: generated by just docs from nvcat_spec.py -->", f"<!-- help:{name} end -->"
      body = render(["--help"], name, environ={"COLUMNS": "80", "NO_COLOR": "1"}, stdout=nowhere)
      block = f"{start}\n\n```text\n{body}```\n\n{end}"
      pattern = re.compile(re.escape(start) + ".*?" + re.escape(end), re.DOTALL)
      if not pattern.search(text):
        raise SystemExit(f"README.md lacks the {name} help block ({start})")
      text = pattern.sub(lambda _, block=block: block, text)
  return text


def readme(check=False):
  current = README.read_text(encoding="utf-8")
  updated = readme_blocks(current)
  if check:
    if updated != current:
      sys.stderr.write("README.md's help blocks are out of date: run just docs\n")
      return 1
    return 0
  if updated != current:
    README.write_text(updated, encoding="utf-8")
  return 0


if __name__ == "__main__":
  arguments = sys.argv[1:]
  if arguments[:1] == ["--readme"]:
    sys.exit(readme(check="--check" in arguments))
  if not arguments or arguments[0] not in spec.PROGRAMS:
    sys.exit("usage: nvcat_help.py nvcat | nvcat-dispatch [ARGUMENT...], or --readme [--check]")
  status = main(arguments[1:] or ["--help"], arguments[0])
  sys.exit(status if status is not None else 0)
