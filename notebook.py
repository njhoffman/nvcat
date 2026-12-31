"""Jupyter notebooks as Markdown: the text of its cells, code in fences, and each code cell's output below it."""

import json
import re

MAX_BYTES = 50 * 1024 * 1024  # Of a notebook; most of a large one is its images, which are not shown.
OUTPUT_LINES = 50  # Of one output.
MAGICS = {"bash": "bash", "sh": "bash", "script": "bash", "html": "html", "javascript": "javascript", "js": "javascript", "svg": "xml",
          "latex": "latex", "markdown": "markdown", "sql": "sql", "r": "r", "ruby": "ruby", "perl": "perl"}


def markdown(path):
  """The Markdown of the notebook at path, or None when it is no notebook that this can read."""
  try:
    with open(path, "rb") as handle:
      data = handle.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
      return None
    notebook = json.loads(data)
    sheets = notebook.get("worksheets")  # Of nbformat 3.
    cells = notebook["cells"] if sheets is None else [cell for sheet in sheets for cell in sheet["cells"]]
    language = code_language(notebook.get("metadata") or {})
    blocks = [block for cell in cells for block in cell_blocks(cell, language)]
  except (ValueError, KeyError, TypeError, AttributeError, RecursionError):  # The document can be anything.
    return None
  return "\n\n".join(blocks) + "\n"


def code_language(metadata):
  name = (metadata.get("language_info") or {}).get("name") or (metadata.get("kernelspec") or {}).get("language") or "python"
  name = name.lower()
  if name.startswith("c++"):
    return "cpp"
  name = {"ipython": "python"}.get(name, name)
  return name if re.fullmatch(r"[\w+#.-]+", name) else ""


def joined(text):
  """A text, which a notebook has as one string or as a list of lines."""
  return text if isinstance(text, str) else "".join(text)


def cell_blocks(cell, language):
  kind = cell["cell_type"]
  source = joined(cell.get("source", cell.get("input", ""))).strip("\n")
  if kind == "markdown":
    return [closed(source)] if source.strip() else []
  if kind == "heading":
    return ["#" * int(cell.get("level", 1)) + " " + source.replace("\n", " ")]
  if kind != "code":
    return [fence(source)] if source.strip() else []
  magic = re.match(r"%%(\w+)", source)
  blocks = [fence(source, MAGICS.get(magic[1].lower(), language) if magic else language)] if source.strip() else []
  outputs = []  # (label, block) pairs; what a cell printed in pieces is one.
  for output in cell.get("outputs") or []:
    if output["output_type"] == "stream" and outputs and outputs[-1][0] == "stream":
      outputs[-1][1] += joined(output["text"])
    elif output["output_type"] == "stream":
      outputs.append(["stream", joined(output["text"])])
    else:
      outputs.append([None, output_block(output)])
  shown = [printed(text) if kind == "stream" else text for kind, text in outputs]
  shown = [text for text in shown if text]
  if shown:
    count = cell.get("execution_count", cell.get("prompt_number"))
    blocks += [f"*Out {count}:*" if isinstance(count, int) else "*Out:*", *shown]
  return blocks


def output_block(output):
  if output["output_type"] in ("error", "pyerr"):
    return printed("\n".join(output.get("traceback") or [f"{output.get('ename')}: {output.get('evalue')}"]))
  data = output.get("data")
  if data is None:  # nbformat 3 has them beside the type, under short names.
    names = {"png": "image/png", "jpeg": "image/jpeg", "svg": "image/svg+xml", "text": "text/plain", "html": "text/html", "latex": "text/latex"}
    data = {names[key]: value for key, value in output.items() if key in names}
  image = next((kind for kind in data if kind.startswith("image/")), None)
  if image:  # Its text is only the name of an object.
    return placeholder(image)
  if "text/markdown" in data:
    return closed(joined(data["text/markdown"]).strip("\n"))
  if "text/plain" in data:
    return printed(joined(data["text/plain"]))
  return placeholder(next(iter(data))) if data else ""


def closed(text):
  """Markdown with its last fence closed: a cell's ends with the cell."""
  opened = None
  for line in text.split("\n"):
    ticks = re.match(r" {0,3}(`{3,}|~{3,})(.*)", line)
    if ticks and not opened and not (ticks[1][0] == "`" and "`" in ticks[2]):
      opened = ticks[1]
    elif ticks and opened and ticks[1].startswith(opened) and not ticks[2].strip():
      opened = None
  return f"{text}\n{opened}" if opened else text


def placeholder(kind):
  return f"`[{kind}]`" if re.fullmatch(r"[\w.+/-]+", kind) else "`[output]`"


def printed(text):
  """What a program printed, as a terminal ends up showing it but without colors, cut after OUTPUT_LINES."""
  if "\x1b" in text:
    import ansi  # Only for such output.
    text = ansi.TOKEN.sub(lambda token: token[0] if token["back"] else b"", text.encode(errors="replace")).decode()
  lines = [line.rstrip("\r").rpartition("\r")[2] for line in text.strip("\n").split("\n")]
  if not any(lines):
    return ""
  more = len(lines) - OUTPUT_LINES
  if more <= 1:  # The note would take the line's place.
    return fence("\n".join(lines))
  return fence("\n".join(lines[:OUTPUT_LINES])) + f"\n\n*{more} more lines*"


def fence(text, language=""):
  ticks = "`" * max(3, 1 + max(map(len, re.findall(r"`+", text)), default=0))
  return f"{ticks}{language}\n{text}\n{ticks}"
