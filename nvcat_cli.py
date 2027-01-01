"""Isolated, one-shot Neovim screen-to-ANSI renderer for Markdown and the filetypes in filetypes.json.

The `nvcat` command imports command() from here: a module's bytecode is cached in __pycache__, a script's is
compiled on every start."""

import time

STARTED = time.monotonic_ns()  # Before the other imports, so --timings can report their cost.

import contextlib
import functools
import io
import json
import os
from pathlib import Path
import re
import select
import shlex
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import termios
import tty

try:
  import msgpack
except ImportError:
  sys.exit("nvcat: the Python package msgpack is missing; install python3-msgpack or run 'just deps'")
import resource

import config
import filetypes
import nvcat_help
import nvcat_spec
from nvcat_spec import DEFAULT_TIMEOUT, MAX_ROWS, version  # noqa: F401  (DEFAULT_TIMEOUT: nvcat_worker's)
from readonly import landlock_abi, restrict_writes

ROOT = Path(__file__).resolve().parent
# Neovim clamps 'lines', and so the UI grid, to 1000 rows; a taller nvim_ui_try_resize never produces the
# requested grid. Renderer.wait_ready() names the row limit if a Neovim with a lower cap times out on it.
TOO_TALL = f"complete output exceeds {MAX_ROWS} screen rows (--lines renders a viewport)"
# Complete output goes screen by screen: a small one first, to show something soon, then taller ones, which take less time.
FIRST_PAGE_ROWS, PAGE_ROWS = 50, 250
MIN_GRID_COLUMNS = 12  # Neovim's smallest 'columns': it never draws the grid that a narrower one asks for.
MIN_GRID_ROWS = 2  # Neovim's smallest 'lines': a one-row viewport renders on two and emits one.
MAX_BYTES = 10 * 1024 * 1024
BINARY_PROBE = 8192  # Bytes checked for a NUL, as git and grep do, to treat the input as binary.


class PreviewError(Exception):
  pass


class TooLarge(PreviewError):
  """A limit was reached (input size, binary input, rows, --budget, --timeout), or a plugin failed on the document; a fallback
  renderer can take over."""


class TimedOut(TooLarge):
  pass


class Unsupported(TooLarge):
  """--filetype auto or any: Neovim detected a filetype that nvcat has no table entry for (auto) or cannot highlight
  (any), so bat renders the file."""


class Incomplete(PreviewError):
  """Complete output failed after some of it was printed, too late for a fallback. Its exit status tells nvcat-dispatch."""
  STATUS = 3


class Cancelled(Exception):
  pass


def concise(error):
  """One readable message from a Neovim error: no stack trace, and only the innermost error of a chain such as
  "BufReadPost Autocommands for ...: Vim(append):Lua callback: ...: E5113: ...". nvcat's own assertions in
  profile.lua lose their location; errors elsewhere keep it."""
  if isinstance(error, (list, tuple)) and len(error) == 2 and isinstance(error[1], str):
    error = error[1]  # RPC errors are [type, message].
  text = str(error).split("stack traceback:")[0].strip()
  located = list(re.finditer(r"(?:\.\.\.|/)?[\w./-]*\.lua:\d+: ", text))
  if located:
    last = located[-1]
    text = text[last.end():] if "profile.lua:" in last.group() else text[last.start():]
  return re.sub(r"^Error executing lua: ", "", text.strip())


class Timings:
  """Phase durations for --timings. Phases are kept in the order first recorded; repeats add up.

  Names with ": " are sub-phases of the part before it. Neovim reports its own phases (profile.lua) the same way.
  """

  def __init__(self):
    self.phases = {}
    self.facts = {}

  def add(self, name, milliseconds):
    self.phases[name] = self.phases.get(name, 0.0) + milliseconds

  def since(self, name, start):
    """Add the time since start (time.monotonic_ns()) to name; return now."""
    now = time.monotonic_ns()
    self.add(name, (now - start) / 1e6)
    return now

  @contextlib.contextmanager
  def phase(self, name):
    start = time.monotonic_ns()
    try:
      yield
    finally:
      self.since(name, start)

  def ordered(self):
    """Phases in first-recorded order, each sub-phase directly after its parent."""
    names = list(self.phases)
    parents = [name for name in names if ": " not in name]
    order = []
    for parent in parents:
      order.append(parent)
      order += [name for name in names if name.startswith(parent + ": ")]
    order += [name for name in names if name not in order]
    return [name for name in order if name != RPC_PHASE] + [name for name in order if name == RPC_PHASE]

  def report(self):
    """The phases, facts, total, and peak resident memory, as a JSON-ready dict."""
    children = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
    return {
      **self.facts,
      "total_ms": round((time.monotonic_ns() - STARTED) / 1e6, 2),
      "peak_rss_kb": {"python": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss, "children": children},
      "phases": {name: round(self.phases[name], 2) for name in self.ordered()},
    }

  def table(self):
    report = self.report()
    facts = ", ".join(f"{key} {report[key]}" for key in
                      ["filetype", "engine", "highlight_index", "grid", "resizes", "ready_callbacks", "render_passes",
                       "redraw_bytes"]
                      if key in report)
    lines = [f"nvcat timings (ms){': ' + facts if facts else ''}"]
    for name, value in report["phases"].items():
      parent, _, child = name.partition(": ")
      label = f"  {child}" if child else parent
      lines.append(f"  {label:<40} {value:9.1f}")
    lines.append(f"  {'total (since the first import)':<40} {report['total_ms']:9.1f}")
    rss = report["peak_rss_kb"]
    lines.append(f"  peak RSS: python {rss['python'] / 1024:.0f} MiB, largest child (nvim or bat) "
                 f"{rss['children'] / 1024:.0f} MiB")
    lines.append(f"  {RPC_PHASE!r} is the Python share of the Neovim waits above, not extra time")
    if any("injected languages" in name for name in report["phases"]):
      lines.append("  'injected languages' is the share of parse and render or redraw that loads parsers and queries")
    return "\n".join(lines) + "\n"


RPC_PHASE = "rpc handling (python)"


NO_LANDLOCK = ("this kernel or container has no Landlock, which keeps a render from writing files; sandbox = \"optional\" renders "
               "without it")


def confine(temporary, settings, isolated=False):
  """restrict_writes(), or what the sandbox setting says where there is no Landlock."""
  try:
    restrict_writes(temporary, isolated)
  except OSError as error:
    if settings["sandbox"] != "optional":
      raise PreviewError(NO_LANDLOCK) from error
    print("nvcat: warning: no Landlock here: rendering without the write sandbox", file=sys.stderr)


def find_paths(settings=None):
  """Resolve the configured dependencies for profile.lua, or raise PreviewError naming what is missing."""
  try:
    settings = settings or config.load()[0]
  except config.ConfigError as error:
    raise PreviewError(str(error)) from error
  errors, _ = config.problems(settings)
  if errors:
    raise PreviewError("; ".join(errors) + " (see nvcat --check)")
  return dict(config.runtime_paths(settings), root=str(ROOT))


DISPATCH_INPUTS = ["filetypes.json", "filetypes.regex.json", "filetypes.py", "gen-dispatch"]


def dispatch_problem(root=ROOT):
  """Why root's nvcat-dispatch needs regenerating (just dispatch), or None. It is generated per machine from
  bat, so a checkout has none until just install, and an update leaves it older than its inputs."""
  script = root / "nvcat-dispatch"
  if not script.exists():
    return "nvcat-dispatch is not generated: run `just dispatch` (`just install` does too)"
  built = script.stat().st_mtime
  newer = [name for name in DISPATCH_INPUTS if (root / name).exists() and (root / name).stat().st_mtime > built]
  if newer:
    return f"nvcat-dispatch is older than {', '.join(newer)}: run `just dispatch`"
  return None


def check(installed=False):
  """Print the resolved configuration, versions, and problems; return 1 if a required piece is missing.

  installed: compile the queries of every installed parser, not only the filetype table's languages."""
  try:
    settings, sources = config.load()
  except config.ConfigError as error:
    print(f"config: {error}")
    return 1
  path = config.config_file()
  print(f"config file: {path}{'' if path.is_file() else ' (not found; using defaults)'}")
  for key, (_, description) in config.KEYS.items():
    value = settings[key]
    shown = ", ".join(map(str, value)) if isinstance(value, list) else value
    print(f"  {key:16} {shown if shown not in (None, '') else '-'}  [{sources[key]}]")
  def tool_version(command):
    try:
      result = subprocess.run(command, capture_output=True, text=True, timeout=10)
      return (result.stdout or result.stderr).splitlines()[0].strip()
    except (OSError, IndexError, subprocess.TimeoutExpired):
      return "not found"
  def git_version(path):
    return tool_version(["git", "-C", str(path), "describe", "--tags", "--always"]) if path else "not found"
  print("versions:")
  print(f"  nvcat        {version()}")
  print(f"  python           {sys.version.split()[0]}, msgpack {'.'.join(map(str, msgpack.version))}")
  print(f"  neovim           {tool_version([settings['nvim'], '--version']) if settings['nvim'] else 'not found'}")
  print(f"  render-markdown  {git_version(settings['render_markdown'])}")
  print(f"  mini.icons       {git_version(settings['icons'])}")
  print(f"  bat              {tool_version(['bat', '--version'])}")
  print(f"  less             {tool_version(['less', '--version'])}")
  try:
    print(f"  landlock         ABI {landlock_abi()}")
  except OSError as error:
    print(f"  landlock         unavailable: {error}")
    confined = False
  else:
    confined = True
  errors, warnings = config.problems(settings)
  if not confined:
    (warnings if settings["sandbox"] == "optional" else errors).append(NO_LANDLOCK)
  problem = dispatch_problem()
  if problem:
    warnings.append(problem)
  print("tree-sitter queries:")
  if errors:
    print("  not checked: required dependencies are missing")
  else:
    try:
      report = check_queries(settings, installed)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
      print(f"  not checked: {error}")
    else:
      scope = "installed parsers" if installed else "filetypes.json languages (--check --all: every parser)"
      print(f"  compiled         {len(report['ok'])} languages; checked {scope}")
      for key, label in [("no_parser", "no parser"), ("no_highlights", "no highlights query")]:
        if report[key]:
          print(f"  regex syntax     {', '.join(report[key])} ({label})")
      warnings += report["warnings"]
  for warning in warnings:
    print(f"warning: {warning}")
  for error in errors:
    print(f"error: {error}")
  print("ok" if not errors else "missing required dependencies")
  return 1 if errors else 0


def check_queries(settings, installed=False):
  """Compile each table language's highlights and injections queries in a headless Neovim; see profile.lua."""
  langs = ["markdown", "markdown_inline"]
  for entry in filetypes.load():
    lang = entry.get("lang", entry["filetype"])
    if lang not in langs:
      langs.append(lang)
  paths = dict(config.runtime_paths(settings), root=str(ROOT))
  with tempfile.TemporaryDirectory(prefix="nvcat-", dir="/tmp") as temporary:
    env = isolated_environment(temporary)
    env["NVCAT_SESSION"] = json.dumps({"paths": paths, "langs": langs, "installed": installed})
    command = nvim_command(settings["nvim"], "--headless", "-c",
                           "lua local s = vim.json.decode(vim.env.NVCAT_SESSION); nvcat.setup(nil, s.paths); "
                           "nvcat.check_queries(s.langs, s.installed)", "-c", "qa!")
    result = subprocess.run(command, cwd=temporary, env=env, capture_output=True, text=True,
                            timeout=300 if installed else 60)
  try:
    return json.loads(result.stdout)
  except ValueError:
    raise ValueError(concise(result.stderr.strip() or f"Neovim exited with status {result.returncode}")) from None


def isolated_environment(temporary):
  """Environment for a private Neovim: no editor config, state, or parent-Neovim variables leak in."""
  env = dict(os.environ)
  for name in ["NVIM", "NVIM_LISTEN_ADDRESS", "VIMINIT", "EXINIT", "GVIMINIT", "NVIM_APPNAME"]:
    env.pop(name, None)
  for name, subdir in [("XDG_CONFIG_HOME", "config"), ("XDG_DATA_HOME", "data"),
                       ("XDG_STATE_HOME", "state"), ("XDG_CACHE_HOME", "cache")]:
    env[name] = str(Path(temporary) / subdir)
  env.update(TMPDIR=temporary, NVIM_LOG_FILE=str(Path(temporary) / "nvim.log"))
  return env


def nvim_command(executable, *extra):
  return [executable, *extra, "--noplugin", "-n", "-i", "NONE", "-u", str(ROOT / "profile.lua")]


# Neovim's underline attributes and their SGR codes, in the order one is chosen when a highlight sets several.
UNDERLINES = {"underline": "4", "underdouble": "4:2", "undercurl": "4:3", "underdotted": "4:4",
              "underdashed": "4:5"}


# A link's URL comes from the document and goes to the terminal: with a control byte in it (C0, DEL or C1) it could
# end the OSC 8 sequence and send any other, so such a link is left out.
CONTROL_BYTES = re.compile(r"[\x00-\x1f\x7f-\x9f]")
# What bat's output may not carry: controls (bat's --strip-ansi leaves BEL and C1 alone), ESC except in SGR when colored.
UNSAFE_COLORED = re.compile(rb"\xc2[\x80-\x9f]|[\x00-\x08\x0b\x0c\x0e-\x1a\x1c-\x1f\x7f]|\x1b(?!\[[0-9;:]*m)")
UNSAFE_PLAIN = re.compile(rb"\xc2[\x80-\x9f]|\x1b\[[0-9;:]*m|[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")
# What reorders or hides text: U+200B, U+200E-F, U+202A-E, U+2060-4 and U+2066-F. Neovim shows them as <202e>; bat prints them. Not the
# joiners U+200C and U+200D, which emoji and some scripts need.
INVISIBLE = re.compile(rb"\xe2(?:\x80[\x8b\x8e\x8f\xaa-\xae]|\x81[\xa0-\xa4\xa6-\xaf])")
REPLACEMENT = "\ufffd".encode()
NOT_URI_BYTES = re.compile(rb"[^\x21-\x7e]")  # OSC 8 allows bytes 32-126; a space is not valid in a URI either.


URL_SCHEME = re.compile(r"([a-zA-Z][a-zA-Z0-9+.-]*):")


def link_target(url, schemes=None):
  """The URI to write in an OSC 8 hyperlink for a link's url, or None to leave the link out: without its
  Markdown <angle brackets>, the rest percent-encoded. schemes: the URL schemes allowed, None or "all" for any."""
  if not url or CONTROL_BYTES.search(url):
    return None
  if url.startswith("<") and url.endswith(">"):
    url = url[1:-1]
  if schemes is not None and "all" not in schemes:
    scheme = URL_SCHEME.match(url)
    if not scheme or scheme[1].lower() not in schemes:
      return None
  return NOT_URI_BYTES.sub(lambda byte: b"%%%02X" % byte[0][0], url.encode(errors="surrogateescape")).decode() or None


class SafeStderr:
  """sys.stderr with control characters shown as \\xNN or \\uNNNN: messages quote file names, link targets and Neovim's stderr."""
  UNSAFE = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f\u200b\u200e\u200f\u202a-\u202e\u2060-\u2064\u2066-\u206f]")

  def __init__(self, stream):
    self.stream = stream

  def write(self, text):
    return self.stream.write(self.UNSAFE.sub(lambda match: f"\\x{ord(match[0]):02x}" if match[0] < "\u0100" else f"\\u{ord(match[0]):04x}", text))

  def __getattr__(self, name):
    return getattr(self.stream, name)


class ClientGone(Exception):
  """The client of a worker's render has gone."""


def client_gone(connection):
  """True once the peer of a Unix socket has closed it. Clients send one line, so nothing else is readable."""
  import socket  # Only the worker gets here, and a preview's fixed startup is what nvcat tries to keep small.

  if not select.select([connection], [], [], 0)[0]:  # Ahead of recv, which waits out a timeout set on the socket.
    return False
  try:
    return connection.recv(1, socket.MSG_PEEK | socket.MSG_DONTWAIT) == b""
  except OSError:
    return True


BLANK = (" ", 0)  # A grid cell: its text and highlight.

# Emoji of several code points: a variation selector, a joiner, a skin tone. Neovim and terminals disagree on their width.
JOINED = re.compile("[\ufe0f\u200d\U0001f3fb-\U0001f3ff]")


def placed(text, width, room):
  """text, which the terminal may draw narrower or wider than its width columns, with the cursor put back to where it began
  and moved on by width. Its cells are blanked first, in its colors. room: the columns from it to the end of the row; where
  it may not fit, wrapping is off meanwhile, as that would move the row."""
  drawn = f"\x1b7{' ' * width}\x1b8{text}\x1b8\x1b[{width}C"
  return drawn if 2 * len(text) <= room else f"\x1b[?7l{drawn}\x1b[?7h"


CUBE = (0, 95, 135, 175, 215, 255)
# xterm's palette: the 16 colors, which many terminals change; the 6x6x6 cube; the grays.
PALETTE = [(0, 0, 0), (205, 0, 0), (0, 205, 0), (205, 205, 0), (0, 0, 238), (205, 0, 205), (0, 205, 205), (229, 229, 229),
           (127, 127, 127), (255, 0, 0), (0, 255, 0), (255, 255, 0), (92, 92, 255), (255, 0, 255), (0, 255, 255), (255, 255, 255),
           *((r, g, b) for r in CUBE for g in CUBE for b in CUBE), *((gray, gray, gray) for gray in range(8, 239, 10))]


@functools.lru_cache(maxsize=None)
def nearest_color(color, depth):
  """The number of the palette's color closest to a 24-bit one; of 256, never one of the first 16."""
  red, green, blue = color >> 16 & 255, color >> 8 & 255, color & 255
  return min(range(16) if depth == "16" else range(16, 256),
             key=lambda number: 2 * (PALETTE[number][0] - red) ** 2 + 4 * (PALETTE[number][1] - green) ** 2
             + 3 * (PALETTE[number][2] - blue) ** 2)


def color_code(color, depth, code):
  """The SGR parameters for a color. code: 38 for the foreground, 48 for the background."""
  if depth == "24bit":
    return f"{code};2;{color >> 16 & 255};{color >> 8 & 255};{color & 255}"
  number = nearest_color(color, depth)
  if depth == "256":
    return f"{code};5;{number}"
  return str(code - 8 + number if number < 8 else code + 52 + number - 8)


class Renderer:
  def __init__(self, executable, paths, temporary, width, height, timeout, timings=None, syntax="auto",
               hyperlinks=True, color=True):
    if width < MIN_GRID_COLUMNS:
      raise TooLarge(f"Neovim cannot draw {width} columns, only {MIN_GRID_COLUMNS} or more")
    self.timings = timings or Timings()
    self.syntax = syntax
    self.color = color
    self.depth = paths.get("color_depth", "24bit")
    self.display = {}  # What to show besides the document: number, highlight (a line), center (that line in the viewport).
    self.terminal = False  # Whether the output goes to a terminal as it is, so that it may move the cursor (placed()).
    # OSC 8 links for cells whose highlight carries a url (Markdown links): false, or the schemes allowed.
    self.hyperlinks = hyperlinks
    self.process = None
    self.errors = []
    self.stderr = tempfile.TemporaryFile(dir=temporary)
    self.grid = []
    self.highlights = {0: {}}
    self.links = {}  # By the underline color that marks them: links in text that Neovim gives no target.
    self.defaults = [-1, -1, -1]
    self.ready = []
    self.responses = {}
    self.serial = 0
    self.token = 0
    self.timeout = timeout
    self.budget_deadline = None  # Overall deadline for complete output, see complete()
    self.info = None  # Neovim's facts about the last complete document.
    self.watch = None  # A worker's client connection: its closing cancels the render.
    self.flushes = 0
    # A link's URL is the document's bytes, which need not be UTF-8; link_target() percent-encodes such a byte.
    self.unpacker = msgpack.Unpacker(raw=False, strict_map_key=False, unicode_errors="surrogateescape")
    env = isolated_environment(temporary)
    env.update(TERM="xterm-256color", COLORTERM="truecolor")
    try:
      self.spawned = time.monotonic_ns()
      self.process = subprocess.Popen(
        nvim_command(executable, "--embed"),
        cwd=temporary, env=env, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=self.stderr, start_new_session=True,
      )
      register_child(self.process.pid)
      # --embed answers RPC at once but sources startup files only after nvim_ui_attach, so Neovim's startup
      # finishes inside the setup request; record() splits this phase with Neovim's own marks.
      channel = self.request("nvim_get_api_info")[0]
      self.request("nvim_ui_attach", width, max(height, MIN_GRID_ROWS),
                   {"rgb": True, "ext_linegrid": True, "ext_messages": True})
      self.request("nvim_exec_lua", "nvcat.setup(...)", [channel, paths])
      self.timings.since("startup", self.spawned)
    except BaseException:
      self.close()
      raise

  def request(self, method, *arguments):
    self.serial += 1
    serial = self.serial
    try:
      self.process.stdin.write(msgpack.packb([0, serial, method, list(arguments)], use_bin_type=True))
      self.process.stdin.flush()
    except BrokenPipeError:
      raise self.exited() from None
    deadline = time.monotonic() + self.timeout
    while serial not in self.responses:
      self.pump(deadline)
    error, result = self.responses.pop(serial)
    if error:
      raise PreviewError(concise(error))
    return result

  def exited(self):
    """The error for a Neovim that has gone, with what it wrote to stderr."""
    self.stderr.seek(0)
    diagnostic = self.stderr.read().decode(errors="replace")[-2000:]
    return PreviewError("Neovim exited before completing the preview. " + diagnostic)

  def pump(self, deadline):
    budgeted = self.budget_deadline is not None and self.budget_deadline < deadline
    remaining = (self.budget_deadline if budgeted else deadline) - time.monotonic()
    readers = [self.process.stdout] + ([self.watch] if self.watch else [])
    readable = select.select(readers, [], [], max(remaining, 0))[0]
    if self.watch in readable:
      if client_gone(self.watch):
        raise ClientGone()
      self.watch = None  # Bytes a client should not send: readable for good, so stop looking rather than spin.
      if remaining > 0 and self.process.stdout not in readable:
        return
    if remaining <= 0 or self.process.stdout not in readable:
      detail = ("; Neovim reported: " + "; ".join(self.errors)) if self.errors else ""
      if budgeted:
        raise TooLarge("complete output took longer than the budget (--budget)" + detail)
      raise TimedOut(f"Neovim did not answer within the {self.timeout} s timeout (--timeout)" + detail)
    received = time.monotonic_ns()
    data = os.read(self.process.stdout.fileno(), 65536)
    self.timings.facts["redraw_bytes"] = self.timings.facts.get("redraw_bytes", 0) + len(data)
    if not data:
      raise self.exited()
    self.unpacker.feed(data)
    for message in self.unpacker:
      if message[0] == 1:
        self.responses[message[1]] = message[2:]
      elif message[0] == 2:
        name, arguments = message[1:]
        if name == "nvcat_ready":
          self.ready.append(arguments[0])
        elif name == "nvcat_link":
          marker, url, special = arguments
          self.links[marker] = {"url": url, "special": special}
        elif name == "nvim_error_event":
          self.errors.append(concise(arguments))
        elif name == "redraw":
          for event in arguments:
            for args in event[1:]:
              self.event(event[0], args)
    self.timings.since(RPC_PHASE, received)

  def event(self, name, args):
    if name == "grid_resize" and args[0] == 1:
      self.grid = [[BLANK] * args[1] for _ in range(args[2])]
    elif name == "grid_clear" and args[0] == 1:
      self.grid = [[BLANK] * len(row) for row in self.grid]
    elif name == "grid_line" and args[0] == 1:
      _, row, column, cells, *_ = args
      highlight = 0
      line = self.grid[row]
      for cell in cells:
        if len(cell) > 1:
          highlight = cell[1]
        if len(cell) > 2:
          line[column:column + cell[2]] = [(cell[0], highlight)] * cell[2]
          column += cell[2]
        else:
          line[column] = (cell[0], highlight)
          column += 1
    elif name == "grid_scroll" and args[0] == 1:
      _, top, bottom, left, right, rows, columns = args
      previous = [row[:] for row in self.grid]
      for row in range(top, bottom):
        for column in range(left, right):
          source_row, source_column = row + rows, column + columns
          self.grid[row][column] = (
            previous[source_row][source_column]
            if top <= source_row < bottom and left <= source_column < right else BLANK
          )
    elif name == "hl_attr_define":
      # In place of the color that link_drawn_rows() in profile.lua marks a link with: its target, and the color of its underline.
      self.highlights[args[0]] = {**args[1], **self.links.get(args[1].get("special"), {})}
    elif name == "default_colors_set":
      self.defaults = args[:3]
    elif name == "flush":
      self.flushes += 1
    elif name == "msg_show" and args[0] in {"emsg", "echoerr", "lua_error"}:
      self.errors.append(concise("".join(part[1] for part in args[1])))

  def wait_ready(self, token, width, height, limit):
    """Neovim's facts once it has drawn the frame. limit: the most rows its document heights need to count."""
    deadline = time.monotonic() + self.timeout
    try:
      while not any(item["token"] == token and item["width"] == width and item["height"] == height
                    for item in self.ready):
        self.check_errors()  # When render-markdown fails, it never signals the frame.
        self.pump(deadline)
    except TimedOut as error:
      # A Neovim that clamps its grid below MAX_ROWS never draws the requested height; name the row limit.
      shorter = [item["height"] for item in self.ready if item["token"] == token and item["height"] < height]
      if shorter:
        raise TooLarge(f"complete output needs {height} screen rows, over the {max(shorter)} Neovim allows "
                       "(--lines renders a viewport)") from error
      raise
    # notify_ready redrew just before signalling, and grid events precede the notification on the channel.
    with self.timings.phase("frames: info"):
      info = self.request("nvim_exec_lua", "return nvcat.info(...)", [limit])
    self.check_errors()
    return info

  def check_errors(self):
    """Raise what went wrong in Neovim. Plugins may leave v:errmsg set after a caught API error; unhandled RPC and UI errors
    are authoritative."""
    if self.errors:
      raise TooLarge("Neovim reported: " + "; ".join(dict.fromkeys(self.errors)))

  def open(self, path, start_line, filetype, rows_only):
    """Load a document. rows_only: what follows shows the rows from start_line, so the rest need not be parsed."""
    self.token += 1
    with self.timings.phase("open"):
      opened = self.request("nvim_exec_lua", "return nvcat.open(...)",
                            [str(path), start_line, self.token, filetype, self.syntax, rows_only, self.display])
    if isinstance(opened, dict) and "unsupported" in opened:
      raise Unsupported(f"Neovim detected {opened['unsupported'] or 'no filetype'}, which nvcat does not "
                        f"render with --filetype {filetype['name']}")

  def resize(self, width, height):
    """Draw again on a grid of another size, from the same line."""
    self.token += 1
    self.request("nvim_exec_lua", "nvcat.token = ...", [self.token])
    self.request("nvim_ui_try_resize", width, height)
    self.request("nvim_exec_lua", "nvcat.resized(...)", [self.token])
    return self.wait_ready(self.token, width, height, MAX_ROWS + 1)

  def warn(self, info):
    for warning in info.get("warnings") or []:
      print(f"nvcat: warning: {warning}", file=sys.stderr)

  def render(self, path, width, height, start_line=1, all_rows=False, filetype=None, budget=None):
    """The output of a viewport, or with all_rows of the complete document, and Neovim's facts about it."""
    if all_rows:
      return b"".join(self.complete(path, width, height, filetype, budget)), self.info
    self.budget_deadline = None
    self.open(path, start_line, filetype, True)
    grid = max(height, MIN_GRID_ROWS)
    with self.timings.phase("frames: first"):
      # A viewport only asks whether the document ends on this screen, so one row past it is enough.
      info = self.wait_ready(self.token, width, grid, grid + 1)
      resizes = 0
      if info["missing_above"]:  # A table's header can take more rows than a small viewport has.
        grid += info["missing_above"] + 1
        info, resizes = self.resize(width, grid), 1
    self.record(info, width, grid, resizes)
    self.warn(info)
    with self.timings.phase("ansi encode"):
      output = self.ansi(min(height, info["remaining_height"]))
    return output, info

  def complete(self, path, width, height, filetype=None, budget=None, streamed=False):
    """The complete document's output, in parts as they are ready: Markdown in one, on a grid grown to fit it, and
    anything else screen by screen. height is that of the grid. budget: seconds for all of it, or when the parts are
    shown as they come (streamed) for the first."""
    self.budget_deadline = time.monotonic() + budget if budget else None
    self.open(path, 1, filetype, pages(filetype))
    height = max(height, MIN_GRID_ROWS)
    with self.timings.phase("frames: first"):
      # How tall the document is matters only up to the limit.
      info = self.wait_ready(self.token, width, height, MAX_ROWS + 1)
    if info["engine"] == "render-markdown":
      yield from self.whole(info, width, height)
    else:
      yield from self.pages(info, width, height, streamed)

  def whole(self, info, width, height):
    resized = time.monotonic_ns()
    resizes = 0
    for _ in range(8):
      if info["total_height"] <= height and info["bottom_line"] == info["buffer_lines"]:
        break
      if info["total_height"] > MAX_ROWS or height == MAX_ROWS:
        raise TooLarge(TOO_TALL)
      height = min(MAX_ROWS, max(height * 2, info["total_height"] + 4))
      resizes += 1
      info = self.resize(width, height)
    else:
      raise PreviewError("Document layout did not settle after resizing")
    if resizes:
      self.timings.since("frames: resizes", resized)
    self.record(info, width, height, resizes)
    self.warn(info)
    with self.timings.phase("ansi encode"):
      output = self.ansi(min(height, info["remaining_height"]))
    self.info = info
    yield output

  def pages(self, info, width, height, streamed):
    if line := self.request("nvim_exec_lua", "return nvcat.line_over(...)", [MAX_ROWS]):
      raise TooLarge(f"line {line} takes more than {MAX_ROWS} screen rows")
    self.warn(info)
    links = {}
    count = resizes = 0
    while True:
      page = self.request("nvim_exec_lua", "return nvcat.page()", [])
      if page["above"] + page["rows"] > height:  # One line, taller than the screen.
        if height == MAX_ROWS:
          raise PreviewError(f"line {page['first']} does not fit a screen of {MAX_ROWS} rows")
        height = min(MAX_ROWS, max(height + 1, page["rows"]))
        resizes += 1
        self.request("nvim_ui_try_resize", width, height)
        info = self.turn(page["first"], width, height)
        continue
      with self.timings.phase("ansi encode"):
        output = self.ansi(page["rows"], links, page["above"])
      count += 1
      self.info = info
      if not page.get("next"):
        break
      yield output
      if streamed:
        self.budget_deadline = None
      with self.timings.phase("frames: pages"):
        if height < PAGE_ROWS:
          height = PAGE_ROWS
          self.request("nvim_ui_try_resize", width, height)
        info = self.turn(page["next"], width, height)
    self.timings.facts["pages"] = count
    self.record(info, width, height, resizes)
    yield output

  def turn(self, line, width, height):
    """Scroll to the page that starts with the line, and wait for the screen."""
    self.token += 1
    self.request("nvim_exec_lua", "nvcat.turn_page(...)", [self.token, line])
    return self.wait_ready(self.token, width, height, height + 1)

  def record(self, info, width, height, resizes):
    """Copy Neovim's own phase timings and the render facts into self.timings."""
    facts = self.timings.facts
    facts.update(filetype=info["filetype"], engine=info["engine"], highlight_index=info.get("highlight_index"),
                 grid=f"{width}x{height}",
                 resizes=facts.get("resizes", 0) + resizes, ready_callbacks=info.get("callbacks"),
                 parse_waits=info.get("parse_waits") or 0,
                 render_passes=info.get("render_passes"))
    phases = self.timings.phases
    phases["frames"] = phases.get("frames: first", 0) + phases.get("frames: resizes", 0)
    marks = info.get("marks") or {}
    if "startup" in phases and {"profile", "setup"} <= marks.keys():
      # Both clocks are CLOCK_MONOTONIC on Linux, so Neovim's marks place on nvcat's timeline.
      phases["startup: neovim before profile.lua"] = (marks["profile"] - self.spawned) / 1e6
      phases["startup: neovim profile.lua to setup"] = (marks["setup"] - marks["profile"]) / 1e6
    # Neovim's figures are totals for its process, so they replace rather than add. render and redraw run once
    # per frame.
    for name, value in info.get("timings") or []:
      if name.startswith("setup: "):
        name = "startup: " + name
      elif ": " not in name:
        name = f"frames: neovim {name} (all frames)"
      phases[name] = value

  def plain(self, rows, skip=0):
    """The text of the rows, as laid out, without any escape sequence."""
    return "".join("".join(text for text, _ in row).rstrip(" ") + "\n" for row in self.grid[skip:skip + rows]).encode("utf-8")

  def ansi(self, rows, ids=None, skip=0):
    if not self.color:
      return self.plain(rows, skip)
    output = []
    sequences = {}
    targets = {}
    # One id per URI: terminals treat the cells of a link wrapped over rows as one link only with an id. A caller that
    # encodes one document in parts passes the ids of the parts before.
    ids = {} if ids is None else ids
    visible = {}  # Highlights: whether a blank cell shows them.
    for row in self.grid[skip:skip + rows]:
      end = len(row)
      while end:
        text, highlight = row[end - 1]
        if text != " ":
          break
        if highlight not in visible:
          attrs = self.highlights.get(highlight, {})
          visible[highlight] = "background" in attrs or any(attrs.get(key) for key in ["reverse", "strikethrough", *UNDERLINES])
        if visible[highlight]:
          break
        end -= 1
      current = link = None
      moved = False
      for column, (text, highlight) in enumerate(row[:end]):
        if not text:
          continue  # Continuation cell of a wide glyph; the glyph itself occupies both columns.
        if highlight != current:
          if highlight not in sequences:
            attrs = self.highlights.get(highlight, {})
            sequences[highlight] = self.sgr(attrs)
            schemes = self.hyperlinks if isinstance(self.hyperlinks, list) else None
            targets[highlight] = link_target(attrs.get("url"), schemes) if self.hyperlinks else None
          url = targets[highlight]
          if url != link:
            output.append(f"\x1b]8;id={ids.setdefault(url, len(ids) + 1)};{url}\x1b\\" if url else "\x1b]8;;\x1b\\")
            link = url
          output.append(sequences[highlight])
          current = highlight
        if self.terminal and len(text) > 1 and JOINED.search(text):
          width = 2 if column + 1 < len(row) and not row[column + 1][0] else 1
          text = placed(text, width, len(row) - column)
          moved = True
        output.append(text)
      if link:
        output.append("\x1b]8;;\x1b\\")
      # What a joined emoji drew past its columns, where no text covers it. A full row has none, and would lose its last cell.
      output.append("\x1b[0m\x1b[K\n" if moved and end < len(row) else "\x1b[0m\n")
    return "".join(output).encode("utf-8")

  def sgr(self, attrs):
    """The SGR sequence for one of Neovim's highlight definitions: a full reset, then every attribute.

    Underline styles and the underline color use colon subparameters (4:3, 58:2::R:G:B), which terminals
    without them read as a plain underline or ignore, rather than misreading the color as other attributes."""
    codes = ["0"]
    codes += [str(value) for name, value in [("bold", 1), ("italic", 3), ("reverse", 7),
                                           ("strikethrough", 9)] if attrs.get(name)]
    style = next((code for name, code in UNDERLINES.items() if attrs.get(name)), None)
    if style:
      codes.append(style)
      special = attrs.get("special", -1)
      if special >= 0:
        codes.append(f"58:2::{special >> 16 & 255}:{special >> 8 & 255}:{special & 255}" if self.depth == "24bit"
                     else f"58:5:{nearest_color(special, self.depth)}")
    foreground = attrs.get("foreground", self.defaults[0])
    if foreground >= 0:
      codes.append(color_code(foreground, self.depth, 38))
    else:
      codes.append("39")
    background = attrs.get("background")
    if background is None or background < 0:
      codes.append("49")
    else:
      codes.append(color_code(background, self.depth, 48))
    return "\x1b[" + ";".join(codes) + "m"

  def close(self):
    with self.timings.phase("close"):
      self._close()

  def _close(self):
    if self.process and self.process.poll() is None:
      # It has nothing to save, and qa! takes 3 to 15 ms, or longer when it is busy.
      with contextlib.suppress(ProcessLookupError):
        os.killpg(self.process.pid, signal.SIGKILL)
      self.process.wait()
    if self.process:
      try:
        self.process.stdin.close()
      except BrokenPipeError:  # Buffered bytes a Neovim that has gone did not read; must not hide the real error.
        pass
      self.process.stdout.close()
    self.stderr.close()


def input_path(argument):
  """The regular file argument names, symbolic links resolved, or PreviewError saying why it cannot be read."""
  try:
    path = argument.expanduser()
  except RuntimeError:  # ~name of no user here.
    path = argument
  try:
    resolved = path.resolve(strict=True)
    if not resolved.is_file():
      raise PreviewError(f"{argument}: not a regular file")
    with open(resolved, "rb"):
      pass
  except FileNotFoundError:
    if path.is_symlink():
      raise PreviewError(f"{argument}: broken symbolic link to {os.readlink(path)}") from None
    raise PreviewError(f"{argument}: no such file") from None
  except RuntimeError:  # Symbolic link loops before Python 3.13, which raises OSError (ELOOP) with this text instead.
    raise PreviewError(f"{argument}: too many levels of symbolic links") from None
  except OSError as error:
    raise PreviewError(f"{argument}: {(error.strerror or str(error)).lower()}") from None
  return resolved


def is_pipe(argument):
  """Whether the file argument is a pipe the shell opened, as <(command) is. A named pipe is not read: it can block."""
  try:
    return str(argument).startswith(("/dev/fd/", "/proc/self/fd/")) and stat.S_ISFIFO(os.stat(argument).st_mode)
  except OSError:
    return False


def resolve_filetype(name, path):
  """Return {"filetype", "lang"} for Neovim, or None to let Neovim detect the filetype, or for --filetype auto
  {"accept": filetypes, "name"}: Neovim detects, and any other result goes to bat. --filetype any accepts every
  filetype nvcat's Neovim can highlight, less filetypes.BAT_BETTER, after the same modeline and name matches as with no --filetype.

  A symbolic link is matched by its own name first, then by its target's."""
  if name == filetypes.AUTO:
    return {"accept": sorted(filetypes.accepted()), "name": name}
  if name == filetypes.ANY:
    return resolve_filetype(None, path) or {"accept": sorted(filetypes.highlighted() - filetypes.BAT_BETTER), "name": name}
  if name:
    entry = filetypes.find(name) or {"filetype": name}
  elif path is None:
    entry = {"filetype": "markdown"}
  else:
    entry = filetypes.detect(path)
    if entry is None and Path(path).is_symlink():
      entry = filetypes.detect(Path(path).resolve())
    if entry is None or entry["filetype"] == filetypes.AUTO:
      return None
  return {"filetype": entry["filetype"], "lang": entry.get("lang", entry["filetype"])}


def readable_notebook(filetype, path, target, raw=False):
  """The (filetype, path) to render for a file: of a Jupyter notebook, its Markdown, written to target; of one that cannot be read,
  or with raw, its JSON; of anything else, as given."""
  if not filetype or filetype.get("filetype") != "ipynb":
    return filetype, path
  if not raw:
    import notebook  # Only for these.
    text = notebook.markdown(path)
    if text is not None:
      target.write_text(text, encoding="utf-8", errors="replace")
      return {"filetype": "markdown", "lang": "markdown"}, target
  return {"filetype": "json", "lang": "json"}, path


def bat_knows(language):
  """Whether bat has a language. It has to color some text: else bat 0.26 accepts any name."""
  return not subprocess.run(["bat", f"--language={language}", "--color=always", "--paging=never"], input=b"x\n", capture_output=True).returncode


def fallback_bat(path, width, filetype, start_line=1, height=None, color=True, named=False, rest=None, depth="24bit",
                 number=False, highlight=None):
  """Yield bat's rendering of path in whole lines, as it comes, without the file's own escape sequences; with height, only the
  viewport of that many rows from start_line. named: the filetype does not come from the path, so bat has to be told it, if
  it knows it. rest: a descriptor with what follows path's content, for input too long to copy to a file first."""
  command = ["bat", f"--color={'always' if color else 'never'}", "--paging=never", "--style=plain",
             f"--terminal-width={width}"]
  if filetypes.bat_strips_ansi():
    # bat copies the file through unfiltered with no color and no decorations; --style=plain still shows none.
    command += ["--strip-ansi=always", "--decorations=always"]
  if highlight:
    command.append(f"--highlight-line={highlight}")
  environment = dict(os.environ)
  if depth != "24bit":
    environment.pop("COLORTERM", None)  # bat then keeps to 256 colors.
  if depth == "16":
    command.append("--theme=ansi")
  if filetype == "markdown":
    command.append("--language=markdown")
  elif named and filetype and bat_knows(filetype):
    command.append(f"--language={filetype}")
  if height:
    command.append(f"--line-range={start_line}:{start_line + height - 1}")
  command += ["--", str(path) if rest is None else "-"]
  bat = subprocess.Popen(command, env=environment, stdin=None if rest is None else subprocess.PIPE, stdout=subprocess.PIPE)
  if rest is not None:
    in_background(feed, os.dup(bat.stdin.fileno()), path, rest)
    bat.stdin.close()
  try:
    yield from filtered(lines_from(bat.stdout.fileno()), height, start_line if height else 1, color=color, number=number, cut=False)
    if height is None and bat.wait():
      raise subprocess.CalledProcessError(bat.returncode, command)
  finally:
    bat.kill()  # Where the reader has gone, or has its rows.
    bat.wait()
    bat.stdout.close()


def lines_from(descriptor):
  """Yield what comes from a descriptor in chunks of whole lines: no escape sequence or character has a newline in it, so none is split.
  Not through a buffered file, whose lock a thread can hold when Python exits (page())."""
  pending = []
  while chunk := os.read(descriptor, 1 << 16):
    end = chunk.rfind(b"\n") + 1
    if end:
      yield b"".join([*pending, chunk[:end]])
      pending = []
    pending.append(chunk[end:])
  yield b"".join(pending)


def filtered(chunks, height, line, color=True, number=False, cut=True):
  """Yield chunks of whole lines without what they may not carry: of the text's lines from number line on, height, or all when that is
  None. number: number them. cut: whether the chunks start with the text's first line."""
  unsafe, rows = UNSAFE_COLORED if color else UNSAFE_PLAIN, 0
  skipped = line - 1 if cut and height else 0
  for text in chunks:
    text = INVISIBLE.sub(REPLACEMENT, unsafe.sub(b"", text))
    if height or number:
      lines = text.splitlines(keepends=True)
      dropped = min(skipped, len(lines))
      skipped -= dropped
      lines = lines[dropped:][:height - rows if height else None]
      rows += len(lines)
      if number:  # Not by bat, whose own config can keep its numbers off. Each row is a line, as nothing wraps.
        lines = [b"%3d %s" % item for item in enumerate(lines, line)]
        line += len(lines)
      text = b"".join(lines)
    if text:
      yield text
    if height and rows >= height:
      return


def ansi_text(path, rest=None):
  """Yield input that has ANSI colors in whole lines, its SGR kept and every other sequence dropped, which bat could only strip.
  rest: as in fallback_bat()."""
  import ansi
  read_end, write_end = os.pipe()
  in_background(feed, write_end, path, os.open(os.devnull, os.O_RDONLY) if rest is None else rest)
  try:
    for chunk in lines_from(read_end):
      yield ansi.TOKEN.sub(lambda token: token[0] if token["sgr"] is not None else b"", chunk)
  finally:
    os.close(read_end)


def in_background(function, *arguments):
  """Run a function in a thread that nvcat does not wait for. It must not use a buffered file, whose lock Python needs to exit."""
  import threading  # Only here: every start would pay for it.
  threading.Thread(target=function, args=arguments, daemon=True).start()


def feed(pipe, path, rest):
  """Write path's content and then all that rest gives to the descriptor pipe, and close it."""
  with contextlib.suppress(OSError):  # The reader has gone.
    for source in (os.open(path, os.O_RDONLY), rest):
      while chunk := os.read(source, 1 << 16):
        write_all(pipe, chunk)
  os.close(pipe)


def write_all(descriptor, data):
  while data:
    data = data[os.write(descriptor, data):]


def wants_pager(mode, complete):
  """Whether complete output should go to a pager, before its height is known."""
  if mode != "auto":
    return mode == "always"
  if not complete or not sys.stdout.isatty():
    return False
  # fzf previews and Neovim terminal buffers (Telescope's previewer) give a TTY but want plain output.
  return not any(os.environ.get(name) for name in ["FZF_PREVIEW_COLUMNS", "FZF_PREVIEW_LINES", "NVIM"])


def should_page(mode, complete, output):
  """Whether to page output, an OutputStream."""
  if not wants_pager(mode, complete):
    return False
  # As many rows as the terminal has do not fit: the prompt after them takes one.
  return mode == "always" or output.has_lines(shutil.get_terminal_size().lines)


class OutputStream:
  """Output as chunks of whole lines, some still to come, that can be looked into before it is written."""

  def __init__(self, chunks):
    self.ready, self.later = [], iter(chunks)

  def has_lines(self, count):
    """Whether there are at least count lines, reading no further than that."""
    found = sum(chunk.count(b"\n") for chunk in self.ready)
    while found < count and (chunk := next(self.later, None)) is not None:
      self.ready.append(chunk)
      found += chunk.count(b"\n")
    return found >= count

  def __iter__(self):
    while self.ready:
      yield self.ready.pop(0)
    yield from self.later


HYPERLINKS = COLORS = [word for word, _ in nvcat_spec.WHEN]


def use_color(mode):
  """Whether to emit color. An explicit setting wins; unset, NO_COLOR turns it off, and otherwise it is on, piped too,
  because previewers read a pipe. auto: on a terminal, in fzf previews and in Neovim terminal buffers."""
  if mode is None:
    return not os.environ.get("NO_COLOR")
  if mode not in COLORS:
    raise PreviewError(f"color must be one of {', '.join(COLORS)}, not {mode!r}")
  if mode != "auto":
    return mode == "always"
  return sys.stdout.isatty() or any(os.environ.get(name) for name in
                                    ["FZF_PREVIEW_COLUMNS", "FZF_PREVIEW_LINES", "NVIM"])


def hyperlinks(mode, pager, paging, complete=True):
  """Whether to emit OSC 8 hyperlinks. auto: yes, unless the output may go to a pager command other than less
  (less passes them on with -R; another pager may print them as text). The output's height is not known yet, so
  a short document that ends up printed is treated like one that is paged."""
  mode = mode or "auto"
  if mode not in HYPERLINKS:
    raise PreviewError(f"hyperlinks must be one of {', '.join(HYPERLINKS)}, not {mode!r}")
  if mode != "auto":
    return mode == "always"
  return pager == "nvim" or os.path.basename(pager[0]) == "less" or not wants_pager(paging, complete)


def command_line(value):
  """A command line of the settings as its words, with ~ and variables expanded in the command's."""
  words = shlex.split(value)
  return [config.expand_command(word) for word in words[:1]] + words[1:]


def resolve_pager(value):
  """"nvim" for the built-in pager, otherwise the external pager's argument list."""
  value = (value or "").strip() or "nvim"
  if value == "nvim":
    return "nvim"
  try:
    return ["less", "-R"] if value == "less" else command_line(value)
  except ValueError as error:
    raise PreviewError(f"pager {value!r}: {str(error).lower()}") from None


# less shows Private Use Area code points (Nerd Font icons such as render-markdown's heading icons) as
# <U+F0CA3>. Neovim laid them out as one cell each, so declare them printable and single-width.
LESS_PRIVATE_USE = "e000-f8ff:p,f0000-ffffd:p,100000-10fffd:p"


CLEANUP_PIPE = None  # Write end of run_directory()'s pipe to its cleanup child, while one is running.
CLEANUP_GRACE = 2.0  # Seconds the cleanup child gives this run's Neovims to exit before killing them.


def register_child(pid):
  """Tell the cleanup child about a Neovim, so it does not outlive this process (see run_directory)."""
  if CLEANUP_PIPE is not None:
    os.write(CLEANUP_PIPE, f"{pid}\n".encode())


def running_in(directory):
  """Descriptors of this user's processes whose working directory is directory."""
  found = []
  for name in os.listdir("/proc") if directory else []:
    if name.isdigit():
      with contextlib.suppress(OSError):  # Another user's, or gone.
        if os.readlink(f"/proc/{name}/cwd") == directory:
          pidfd = os.pidfd_open(int(name))
          found.append(pidfd)
          if os.readlink(f"/proc/{name}/cwd") != directory:  # The PID was reused in between.
            found.remove(pidfd)
  return found


def cleanup_child(pipe):
  """Body of run_directory()'s child: wait for the parent to exit (end-of-file on the pipe, whose first line is the
  directory and the others PIDs), give the registered Neovims CLEANUP_GRACE seconds to exit and kill those still
  running, then remove the directory. Neovim may stay running when its run directory is removed under it (0.12), so the order matters.
  A Neovim that was not registered counts too, by its working directory: one just started, or the server that the pager's
  Neovim starts. It would write its log, and so make the directory again."""
  directory, pidfds, pending = None, [], b""
  while chunk := os.read(pipe, 4096):
    pending += chunk
    *complete, pending = pending.split(b"\n")
    for line in complete:
      if directory is None:
        directory = os.fsdecode(line)
        continue
      try:
        pidfds.append(os.pidfd_open(int(line)))  # Taken while the process exists, so its PID cannot be reused.
      except (OSError, ValueError):
        pass  # Already gone.
  deadline = time.monotonic() + CLEANUP_GRACE
  pidfds += running_in(directory)
  for pidfd in pidfds:
    if not select.select([pidfd], [], [], max(0, deadline - time.monotonic()))[0]:
      try:
        signal.pidfd_send_signal(pidfd, signal.SIGKILL)
        select.select([pidfd], [], [], 1)
      except OSError:
        pass
  for pidfd in running_in(directory):  # Started since by one of those.
    with contextlib.suppress(OSError):
      signal.pidfd_send_signal(pidfd, signal.SIGKILL)
      select.select([pidfd], [], [], 1)
  deadline = time.monotonic() + CLEANUP_GRACE
  while directory:
    shutil.rmtree(directory, ignore_errors=True)
    if not os.path.exists(directory) or time.monotonic() > deadline:
      break
    time.sleep(0.05)


@contextlib.contextmanager
def run_directory():
  """The per-run directory under /tmp. restrict_writes() confines writes to it, and then this process may not
  remove it (that is a write to /tmp), so a child forked before the sandbox removes it once this process has
  exited: its pipe reaches end-of-file on any exit, including SIGKILL. Neovims passed to register_child() are
  stopped first."""
  global CLEANUP_PIPE
  read_end, write_end = os.pipe()  # Not inherited by Neovim, bat or pagers (O_CLOEXEC).
  if os.fork() == 0:
    try:
      os.setsid()  # Out of the terminal's process group: Ctrl-C and a closing terminal must not stop cleanup.
      for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGQUIT):
        signal.signal(number, signal.SIG_IGN)
      null = os.open(os.devnull, os.O_RDWR)
      for descriptor in (0, 1, 2):
        os.dup2(null, descriptor)  # Release stdout, so fzf and pipes see end-of-file when nvcat exits.
      os.closerange(3, read_end)
      os.closerange(read_end + 1, 1 << 16)
      cleanup_child(read_end)
    finally:
      os._exit(0)
  os.close(read_end)
  CLEANUP_PIPE = write_end
  # Only now, as the fork takes a while: a SIGKILL before the child knows the directory leaves it behind.
  directory = tempfile.mkdtemp(prefix=f"nvcat-{os.getpid()}-", dir="/tmp")
  os.write(write_end, f"{directory}\n".encode())
  try:
    yield directory
  finally:
    CLEANUP_PIPE = None
    os.close(write_end)


def page(output, command, temporary):
  """Show output, an OutputStream, in an external pager; return the pager's exit status."""
  # Landlock allows writes only in the run directory: make it the pager's TMPDIR, and keep less from trying to
  # save its history file.
  environment = dict(os.environ, LESSHISTFILE="-", TMPDIR=temporary)
  environment.setdefault("LESSUTFCHARDEF", LESS_PRIVATE_USE)
  previous = signal.signal(signal.SIGINT, signal.SIG_IGN)  # Ctrl-C belongs to the pager, as with git.
  try:
    pager = subprocess.Popen(command, stdin=subprocess.PIPE, env=environment)
    failures = []

    def write():
      try:
        for chunk in output:
          write_all(pipe, chunk)
      except OSError:
        pass  # The user quit before reading everything.
      except PreviewError as error:
        failures.append(error)
      finally:
        os.close(pipe)

    pipe = os.dup(pager.stdin.fileno())
    pager.stdin.close()
    in_background(write)  # So that quitting the pager does not wait for input that is still to come.
    status = pager.wait()
    if failures:
      raise failures[0]
    return status
  finally:
    signal.signal(signal.SIGINT, previous)


MIN_NVIM = (0, 11)  # Also checked by profile.lua's setup(), which covers every other path.


def require_nvim_version(executable):
  """Raise PreviewError for a Neovim older than MIN_NVIM. Used before the pager: an error in its -c command
  would wait for a key on a cleared screen instead of reaching stderr."""
  try:
    first = subprocess.run([executable, "--version"], capture_output=True, text=True, timeout=10).stdout
  except (OSError, subprocess.SubprocessError):
    return  # Starting Neovim itself reports these.
  found = re.match(r"NVIM v(\d+)\.(\d+)\.\S*", first)
  if found and (int(found[1]), int(found[2])) < MIN_NVIM:
    raise PreviewError(f"Neovim {'.'.join(map(str, MIN_NVIM))} or later is required, found {found[0][6:]}")


# Exit statuses of the nvim pager: Ctrl-o (print the document instead) and Ctrl-e (edit the file).
PAGER_PRINT, PAGER_EDIT, PAGER_PRINT_SHOWN = 100, 101, 102  # Ctrl-o, Ctrl-e, and :w with several files.
REPORT = None  # In a pager's process under edit_loop(): the pipe that takes the links gx opens and the view Ctrl-e leaves, a JSON line each.
OPENERS = ["xdg-open", "wslview"]  # What opens a link, the first that is installed, as Neovim's vim.ui.open() has them.


def pager_document(name, path, filetype, syntax, file=True):
  """A document for page_nvim(). name: what the status line shows; file: whether path is the user's file, which Alt-f can
  follow and Ctrl-e edit, and not a copy of stdin."""
  return {"name": str(name), "path": str(path), "filetype": filetype, "syntax": syntax, "file": file}


def report(kind, value):
  """Tell edit_loop() something, from a pager's process."""
  with open(REPORT, "wb", closefd=False) as pipe:
    pipe.write(json.dumps({kind: value}).encode() + b"\n")


def forward_links(path, pid):
  """Report each line written to the named pipe at path, until the process has exited."""
  pipe = os.open(path, os.O_RDWR | os.O_NONBLOCK)  # For writing too: Neovim's open need not wait, and its close is no end of file.
  pidfd = os.pidfd_open(pid)
  try:
    pending = b""
    while True:
      readable = select.select([pipe, pidfd], [], [])[0]
      if pipe in readable:
        *lines, pending = (pending + os.read(pipe, 4096)).split(b"\n")
        for line in lines:
          report("open", line.decode(errors="replace"))
      elif pidfd in readable:
        return
  finally:
    os.close(pidfd)
    os.close(pipe)


def open_link(url, schemes):
  """Open a link that gx reported, with the user's own environment and rights. It comes from the sandbox, so check it again."""
  target = link_target(url, schemes)
  opener = next(filter(None, map(shutil.which, OPENERS)), None)
  if target and opener:
    with contextlib.suppress(OSError):  # In a session of its own: a browser it starts outlives the pager and its terminal.
      subprocess.Popen([opener, target], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       start_new_session=True)


def page_nvim(executable, paths, temporary, documents, follow=False, view=None, display=None, streamed=False):
  """Open the documents (pager_document()) in a read-only Neovim on this terminal (q quits); return Neovim's exit status.
  view: where to open ({line, top, wrap, numbers, tail, index, views}), as Ctrl-e left it. When the pager exits for Ctrl-e or :w, its
  view goes to REPORT. display: {statusline, scrollbar, wrap, nerd_font} for pager_ui.lua."""
  require_nvim_version(executable)
  env = isolated_environment(temporary)
  view_file = Path(temporary) / "view.json"
  links = None  # A named pipe: Neovim starts a process of its own to run in, which inherits no descriptor.
  if REPORT is not None and any(map(shutil.which, OPENERS)):
    links = Path(temporary) / "links"
    os.mkfifo(links)
  env["NVCAT_SESSION"] = json.dumps({"paths": paths, "documents": documents, "follow": follow, "view": view, "display": display, "streamed": streamed,
                                     "edit": str(view_file) if REPORT is not None else None,
                                     "links": str(links) if links else None})
  command = nvim_command(executable, "-c", "lua nvcat.pager(vim.json.decode(vim.env.NVCAT_SESSION))")
  # Keys come from the terminal even when the document came from stdin.
  keyboard = None if sys.stdin.isatty() else open("/dev/tty", "rb")
  # Neovim puts the terminal in raw mode, so Ctrl-C reaches it as a key; ignore any stray SIGINT here.
  previous = signal.signal(signal.SIGINT, signal.SIG_IGN)
  process = None
  try:
    process = subprocess.Popen(command, cwd=temporary, env=env, stdin=keyboard)
    register_child(process.pid)
    if links:
      forward_links(links, process.pid)
    status = process.wait()
    if status in (PAGER_EDIT, PAGER_PRINT_SHOWN) and REPORT is not None:
      report("view", json.loads(view_file.read_bytes()))
    return status
  finally:
    signal.signal(signal.SIGINT, previous)
    if process and process.poll() is None:  # Cancelled (SIGTERM/SIGHUP) while the pager was open.
      process.terminate()
      try:
        process.wait(timeout=2)
      except subprocess.TimeoutExpired:
        process.kill()
        process.wait()
    if keyboard:
      keyboard.close()


def environment_number(parser, name):
  """A whole number from the environment variable name, 0 when unset or empty; a usage error otherwise."""
  value = os.environ.get(name, "").strip()
  if not value:
    return 0
  if not value.isdecimal():
    parser.error(f"{name} must be a whole number, got {value!r}")
  return int(value)


def bare_values(arguments):
  """arguments with a bare --pace spelled --pace=on and a bare --paging or -p --paging=always, so that argparse does not
  take the file after it as the value. --paging took its value as the next word before it could be bare, and still does
  when that word is one of its values."""
  end = arguments.index("--") if "--" in arguments else len(arguments)
  result = []
  for index, argument in enumerate(arguments[:end]):
    if argument in ("--pace", "--pac"):
      argument = "--pace=on"
    elif argument in ("-p", "--paging", "--pagin", "--pagi") and arguments[index + 1 : index + 2] not in (
        ["auto"], ["always"], ["never"]):
      argument = "--paging=always"
    result.append(argument)
  return result + arguments[end:]


def parse_arguments(parser, arguments):
  """arguments parsed with options allowed between files. What follows a -- is files, each as it is: parsed apart,
  because parse_intermixed_args before Python 3.12.8 and 3.13.1 rejects a name after -- that starts with a dash."""
  if "--" not in arguments:
    return parser.parse_intermixed_args(arguments)
  end = arguments.index("--")
  args = parser.parse_intermixed_args(arguments[:end])
  args.files += [Path(argument) for argument in arguments[end + 1 :]]
  return args


COMMANDS = {"completion": "print_completions", "completions": "print_completions", "manpage": "print_manpage"}


def command_word(arguments):
  """The command arguments start with, or None: two arguments are always COMMAND ARGUMENT; otherwise a command
  word opens a file of that name when there is one."""
  if arguments[:1] and arguments[0] in COMMANDS and (len(arguments) == 2 or not os.path.exists(arguments[0])):
    return arguments[0]
  return None


def main():
  timings = Timings()
  timings.since("python imports", STARTED)
  if (status := nvcat_help.main(sys.argv[1:])) is not None:  # The nvcat command answers help before importing this.
    return status
  if sys.argv[1:] == ["--check"]:
    return check()
  if sorted(sys.argv[1:]) == ["--all", "--check"]:
    return check(installed=True)
  parser = nvcat_spec.parser()
  if word := command_word(sys.argv[1:]):
    return globals()[COMMANDS[word]](parser, word, sys.argv[2:])
  args = parse_arguments(parser, bare_values(sys.argv[1:]))
  if args.filetypes:
    return list_filetypes()
  if not args.files and not args.check:
    if sys.stdin.isatty():
      parser.error("a file is required (or pipe the input into nvcat)")
    args.files = [Path("-")]
  args.fzf_columns = environment_number(parser, "FZF_PREVIEW_COLUMNS")
  args.fzf_lines = environment_number(parser, "FZF_PREVIEW_LINES")
  if len(args.files) > 1 and not args.check:
    if args.follow or args.highlight_line:
      parser.error(f"{'--follow' if args.follow else '--highlight-line'} takes one file")
    status = several(args)
    if status is not None:
      return status
    timings = Timings()  # A child, with one file.
  args.file = args.files[0] if args.files else None
  args.centered = bool(args.highlight_line) and args.start_line is None
  args.start_line = args.start_line or 1
  try:
    return run(args, timings)
  finally:
    if args.timings:
      emit_timings(args.timings, timings)


def several(args):
  """Page several files in one nvim pager, or print them one after another. Returns the exit status; in a child that is
  to print one of them, None, with its file in args.files."""
  settings = load_settings(args)
  pager = resolve_pager(args.pager or settings["pager"])
  color = use_color(args.color or settings["color"])
  complete = args.all or (args.lines is None and not args.fzf_lines and args.start_line in (None, 1))
  if args.paging == "always" and (args.lines is not None or args.start_line not in (None, 1)):
    raise PreviewError(PAGING_VIEWPORT)
  paced = pace_rate(args, settings["pace"])
  terminal = sys.stdout.isatty()
  if args.paging == "always" and terminal and (pager != "nvim" or not color):
    raise PreviewError("only the nvim pager, in color, pages several files")
  paging, args.paging = args.paging, "never"  # What prints them prints.
  width = args.columns or args.fzf_columns or shutil.get_terminal_size().columns
  # On a terminal and in an fzf preview, a line with its name goes before each; a pipe or a file gets the text alone.
  heading = (width, color) if terminal or args.fzf_columns or args.fzf_lines else None
  documents = [(name_of(file), file, args.filetype) for file in args.files]
  if not (terminal and pager == "nvim" and color and not paced and wants_pager(paging, complete)):
    return each_file(args, documents, heading)
  with run_directory() as shared:
    documents, opened, measured, status = [], [], [], 0
    for number, file in enumerate(args.files):
      try:
        stdin = str(file) == "-" or is_pipe(file)
        path = copy_input(file, Path(shared) / f"stdin-{number}") if stdin else input_path(file)
      except PreviewError as error:  # As cat does: go on, and fail in the end.
        print(f"nvcat: {error}", file=sys.stderr)
        status = 1
        continue
      original, name = path, args.filetype
      if stdin and name in (None, filetypes.AUTO, filetypes.ANY):
        name = filetypes.modeline_filetype(path) or "markdown"
      documents.append((name_of(file), path if stdin else file, name))
      filetype = resolve_filetype(name, None if stdin else file)
      filetype, path = readable_notebook(filetype, path, Path(shared) / f"notebook-{number}.md", args.syntax == "regex" or args.highlight_line)
      problem = unpageable(path)
      measured.append(path)
      if problem:
        notice = Path(shared) / f"notice-{number}.txt"
        notice.write_text(f"nvcat: {problem}; nvcat {shlex.quote(name_of(file))} shows it with bat\n", encoding="utf-8", errors="replace")
        measured[-1] = notice if problem == BINARY else path
        opened.append(pager_document(name_of(file), notice, resolve_filetype("text", None), args.syntax, False))
        continue
      opened.append(pager_document(name_of(file), path, filetype, engine(args.syntax, filetype, path), not stdin and path == original))
    if not opened:
      return status
    size = shutil.get_terminal_size()
    if paging == "always" or rows_over(measured, size.columns, size.lines - 1):  # The prompt after them takes a row.
      code = edit_loop(args, settings, [document["name"] for document in opened])
      if code is None:
        with run_directory() as temporary:
          confine(temporary, settings)
          return page_nvim(settings["nvim"], find_paths(settings), temporary, opened, view=getattr(args, "view", None),
                           display=pager_display(args, settings))
      if code == PAGER_PRINT_SHOWN and args.view:
        documents, heading = [documents[args.view["index"] - 1]], None  # As nvcat -c prints that file alone.
      elif code != PAGER_PRINT:
        return code or status
      args.view, args.paging, args.follow = None, "never", False  # Ctrl-e left where it was, for the next pager.
    code = each_file(args, documents, heading)  # They fit the screen, or Ctrl-o: print them, as --cat does.
    return None if code is None else code or status


BINARY = "binary input"


def is_binary(path):
  with open(path, "rb") as handle:
    return b"\0" in handle.read(BINARY_PROBE)


def oversized(size):
  return f"input is {size / 1048576:.1f} MiB, over the {MAX_BYTES // 1048576} MiB limit"


def unpageable(path):
  """Why a file goes to bat before Neovim is started, or None."""
  size = path.stat().st_size
  return oversized(size) if size > MAX_BYTES else BINARY if is_binary(path) else None


def name_of(file):
  return "stdin" if file is None or str(file) == "-" or is_pipe(file) else str(file)


def copy_input(file, path):
  """stdin or a pipe, copied to path."""
  with open(path, "wb") as copy, open(file, "rb") if is_pipe(file) else contextlib.nullcontext(sys.stdin.buffer) as source:
    shutil.copyfileobj(source, copy)
  return path


def engine(syntax, filetype, path):
  """The --syntax engine for a file: "regex" also for one with a syn=-only modeline naming the filetype shown, as Vim
  itself shows that file."""
  if (syntax == "auto" and filetype and "accept" not in filetype
      and filetypes.regex_modeline(path, filetype["filetype"])):
    return "regex"
  return syntax


def rows_over(paths, columns, limit):
  """Whether the files, printed with a heading each, take more than limit rows, by their lines' lengths."""
  rows = -1  # No blank line before the first heading.
  for path in paths:
    rows += 2
    with open(path, "rb") as handle:
      for line in handle:
        rows += max(1, -(-len(line.rstrip(b"\r\n").decode(errors="replace")) // columns))
        if rows > limit:
          return True
  return rows > limit


def heading_line(name, width, color):
  """The line before one of several printed files: its name in a rule across the width."""
  name = "".join(char if char.isprintable() else "?" for char in name)  # No escape sequences, or undecodable bytes.
  rule = "─" * max(2, width - len(name) - 4)
  return f"\x1b[2m──\x1b[0m \x1b[1m{name}\x1b[0m \x1b[2m{rule}\x1b[0m\n" if color else f"── {name} {rule}\n"


@contextlib.contextmanager
def signals_held():
  """Deliver what would cancel nvcat only after the block: a signal between a fork and storing its PID would leave the child running."""
  previous = signal.pthread_sigmask(signal.SIG_BLOCK, [signal.SIGTERM, signal.SIGHUP, signal.SIGINT])
  try:
    yield
  finally:
    signal.pthread_sigmask(signal.SIG_SETMASK, previous)


def each_file(args, documents, heading=None):
  """Render each of several documents, (name, file, filetype), in a process of its own, as a process confines its writes to
  one run's directory for good. heading: the (width, color) of a line with the name before each, or None. Returns the
  exit status; in a child, None, with its file in args.files."""
  global STARTED
  status, printed = 0, False
  started = []  # (document, PID, the end of a pipe that lets it print), in order. A few render ahead of the one that prints.
  waiting = list(documents)
  ahead = 1 if args.timings else min(4, os.cpu_count() or 1)
  try:
    while started or waiting:
      while waiting and len(started) < ahead:
        document = waiting.pop(0)
        turn, gate = os.pipe()
        with signals_held():  # Until the child is in started, or has an empty one: what is in it is ended below.
          child = os.fork()
          if child:
            started.append((document, child, gate))
          else:
            for _, _, other in started:
              os.close(other)  # Else it would never see the end of nvcat there, should that be killed.
            started.clear()
        if child == 0:
          STARTED = time.monotonic_ns()
          os.close(gate)
          args.files, args.filetype = [document[1]], document[2]
          sys.stdout, sys.stderr = InTurn(sys.stdout, turn), InTurn(sys.stderr, turn)
          return None
        os.close(turn)
      (name, file, filetype), child, gate = started[0]
      if output_closed():
        break
      if heading and readable(file):
        sys.stdout.write(("\n" if printed else "") + heading_line(name, *heading))
        sys.stdout.flush()
        printed = True
      with contextlib.suppress(BrokenPipeError):  # It has failed already, which its status says.
        os.write(gate, b"1")
      code = os.waitstatus_to_exitcode(os.waitpid(child, 0)[1])
      os.close(gate)
      started.pop(0)
      if code == 130:
        raise Cancelled()
      if code:  # As cat does: go on, and fail in the end.
        status = 1
  finally:
    for _, child, gate in started:  # Cancelled, or nobody reads the output any more.
      with contextlib.suppress(OSError):
        os.kill(child, signal.SIGTERM)
        os.waitpid(child, 0)  # It stops its Neovim first.
      os.close(gate)
  return status


class InTurn:
  """stdout or stderr of a process that renders ahead of its turn: its first write waits until each_file() lets it print."""
  waiting = True

  def __init__(self, stream, turn):
    self.stream, self.turn = stream, turn

  def wait(self):
    if InTurn.waiting:
      InTurn.waiting = False
      if not os.read(self.turn, 1):  # nvcat has gone.
        raise Cancelled()

  @property
  def buffer(self):
    self.wait()
    return self.stream.buffer

  def write(self, text):
    self.wait()
    return self.stream.write(text)

  def __getattr__(self, name):
    return getattr(self.stream, name)


def readable(file):
  try:
    return str(file) == "-" or is_pipe(file) or bool(input_path(file))
  except PreviewError:
    return False  # The process that is to render it says why.


def pager_display(args, settings):
  """What the nvim pager shows besides the document: the command line's choices, then the config's."""
  statusline = args.statusline or settings["statusline"] or "default"
  if problem := config.statusline_problem(statusline):
    raise PreviewError(problem)
  return {
    "statusline": statusline,
    "scrollbar": args.scrollbar if args.scrollbar is not None else bool(settings["scrollbar"]),
    "wrap": settings["wrap"] is not False,
    "nerd_font": settings["nerd_font"] is not False,
    "number": args.number,
    "highlight": args.highlight_line,
  }


def edit_loop(args, settings, paths):
  """Page the files in a child process; when its pager exits for Ctrl-e, open the file shown in the editor at the pager's
  line, then page them again where they were. Meanwhile, open the links it reports for gx. The editor must be able to save, and
  a browser to run, and a process gives up writing outside its run's directory for good (restrict_writes), so this one stays outside. Returns the exit status; in a child, None."""
  global REPORT
  editor = command_line(settings["editor"] or "") or [settings["nvim"]]
  while True:
    read_end, write_end = os.pipe()
    child = None
    try:
      with signals_held():
        child = os.fork()
      if child == 0:
        os.close(read_end)
        REPORT = write_end
        return None
      os.close(write_end)
      view = None
      with open(read_end, "rb") as reports:
        for line in reports:  # End of file when the child exits.
          message = json.loads(line)
          view = message.get("view", view)
          if "open" in message:
            open_link(message["open"], settings["link_schemes"] or config.DEFAULT_LINK_SCHEMES)
      code = os.waitstatus_to_exitcode(os.waitpid(child, 0)[1])
      child = None
    except (KeyboardInterrupt, Cancelled):
      if child:
        with contextlib.suppress(OSError):
          os.kill(child, signal.SIGTERM)
          os.waitpid(child, 0)  # It stops its Neovim first.
      raise
    if code != PAGER_EDIT or not view:
      args.timings = None  # The child reported them.
      args.view = view
      return code
    run_editor([*editor, f"+{view['line']}", "--", str(paths[view["index"] - 1])])
    args.view, args.paging, args.follow = view, "always", view["tail"]


def run_editor(command):
  """Run the editor on this terminal; keys come from it even when nvcat's stdin does not."""
  keyboard = None if sys.stdin.isatty() else open("/dev/tty", "rb")
  previous = signal.signal(signal.SIGINT, signal.SIG_IGN)  # The editor has the terminal in raw mode.
  try:
    subprocess.run(command, stdin=keyboard, check=False)
  except FileNotFoundError as error:
    raise PreviewError(f"editor not found: {command[0]} (editor setting)") from error
  finally:
    signal.signal(signal.SIGINT, previous)
    if keyboard:
      keyboard.close()


def output_closed():
  """Whether nothing reads the output any more, as when head has exited: writing would find out only after a render."""
  poll = select.poll()
  poll.register(sys.stdout.fileno(), 0)
  return any(events & select.POLLERR for _, events in poll.poll(0))


def list_filetypes():
  """Print one line per filetype, as filetypes.listing() orders them: filetype, table, globs, and the globs
  Neovim detects by content that can give the filetype."""
  try:
    for filetype, (table, globs, detected) in filetypes.listing().items():
      print(f"{filetype}\t{table}\t{' '.join(globs)}\t{' '.join(detected)}")
    sys.stdout.flush()
  except BrokenPipeError:
    os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
  return 0


def print_completions(parser, word, arguments):
  import completions
  if len(arguments) != 1 or arguments[0] not in completions.SHELLS:
    parser.error(f"{word} needs one shell: {', '.join(completions.SHELLS)}")
  sys.stdout.write(completions.script(arguments[0]))
  return 0


def print_manpage(parser, word, arguments):
  if len(arguments) > 1 or (arguments and arguments[0] not in nvcat_spec.PROGRAMS):
    parser.error(f"{word} takes nvcat or nvcat-dispatch")
  sys.stdout.write(nvcat_help.manpage(arguments[0] if arguments else "nvcat"))
  return 0


def emit_timings(form, timings):
  text = json.dumps(timings.report()) + "\n" if form == "json" else timings.table()
  sys.stderr.write(text)
  sys.stderr.flush()


def terminal_background(seconds=0.5):
  """"dark" or "light" as the terminal's own background is, or None when it does not say."""
  try:
    terminal = os.open("/dev/tty", os.O_RDWR | os.O_NOCTTY)
  except OSError:
    return None
  try:
    if os.tcgetpgrp(terminal) != os.getpgrp():  # A background job, which the terminal would stop.
      return None
    before = termios.tcgetattr(terminal)
    try:
      tty.setcbreak(terminal, termios.TCSADRAIN)
      if select.select([terminal], [], [], 0)[0]:
        return None  # Keys typed ahead, for the pager: reading the answer would take them.
      # The second question is one that every terminal answers, so that one without an answer to the first costs no wait.
      os.write(terminal, b"\x1b]11;?\x1b\\\x1b[c")
      answer, deadline = b"", time.monotonic() + seconds
      while not re.search(rb"\x1b\[\?[0-9;]*c", answer):
        if not select.select([terminal], [], [], max(0, deadline - time.monotonic()))[0]:
          break
        answer += os.read(terminal, 256)
    finally:
      termios.tcsetattr(terminal, termios.TCSADRAIN, before)
  except (OSError, termios.error):
    return None
  finally:
    os.close(terminal)
  found = re.search(rb"\x1b\]11;rgba?:([0-9a-fA-F]+)/([0-9a-fA-F]+)/([0-9a-fA-F]+)", answer)
  if not found:
    return None
  red, green, blue = (int(part, 16) / (16 ** len(part) - 1) for part in found.groups())
  return "light" if 0.299 * red + 0.587 * green + 0.114 * blue > 0.5 else "dark"


BACKGROUND = None  # What the terminal said, "" for nothing: asked once, also for the processes forked after it.


def background(settings, color):
  """The background setting, with auto resolved: the terminal's, where the output goes to one, then COLORFGBG's, then dark. A theme file
  sets its own colors, so with one auto asks nothing and changes nothing. Without color there is nothing to ask for."""
  global BACKGROUND
  if settings["background"] not in (None, "auto") or settings["theme"]:
    return settings["background"]
  if BACKGROUND is None and color and sys.stdout.isatty():
    BACKGROUND = terminal_background() or ""
  # "foreground;background", numbers of the 16 colors, as rxvt and Konsole set it.
  number = os.environ.get("COLORFGBG", "").rpartition(";")[2]
  return BACKGROUND or ("light" if number in ("7", "9", "10", "11", "12", "13", "14", "15") else "dark")


PAGING_VIEWPORT = "--paging=always pages the complete document; remove --lines and --start-line"


def load_settings(args):
  try:
    settings = config.load()[0]
  except config.ConfigError as error:
    raise PreviewError(str(error)) from error
  if args.nvim:
    settings["nvim"] = args.nvim
  settings["background"] = background(settings, use_color(args.color or settings["color"]))
  return settings


def run(args, timings):
  start = time.monotonic_ns()
  if args.check:
    return check(installed=args.all)
  settings = load_settings(args)
  start = timings.since("config", start)
  pager = resolve_pager(args.pager or settings["pager"])
  # What the terminal or fzf gives is fitted to the limits; only a size asked for is refused.
  terminal = shutil.get_terminal_size()
  width = args.columns or min(max(args.fzf_columns or terminal.columns, 10), 500)
  fzf_lines = args.fzf_lines and min(args.fzf_lines, MAX_ROWS)
  all_rows = args.all or (args.lines is None and not fzf_lines and args.start_line == 1)
  height = args.lines or fzf_lines or min(terminal.lines, MAX_ROWS)
  if not 10 <= width <= 500 or not 1 <= height <= MAX_ROWS:
    raise PreviewError(f"Supported dimensions: 10–500 columns, 1–{MAX_ROWS} lines")
  if args.all and args.start_line != 1:
    raise PreviewError("--all cannot be combined with --start-line")
  args.pace_rate = pace_rate(args, settings["pace"])
  if args.pace_rate:
    args.paging = "never"
    timings.facts["pace"] = args.pace_rate
  if args.paging == "always":
    if args.lines is not None or args.start_line != 1:
      raise PreviewError(PAGING_VIEWPORT)
    all_rows = True
  args.use_color = use_color(args.color or settings["color"])
  args.color_depth = settings["color_depth"]
  shown = {"number": args.number, "highlight": args.highlight_line, "center": args.centered and not all_rows}
  if shown["center"]:
    args.start_line = args.highlight_line
  first_line = max(1, args.start_line - height // 2) if shown["center"] else args.start_line  # Of bat's viewport.
  links = args.use_color and hyperlinks(args.hyperlinks or settings["hyperlinks"], pager, args.paging, all_rows)
  if links:
    links = settings["link_schemes"] or config.DEFAULT_LINK_SCHEMES
  if pager == "nvim" and not args.use_color and not args.follow:
    pager = resolve_pager("less")  # Neovim's own screen would be in color.
  paths = find_paths(settings)
  display = pager_display(args, settings)
  start = timings.since("config", start)
  pipe = is_pipe(args.file)
  stdin = pipe or str(args.file) == "-"
  # The nvim pager's Ctrl-e edits a file and its gx opens a link: this process stays able to start those, and a child pages.
  if (pager == "nvim" and sys.stdout.isatty() and REPORT is None
      and (args.follow or wants_pager(args.paging, all_rows))):
    status = edit_loop(args, settings, [args.file])
    if status is not None:
      return status
  view = getattr(args, "view", None)
  with run_directory() as temporary:
    rest = streamed = None
    if stdin:
      path = Path(temporary) / "stdin"
      # Only up to the limit: what follows can be endless, and bat reads it from there. Unbuffered, so that it is still there.
      source = os.open(args.file, os.O_RDONLY) if pipe else sys.stdin.fileno()
      with open(path, "wb") as handle:
        screens = pager == "nvim" and REPORT is not None and wants_pager(args.paging, all_rows) and not args.follow and args.filetype != "ipynb"
        waited = 1 if args.paging == "always" else terminal.lines  # Lines that are sure to be paged.
        seen, opens = 0, None
        while handle.tell() <= MAX_BYTES:
          if screens and seen >= waited:  # The pager opens, unless all of the input is about to be there.
            opens = opens or time.monotonic() + STREAM_WAIT
            if time.monotonic() >= opens or not select.select([source], [], [], opens - time.monotonic())[0]:
              streamed = source
              break
          chunk = os.read(source, 1 << 16)
          if not chunk:
            break
          handle.write(chunk)
          seen += chunk.count(b"\n")
        if handle.tell() > MAX_BYTES:
          rest = source
      if streamed is not None and is_binary(path):
        rest, streamed = streamed, None
    else:
      path = input_path(args.file)
    # stdin has no name to detect from, so only a modeline in what was read can change it from Markdown.
    filetype = resolve_filetype(args.filetype or (filetypes.modeline_filetype(path) if stdin else None),
                                None if stdin else args.file)
    source = path
    if rest is None and not args.ansi:  # Lines to follow or to highlight are the file's own.
      filetype, path = readable_notebook(filetype, path, Path(temporary) / "notebook.md", args.syntax == "regex" or args.follow or args.highlight_line)
    converted = path != source
    painter = None
    if args.ansi or (stdin and not args.filetype and args.use_color and has_colors(path)):
      if args.follow:
        raise PreviewError("--follow cannot be combined with --ansi")
      args.ansi, args.colored = True, path
      filetype = {"filetype": "text", "lang": "text"}
      if rest is None and path.stat().st_size <= MAX_BYTES and not is_binary(path):
        painter, path = painted(path, temporary, streamed is None)
        filetype["ansi"] = str(path.with_suffix(".marks"))
    auto = filetype is not None and "accept" in filetype
    args.syntax = engine(args.syntax, filetype, path if stdin or converted else args.file)
    # The pager shows whatever Neovim detects: there is no bat to hand it to once it runs, and the probe has accepted it.
    document = pager_document(name_of(args.file), path, None if auto else filetype, args.syntax, not stdin and not args.ansi and not converted)
    timings.since("input and filetype", start)
    viewport = None if all_rows else height
    if args.follow:
      if stdin:
        raise PreviewError(f"--follow needs a file, not {'a pipe' if pipe else 'stdin'}")
      if pager != "nvim":
        raise PreviewError("--follow needs the nvim pager (--pager nvim)")
      if args.paging == "never" or args.lines or args.start_line != 1:
        raise PreviewError("--follow pages the whole file; it cannot be combined with --paging=never, --lines "
                           "or --start-line")
      if not sys.stdout.isatty():
        raise PreviewError("--follow needs a terminal on stdout")
      # The pager has no grid or row limits, and a followed log may grow past MAX_BYTES.
      confine(temporary, settings)
      timings.facts["pager"] = "nvim (not timed)"
      status = page_nvim(settings["nvim"], paths, temporary, [document], follow=True, view=view, display=display)
      if status != PAGER_PRINT:
        return status
      args.follow, args.paging = False, "never"  # Ctrl-o: print the document, as --cat does.
    if streamed is not None:
      timings.facts["pager"] = "nvim (not timed)"
      with appending(streamed, path, painter):
        confine(temporary, settings)
        status = page_nvim(settings["nvim"], paths, temporary, [document], view=view, display=display, streamed=True)
      if status != PAGER_PRINT:
        return status
      args.paging = "never"  # Ctrl-o: print what has come.
    size = path.stat().st_size
    if size > MAX_BYTES or rest is not None:
      error = TooLarge(BINARY if is_binary(path) else oversized(size) if rest is None else f"input is over the {MAX_BYTES // 1048576} MiB limit")
      output = fall_back(error, args, path, width, filetype, viewport, timings, first_line, rest=rest)
      return emit(output, args, all_rows, pager, timings, temporary, fallback=True)
    if is_binary(path):  # Neovim would show the raw control bytes; bat prints a notice instead.
      output = fall_back(TooLarge(BINARY), args, path, width, filetype, viewport, timings, first_line)
      return emit(output, args, all_rows, pager, timings, temporary, fallback=True)
    if pager == "nvim" and wants_pager(args.paging, all_rows) and sys.stdout.isatty():
      confine(temporary, settings)
      lines = min(terminal.lines, MAX_ROWS)
      # Four times the screen's lines: a Markdown document that hides three quarters of them opens the pager needlessly.
      if auto or (args.paging == "auto" and not taller(path, filetype, lines, margin=4)):
        # Probe with one screen: a document that fits is printed as is, a taller one opens the pager. With
        # --filetype auto the probe also checks Neovim's filetype before the pager, which cannot fall back.
        renderer = None
        try:
          renderer = Renderer(settings["nvim"], paths, temporary, width, lines, args.timeout, timings, args.syntax,
                              links, args.use_color)
          renderer.terminal, renderer.display = True, shown  # Printed, or not used.
          output, info = renderer.render(path, width, lines, 1, False, filetype)
        except TooLarge as error:
          if renderer:
            renderer.close()
          output = fall_back(error, args, path, width, filetype, None, timings)
          return emit(output, args, all_rows, pager, timings, temporary, fallback=True)
        finally:
          if renderer:
            renderer.close()
        if args.paging == "auto" and info["total_height"] < lines:
          sys.stdout.buffer.write(output)
          sys.stdout.buffer.flush()
          return 0
      timings.facts["pager"] = "nvim (not timed)"
      status = page_nvim(settings["nvim"], paths, temporary, [document], view=view, display=display)
      if status != PAGER_PRINT:
        return status
      args.paging = "never"  # Ctrl-o: print the document, as --cat does.
    if all_rows:
      height = complete_height(path, height, filetype)
    confine(temporary, settings, isolated=not wants_pager(args.paging, all_rows))
    renderer = None
    fallback = printed = False
    try:
      if limit := os.environ.pop("NVCAT_WORKER_LIMIT", None):  # The worker has just tried this document.
        raise TooLarge(limit)
      renderer = Renderer(settings["nvim"], paths, temporary, width, height, args.timeout, timings, args.syntax,
                          links, args.use_color)
      renderer.display = shown
      renderer.terminal = sys.stdout.isatty() and not wants_pager(args.paging, all_rows)
      if all_rows and not wants_pager(args.paging, all_rows) and not args.pace_rate:
        for part in renderer.complete(path, width, height, filetype, args.budget, streamed=True):
          with timings.phase("write output"):
            printed = True
            sys.stdout.buffer.write(part)
            sys.stdout.buffer.flush()
        return 0
      output, _ = renderer.render(path, width, height, args.start_line, all_rows, filetype, args.budget)
    except PreviewError as error:
      if printed:
        raise Incomplete(f"{error}; the output above is incomplete") from error
      if not isinstance(error, TooLarge):
        raise
      if renderer:
        renderer.close()
      output = fall_back(error, args, path, width, filetype, viewport, timings, first_line)
      fallback = True
    finally:
      if renderer:
        renderer.close()
    # Inside the run directory's lifetime: an external pager gets it as TMPDIR, the only place it may write.
    return emit(output, args, all_rows, pager, timings, temporary, fallback)


STREAM_WAIT = 0.15  # Seconds that piped input has to end in after its first screenful, or else it is paged as it comes.
STREAM_BYTES = 100 * 1024 * 1024  # Of piped input, the most the pager gets: it is kept in /tmp and in Neovim.


def has_colors(path):
  """Whether the start of a file has ANSI colors. Not where it has NUL bytes, which are bat's to name."""
  with open(path, "rb") as handle:
    sample = handle.read(1 << 16)
  if b"\0" in sample[:BINARY_PROBE] or (b"\x1b" not in sample and b"\x08" not in sample):
    return False
  import ansi  # Only for such input.
  return ansi.colored(sample)


def painted(path, temporary, complete):
  """Convert a file with ANSI colors to a text in the run directory, with its marks beside it. Returns the ansi.Painter, for what
  follows, and the text's path."""
  import ansi
  painter, text = ansi.Painter(), Path(temporary) / "painted"
  with open(path, "rb") as source, open(text, "wb") as plain, open(text.with_suffix(".marks"), "wb") as marks:
    converted = painter.feed(source.read(), complete)
    plain.write(converted[0])
    marks.write(converted[1])
  return painter, text


@contextlib.contextmanager
def appending(source, path, painter):
  """While the pager runs, add what comes from the descriptor source to its document at path, in a process of its own: this one waits
  for the pager, and gives up its rights first. painter: of ansi.py, for input with colors."""
  child = None
  try:
    with signals_held():
      child = os.fork()
      if child:
        register_child(child)
      else:
        signal.signal(signal.SIGINT, signal.SIG_IGN)
        for number in (signal.SIGTERM, signal.SIGHUP):
          signal.signal(number, signal.SIG_DFL)
    if child == 0:
      try:
        append(source, path, painter)
      finally:
        os._exit(0)
    yield
  finally:
    if child:
      os.kill(child, signal.SIGKILL)  # The writer of the pipe then gets SIGPIPE, as when less quits.
      os.waitpid(child, 0)


def append(source, path, painter):
  marks = open(Path(path).with_suffix(".marks"), "ab", buffering=0) if painter else None
  with open(path, "ab", buffering=0) as document:
    size, unfinished = document.tell(), False
    while size < STREAM_BYTES and (chunk := os.read(source, 1 << 16)):
      size += len(chunk)
      if painter:
        chunk, new = painter.feed(chunk)
        marks.write(new)  # Before their lines, so that no line is shown without its colors.
      document.write(chunk)
      unfinished = not chunk.endswith(b"\n") if chunk else unfinished
    if painter:
      chunk, new = painter.feed(b"", True)
      marks.write(new)
      document.write(chunk)
      unfinished = bool(chunk)
    if unfinished:
      document.write(b"\n")
    if size >= STREAM_BYTES:
      document.write(f"nvcat: the input is over {STREAM_BYTES >> 20} MiB; the rest is not shown\n".encode())


def newlines(path):
  with open(path, "rb") as handle:
    return sum(chunk.count(b"\n") for chunk in iter(lambda: handle.read(1 << 16), b""))


def pages(filetype):
  """Whether complete output is sure to go screen by screen, as all does but Markdown. Not where Neovim is to detect the
  filetype, which may turn out to be Markdown."""
  return filetype is not None and "accept" not in filetype and filetype["filetype"] != "markdown"


def taller(path, filetype, rows, margin):
  """Whether the document is sure to take rows screen rows or more, by its lines alone. Each takes a row or more, but in
  Markdown, which can hide some: where it may be that, only with margin times the lines."""
  return newlines(path) >= rows if pages(filetype) else newlines(path) > rows * margin


def complete_height(path, height, filetype):
  """The grid height to start complete output at: near the final size. Every full redraw costs rows x injected trees,
  and resizing a short grid to fit adds one; growing from a short grid can also leave a paragraph unrendered. Wrapping
  and virtual rows can still need a resize. Screen by screen, the grid is one screen."""
  if pages(filetype):
    return min(MAX_ROWS, max(height, FIRST_PAGE_ROWS))
  return max(height, min(MAX_ROWS, newlines(path) + 5))


def fall_back(error, args, path, width, filetype, viewport, timings, start_line=1, rest=None):
  """bat's output, an OutputStream, in place of a render that hit a limit, with a notice; re-raise when there is no fallback.
  rest: as in fallback_bat()."""
  if args.fallback == "none":
    raise error
  if not shutil.which("bat") and not args.ansi:
    raise PreviewError(f"{error}; bat, the fallback renderer, is not installed")
  if not isinstance(error, Unsupported):  # --filetype auto asked for bat in that case; no notice.
    print(f"nvcat: {error}; showing {'its own colors' if args.ansi else 'bat output'} instead (--fallback=none to fail)", file=sys.stderr)

  if args.ansi:
    source = filtered(ansi_text(args.colored, rest), viewport, start_line if viewport else 1, args.use_color, args.number)
  else:
    source = fallback_bat(path, width, (filetype or {}).get("filetype"), start_line, viewport, args.use_color,
                          named=args.filetype or str(args.file) == "-" or is_pipe(args.file), rest=rest,
                          depth=args.color_depth, number=args.number, highlight=args.highlight_line)

  def chunks():
    printed = False
    try:
      for chunk in source:
        yield chunk
        printed = True
    except subprocess.CalledProcessError as failure:
      kind = Incomplete if printed else PreviewError
      raise kind(f"{error}; the bat fallback failed with exit status {failure.returncode}") from None

  output = OutputStream(chunks())
  with timings.phase("bat fallback"):
    output.has_lines(1)  # A bat that fails at once does so here, before anything is printed.
  timings.facts["engine"] = "bat fallback"
  return output


def pace_rate(args, configured):
  """Characters per second to print at, or None. Only a terminal is paced: anything else reads faster than a person,
  and an fzf preview must appear at once. The pager modes win over the config key, but not over --pace itself."""
  rate = config.pace_rate(args.pace or configured)
  if rate and (args.paging == "always" or args.follow):
    if args.pace:
      raise PreviewError("--pace prints the document as it goes; it cannot be combined with --paging=always or "
                         "--follow")
    return None
  return rate if sys.stdout.isatty() and not (args.fzf_columns or args.fzf_lines) else None


PACE_FLOOR = 0.02  # Seconds per line, so that blank lines still scroll rather than arrive in a block.
PACE_MAX_LAG = 0.25  # Seconds behind schedule to give up on, as after Ctrl-Z, instead of printing a burst to catch up.
ESCAPE_SEQUENCE = re.compile(rb"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b\[[0-?]*[ -/]*[@-~]")


def line_delay(line, rate):
  """Seconds a line of output stays the last one printed: its visible characters at rate."""
  text = ESCAPE_SEQUENCE.sub(b"", line).decode(errors="replace").strip()
  return max(PACE_FLOOR, len(text) / rate)


def write_paced(output, rate, stream, clock=time.monotonic, sleep=time.sleep):
  """Write output, chunks of whole lines, one line at a time at rate. Whole lines only: each closes its own color and hyperlink, so no
  sequence or wide character is split. The schedule is absolute, so the time writes take does not slow the pace."""
  due = None
  delay = 0
  colored = False
  try:
    for line in (line for chunk in output for line in io.BytesIO(chunk)):
      colored = colored or b"\x1b" in line
      now = clock()
      due = now if due is None else due + delay
      if now - due > PACE_MAX_LAG:
        due = now
      elif due > now:
        sleep(due - now)
      stream.write(line)
      stream.flush()
      delay = line_delay(line, rate)
  except (KeyboardInterrupt, Cancelled):
    if colored:  # Interrupted inside a write: whatever got out may have left a color or link open.
      with contextlib.suppress(OSError, ValueError):
        stream.write(b"\x1b]8;;\x1b\\\x1b[0m")
        stream.flush()
    raise


def emit(output, args, all_rows, pager, timings, temporary, fallback=False):
  """Print or page output: bytes, or an OutputStream."""
  if isinstance(output, bytes):
    output = OutputStream([output])
  if should_page(args.paging, all_rows, output):
    if pager == "nvim":
      if fallback and sys.stdout.isatty():  # bat's output is ANSI text, which the Neovim pager cannot show.
        return page(output, resolve_pager("less"), temporary)
      # --paging=always without a terminal: nothing to show a pager on, so print.
      write_out(output)
      return 0
    return page(output, pager, temporary)
  with timings.phase("write output"):
    if args.pace_rate:
      write_paced(output, args.pace_rate, sys.stdout.buffer)
      return 0
    write_out(output)
  return 0


def write_out(output):
  for chunk in output:
    sys.stdout.buffer.write(chunk)
    sys.stdout.buffer.flush()


def cancel(*_):
  raise Cancelled()


def command():
  """The nvcat command: main() with its signal handling and exit statuses."""
  sys.stderr = SafeStderr(sys.stderr)
  signal.signal(signal.SIGTERM, cancel)
  signal.signal(signal.SIGHUP, cancel)
  try:
    raise SystemExit(main())
  except BrokenPipeError:
    os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
    raise SystemExit(0)
  except (KeyboardInterrupt, Cancelled):
    raise SystemExit(130)
  except (PreviewError, OSError, ValueError) as error:
    print(f"nvcat: {error}", file=sys.stderr)
    raise SystemExit(getattr(error, "STATUS", 1))


if __name__ == "__main__":
  command()
