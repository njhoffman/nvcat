#!/usr/bin/python3
"""Checks of help-format v1 for tests/help.bats: help_check.py CHECK. Prints what is wrong, one line each, and exits 1
when anything is; prints nothing and exits 0 otherwise."""

import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

import completions  # noqa: E402
import nvcat_help  # noqa: E402
import nvcat_spec as spec  # noqa: E402

ORDER = ["Usage", "Description", "Commands", "Arguments", "Switches", "Environment", "Files", "Examples", "See also"]
problems = []


def problem(text):
  problems.append(text)


def helps(columns=80, topics=True):
  """(name, arguments, program, text) of every help: each program's, each command's and each topic's."""
  environ = {"COLUMNS": str(columns), "NO_COLOR": "1"}
  with open(os.devnull, "w") as nowhere:
    for program in spec.PROGRAMS.values():
      yield program.name, ["--help"], program.name, nvcat_help.render(["--help"], program.name, environ, nowhere)
      for command in program.commands:
        yield (f"{program.name} {command.name}", [command.name, "--help"], program.name,
               nvcat_help.render([command.name, "--help"], program.name, environ, nowhere))
    if topics:
      for word in spec.topics():
        yield f"nvcat {word}", ["help", word], "nvcat", nvcat_help.render(["help", word], "nvcat", environ, nowhere)


def is_topic(name):
  return name.startswith("nvcat ") and spec.NVCAT.command(name.split(" ", 1)[1]) is None


def sections(text):
  """{heading: [body lines]} in order, line 1 under None."""
  result, current = {None: []}, None
  for line in text.rstrip("\n").split("\n"):
    if re.fullmatch(r"[A-Z][a-z ]*:", line):
      current = line[:-1]
      result[current] = []
    elif line.startswith("Run "):
      current = None
    elif line:
      result[current].append(line)
  return result


def switch_entry(text, form):
  """fzf-tab-preview's switch_entry: the Switches entry whose first column has form among its comma-separated
  forms, with the lines under it."""
  entry, inside, on = [], False, False
  for line in text.split("\n"):
    if re.match(r"[^ \t].*:$", line):
      inside, on = line.startswith("Switches:"), False
      continue
    if not inside:
      continue
    if re.match(r"  [^ ]", line):
      first = re.split(r"  +", line[2:])[0]
      on = any(re.sub(r"[= ].*", "", part) == form for part in first.split(", "))
    if not line:
      on = False
    if on:
      entry.append(line)
  return entry


def layout():
  for columns in (80, 60, 100):
    for name, _, program, text in helps(columns):
      lines = text.rstrip("\n").split("\n")
      first = lines[0]
      match = re.fullmatch(rf"{re.escape(name)} - (.+)", first)
      if not match:
        problem(f"{name}: line 1 is not NAME - summary: {first!r}")
      elif len(match[1]) > 70 or match[1].endswith("."):
        problem(f"{name}: summary over 70 characters or ending in a period: {match[1]!r}")
      if lines[1] != "":
        problem(f"{name}: no blank line after line 1")
      headings = [line[:-1] for line in lines if re.fullmatch(r"[A-Z][a-z ]*:", line)]
      if headings != sorted(headings, key=ORDER.index) or "Usage" not in headings:
        problem(f"{name}: sections out of order or without Usage: {headings}")
      if is_topic(name) and not {"Usage", "Description", "Examples"} <= set(headings):
        problem(f"{name}: a topic page without Usage, Description and Examples: {headings}")
      for index, line in enumerate(lines[2:], 2):
        example = re.match(r"  \S", line) and line in sections(text).get("Examples", [])
        if len(line) > columns and not example:  # An example's command line cannot wrap.
          problem(f"{name} at {columns}: line over the width: {line!r}")
        heading = re.fullmatch(r"[A-Z][a-z ]*:", line)
        if heading and lines[index - 1] != "":
          problem(f"{name}: no blank line before {line}")
        if line and not heading and not line.startswith("  ") and not line.startswith("Run "):
          problem(f"{name}: a body line not indented 2: {line!r}")
        if line == "" and lines[index - 1] == "":
          problem(f"{name}: two blank lines")
      parts = sections(text)
      for line in parts["Usage"]:
        if not line.startswith(f"  {program}"):
          problem(f"{name}: a usage line that does not start with the command: {line!r}")
      examples = [line for line in parts.get("Examples", []) if re.match(r"  \S", line)]
      if not 1 <= len(examples) <= 5 or (len(examples) < 2 and len(parts["Usage"]) > 1):
        problem(f"{name}: {len(examples)} examples")
      for line in parts.get("Examples", []):
        if not re.match(r"  \S|      \S", line):
          problem(f"{name}: an example line at the wrong indent: {line!r}")
      # A wrapped description continues in its column.
      for heading in ("Switches", "Arguments", "Commands", "Environment", "Files"):
        body = parts.get(heading, [])
        columns_used = {len(re.match(r"  \S.*?  +", line)[0]) for line in body if re.match(r"  \S.*?  +\S", line)
                        and not line.startswith("  Global switches")}
        for line in body:
          if line.startswith("   ") and len(line) - len(line.lstrip()) not in columns_used:
            problem(f"{name}: a wrapped line outside the description column: {line!r}")
      if name in spec.PROGRAMS and spec.PROGRAMS[name].commands:
        if lines[-1] != f"Run {name} COMMAND --help for details.":
          problem(f"{name}: does not end with the Run line")
      elif " " in name and not is_topic(name) and parts.get("Switches", [""])[-1] != f"  Global switches: {program} --help":
        problem(f"{name}: Switches does not end with the Global switches line")


def switches():
  """The parser accepts exactly the switches the help lists, and the examples use only those."""
  accepted = set(spec.parser()._option_string_actions) | set(nvcat_help.HELP_FLAGS)
  listed = {form for switch in spec.NVCAT.switches for form in switch.forms}
  if accepted != listed:
    problem(f"parser and help differ: accepted only {sorted(accepted - listed)}, listed only {sorted(listed - accepted)}")
  for name, _, program, text in helps():
    takes = {form for switch in spec.PROGRAMS[program].switches for form in switch.forms}
    command = spec.PROGRAMS[program].command(name.split(" ")[1]) if " " in name else None
    if command:
      takes |= {form for switch in command.switches for form in switch.forms}
    for form in {form for switch in spec.PROGRAMS[program].switches for form in switch.forms}:
      entry = switch_entry(text, form) if " " not in name else []
      if " " not in name and not entry:
        problem(f"{name}: fzf-tab finds no entry for {form}")
    for line in sections(text).get("Examples", []):
      if re.match(r"  \S", line) and line.split()[0] == program:
        for word in re.findall(r"(?<!\S)(--?[a-zA-Z][\w-]*)", re.split(r" [|>] ", line)[0]):
          if word not in takes:
            problem(f"{name}: example uses {word}, which {program} does not take")


def values():
  """Each value switch's help names exactly the values its completion offers, in bash, zsh and fish; and argparse
  allows exactly those where it checks them. Each command's arguments are the operands completion offers."""
  scripts = {shell: completions.script(shell) for shell in completions.SHELLS}
  with open(os.devnull, "w") as nowhere:
    text = nvcat_help.render(["--help"], "nvcat", {"COLUMNS": "100", "NO_COLOR": "1"}, nowhere)
  parser = spec.parser()
  for switch in spec.NVCAT.switches:
    if not switch.value:
      continue
    entry = " ".join(line.strip() for line in switch_entry(text, switch.forms[0]))
    tail = re.search(r"\(([^()]*)\)$", entry)
    named = []
    if tail and not tail[1].startswith("default:"):
      named = [word for word in tail[1].split(";")[0].split(", ") if not word.isupper()]
    if named != switch.words:
      problem(f"{switch.forms[0]}: help names {named}, the spec {switch.words}")
    zsh = re.search(rf"{completions.function_name(switch)}\(\) {{\n  local ret=1\n(  local -a values=\((.*)\))?",
                    scripts["zsh"])
    offered = [item.split(":")[0] for item in shlex.split(zsh[2] or "")] if zsh else None
    if offered != named:
      problem(f"{switch.forms[0]}: zsh offers {offered}, help names {named}")
    case = re.search(rf"\n    {re.escape('|'.join(switch.forms))}\)\n(.*?);;", scripts["bash"], re.S)
    bash = re.search(r"compgen -W [\"']([^\"'$]*)", case[1]) if case else None
    bash_words = bash[1].split() if bash else []
    if bash_words != named:
      problem(f"{switch.forms[0]}: bash offers {bash_words}, help names {named}")
    if not switch.optional:
      long = next(form[2:] for form in switch.forms if form.startswith("--"))
      fish = re.findall(rf"^complete -c nvcat -l {long} -x -a (?!'\()(\S+)", scripts["fish"], re.M)
      if [word.strip("'") for word in fish] != named:
        problem(f"{switch.forms[0]}: fish offers {fish}, help names {named}")
    action = parser._option_string_actions[switch.flags[0]]
    if action.choices is not None and list(action.choices) != named:
      problem(f"{switch.forms[0]}: argparse allows {list(action.choices)}, help names {named}")
  for command in spec.NVCAT.commands:
    if command is spec.HELP_COMMAND:
      if not re.search(r"_nvcat_operand_help\(\) {\n  local ret=1\n  _nvcat_commands && ret=0\n", scripts["zsh"]):
        problem("help: zsh does not offer the commands")
      if any(completions.TOPICS not in scripts[shell] for shell in completions.SHELLS):
        problem("help: bash or fish does not offer the topics")
      continue
    with open(os.devnull, "w") as nowhere:
      body = sections(nvcat_help.render([command.name, "--help"], "nvcat", {"NO_COLOR": "1"}, nowhere))["Arguments"]
    listed = [line.split()[0] for line in body if re.match(r"  \S", line)]
    zsh = re.search(rf"_nvcat_operand_{command.name}\(\) {{\n  local -a operands=\((.*)\)", scripts["zsh"])
    offered = [item.split(":")[0] for item in shlex.split(zsh[1])] if zsh else None
    if offered != listed:
      problem(f"{command.name}: zsh offers {offered}, help lists {listed}")
    if f"-W '{' '.join(listed)}'" not in scripts["bash"]:
      problem(f"{command.name}: bash does not offer {listed}")
  summaries = re.search(r"_nvcat_commands\(\) {\n  local -a commands=\((.*)\)", scripts["zsh"])[1]
  for command in spec.NVCAT.commands:
    if f"'{command.name}:{command.summary}'" not in summaries:
      problem(f"zsh does not describe {command.name} with its summary")


def manpages():
  for name, program in spec.PROGRAMS.items():
    page = nvcat_help.manpage(name)
    for switch in program.switches:
      for form in switch.forms:
        if f"\\fB{nvcat_help.roff(form)}\\fR" not in page:
          problem(f"{name}(1) lacks {form}")
    for command in program.commands:
      if f".SS {command.name}" not in page:
        problem(f"{name}(1) lacks the command {command.name}")
    try:
      result = subprocess.run(["groff", "-man", "-Tutf8", "-ww", "-z"], input=page, capture_output=True, text=True,
                              check=False)
    except FileNotFoundError:
      continue
    if result.returncode or result.stderr:
      problem(f"{name}(1): groff: {result.stderr.strip()}")


def topics():
  """Completion data: every literal word completion offers has a description and a topic page; every filetype of
  the tables a page; VALUE_TOPICS has no word nothing takes; --list agrees with the pages; every example of every
  help is a whole command starting with its program, quoted so that it splits as typed."""
  offered = {}
  for switch in spec.NVCAT.switches:
    for word, text in switch.values:
      if word in switch.words:
        offered.setdefault(word, []).append(switch.forms[-1])
        if not text:
          problem(f"{switch.forms[-1]} {word}: no description for completion")
  for command in spec.NVCAT.commands:
    if not command.summary:
      problem(f"{command.name}: no summary")
    for word, text in command.operands:
      offered.setdefault(word, []).append(command.name)
      if not text:
        problem(f"{command.name} {word}: no description for completion")
  for program in spec.PROGRAMS.values():
    for switch in program.switches + [switch for command in program.commands for switch in command.switches]:
      if not switch.summary:
        problem(f"{switch.forms[0]}: no summary for completion")
  every = spec.topics()
  for word, takers in offered.items():
    if word not in every:
      problem(f"{word} ({', '.join(takers)}): no topic page")
  for word in set(spec.VALUE_TOPICS) - set(offered):
    problem(f"VALUE_TOPICS has {word}, which nothing takes")
  import filetypes
  for name in filetypes.listing():
    if name not in every or "filetype" not in every[name].kinds:
      problem(f"filetype {name}: no topic page")
  listed = nvcat_help.topic_list().rstrip("\n").split("\n")
  if [line.split("\t")[0] for line in listed] != list(every):
    problem("help --list does not list the topics in order")
  for line in listed:
    word, kinds, summary = line.split("\t")
    if summary != every[word].summary or not kinds or set(kinds.split(",")) - {"value", "filetype"}:
      problem(f"help --list: {line!r}")
  for name, _, program, text in helps():
    for line in sections(text).get("Examples", []):
      if not re.match(r"  \S", line):
        continue
      if line.split()[0] != program:
        problem(f"{name}: an example that does not start with {program}: {line!r}")
      try:
        shlex.split(line)
      except ValueError as error:
        problem(f"{name}: an example that does not split as typed ({error}): {line!r}")


CHECKS = {"layout": layout, "switches": switches, "values": values, "manpages": manpages, "topics": topics}

if __name__ == "__main__":
  CHECKS[sys.argv[1]]()
  for line in problems:
    print(line)
  sys.exit(1 if problems else 0)
