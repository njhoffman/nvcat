"""Input that already has ANSI colors, as git, delta, make and man write it, turned into plain text and marks for profile.lua's
M.paint(). Only SGR colors and attributes, the erasing of a line in a color, and man's overstruck bold and underline come through: every
other sequence is dropped, so that the document cannot send the terminal anything."""

import json
import re

SGR = re.compile(rb"\x1b\[[0-9;:]*m")
OVERSTRIKE = re.compile(rb"(?:_\x08[^\x08]|([^\x08\n])\x08\1)")
# SGR; the erasing of the line's rest; the end of a line that is written over; then what is dropped: OSC and other strings, CSI, the
# two- and three-byte sequences, and a lone ESC.
TOKEN = re.compile(rb"\x1b\[(?P<sgr>[0-9;:]*)m|(?P<erase>\x1b\[0?K)|(?P<back>\r)|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\|$)|\x1b[PX^_][^\x1b]*(?:\x1b\\|$)"
                   rb"|\x1b\[[0-?]*[ -/]*[@-~]|\x1b[ -/]+[0-~]|\x1b[0-Z\\-~]|\x1b")
FLAGS = {1: "bold", 3: "italic", 7: "reverse", 9: "strikethrough"}
OFF = {22: ["bold"], 23: ["italic"], 27: ["reverse"], 29: ["strikethrough"], 24: ["underline", "undercurl", "underdouble", "underdotted",
                                                                               "underdashed"]}
UNDERLINES = {"0": None, "1": "underline", "2": "underdouble", "3": "undercurl", "4": "underdotted", "5": "underdashed"}
LEVELS = (0, 95, 135, 175, 215, 255)


def colored(sample):
  """Whether a text has colors, or man's overstriking, to show."""
  return bool(SGR.search(sample) or OVERSTRIKE.search(sample))


def palette(number):
  """A color of the 256: its 24-bit value, or for one of the first 16, which are the theme's to choose, -1 - number."""
  if number < 16:
    return -1 - number
  if number >= 232:
    return (8 + 10 * (number - 232)) * 0x010101
  number -= 16
  return LEVELS[number // 36] << 16 | LEVELS[number // 6 % 6] << 8 | LEVELS[number % 6]


def extended(values):
  """The color after 38, 48 or 58, from the list of values, which it takes its own from; None when it makes no sense."""
  kind = values.pop(0) if values else ""
  wanted = {"5": 1, "2": 3}.get(kind)
  if not wanted or len(values) < wanted:
    values.clear()
    return None
  numbers = [int(value or 0) for value in values[:wanted]]
  del values[:wanted]
  if max(numbers) > 255:
    return None
  return palette(numbers[0]) if wanted == 1 else numbers[0] << 16 | numbers[1] << 8 | numbers[2]


class Painter:
  """Converts input piece by piece. The colors that are on stay on from one piece to the next. Each set of attributes has a
  number, 0 for none, and what a sequence turns one into is remembered: colored input repeats a few of them all the time."""

  def __init__(self):
    self.sets, self.numbers, self.moves = [{}], {(): 0}, {}
    self.state, self.announced = 0, 0
    self.line, self.pending = 0, b""

  def feed(self, data, last=False):
    """The text and the marks of the lines that data completes; with last, also of an unfinished one. The marks are JSON lines:
    [number, attributes] before a set's first use, and [line, start, end, number], in bytes; end -1: to the edge of the screen."""
    data = self.pending + data
    end = len(data) if last else data.rfind(b"\n") + 1
    self.pending = data[end:]
    text, marks = [], []
    for line in re.findall(rb"[^\n]*\n|[^\n]+$", data[:end]):
      if not self.state and b"\x1b" not in line and b"\x08" not in line and b"\r" not in line:
        text.append(line)
      else:
        text.append(self.convert(line, marks))
      self.line += 1
    sets = [json.dumps([number, self.sets[number]]) + "\n" for number in range(self.announced + 1, len(self.sets))]
    self.announced = len(self.sets) - 1
    return b"".join(text), "".join(sets + marks).encode()

  def number(self, attributes):
    key = tuple(sorted(attributes.items()))
    if key not in self.numbers:
      self.numbers[key] = len(self.sets)
      self.sets.append(attributes)
    return self.numbers[key]

  def convert(self, line, marks):
    newline = b"\n" if line.endswith(b"\n") else b""
    line = line[:len(line) - len(newline)].rstrip(b"\r")
    written, spans = bytearray(), []
    position = 0
    for token in TOKEN.finditer(line):
      start, sequence = token.start(), token[0]
      if start > position:
        self.write(line[position:start], written, spans)
      position = token.end()
      if token["sgr"] is not None:
        state = self.moves.get((self.state, sequence))
        if state is None:
          state = self.moves[self.state, sequence] = self.number(selected(self.sets[self.state], token["sgr"].decode()))
        self.state = state
      elif token["erase"] and "bg" in self.sets[self.state]:
        spans.append([len(written), -1, self.state])
      elif token["back"]:  # What follows is written over the line, as a progress bar does.
        written.clear()
        spans.clear()
    self.write(line[position:], written, spans)
    marks += [f"[{self.line}, {start}, {end}, {state}]\n" for start, end, state in spans]
    return bytes(written) + newline

  def write(self, text, written, spans):
    if b"\x08" not in text:
      add(text, self.state, written, spans)
      return
    characters = text.decode(errors="surrogateescape")
    index = 0
    while index < len(characters):
      character, extra = characters[index], {}
      while index + 2 < len(characters) and characters[index + 1] == "\b":
        index += 2
        extra["bold" if characters[index] == character else "underline"] = True
        character = characters[index] if character == "_" else character
      if character != "\b":
        state = self.number({**self.sets[self.state], **extra}) if extra else self.state
        add(character.encode(errors="surrogateescape"), state, written, spans)
      index += 1


def add(text, state, written, spans):
  start = len(written)
  written += text
  if state and text:
    if spans and spans[-1][1] == start and spans[-1][2] == state:
      spans[-1][1] = len(written)
    else:
      spans.append([start, len(written), state])


def selected(attributes, parameters):
  """The attributes after an SGR sequence with these parameters."""
  on = dict(attributes)
  values = parameters.split(";")
  while values:
    value = values.pop(0)
    code, *parts = value.split(":")
    number = int(code or 0)
    if number == 0:
      on.clear()
    elif number in FLAGS:
      on[FLAGS[number]] = True
    elif number in (4, 21):
      for name in OFF[24]:
        on.pop(name, None)
      style = "underdouble" if number == 21 else UNDERLINES.get(parts[0], "underline") if parts else "underline"
      if style:
        on[style] = True
    elif number in OFF:
      for name in OFF[number]:
        on.pop(name, None)
    elif number in (38, 48, 58):
      if parts and parts[0] == "2" and len(parts) > 4:  # 38:2:SPACE:R:G:B, with a color space, mostly empty.
        del parts[1]
      color = extended(parts if parts else values)
      if color is not None:
        on[{38: "fg", 48: "bg", 58: "sp"}[number]] = color
    elif number in (39, 49, 59):
      on.pop({39: "fg", 49: "bg", 59: "sp"}[number], None)
    elif 30 <= number <= 37 or 90 <= number <= 97:
      on["fg"] = palette(number - 30 if number < 90 else number - 82)
    elif 40 <= number <= 47 or 100 <= number <= 107:
      on["bg"] = palette(number - 40 if number < 100 else number - 92)
  return on
