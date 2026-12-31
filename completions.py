"""Shell completion scripts for `nvcat completion SHELL`, generated from nvcat_spec.py: the commands with their
summaries, the switches with their descriptions and values, and the operands, for nvcat and nvcat-dispatch.
Imported only for that command, which keeps it out of every other start."""

import shlex

import nvcat_spec as spec

SHELLS = [name for name, _ in spec.SHELLS]
FILETYPES = "nvcat --filetypes 2>/dev/null | cut -f1"  # Asked for when completing: the tables are per machine.
# The help topics with their summaries (nvcat help --list: word, kinds, summary), also asked for when completing.
TOPICS = "nvcat help --list 2>/dev/null"
TOPIC_WORDS = TOPICS + " | cut -f1"
TAB = "\\t"  # awk's tab, between a word and its description for fish.


def topic_pairs(kind, separator):
  """A command printing the topics of kind (value or filetype; None: all) as word, separator, summary."""
  condition = f"$2 ~ /(^|,){kind}(,|$)/ " if kind else ""
  return TOPICS + f" | awk -F '\\t' '{condition}{{ print $1 \"{separator}\" $3 }}'"


def script(shell):
  return {"bash": bash, "zsh": zsh, "fish": fish}[shell]()


def value_switches(program):
  return [switch for switch in program.switches if switch.value]


def function_name(switch):
  return "_nvcat_value_" + switch.forms[-1].lstrip("-").replace("-", "_")


def described(switch):
  """(word, description) of the values completion offers by name: the switch's literal values, as help lists them."""
  return [(word, text) for word, text in switch.values if word in switch.words]


# bash

def bash():
  nvcat, dispatch = spec.NVCAT, spec.DISPATCH
  cases = []
  for switch in value_switches(nvcat):
    words = " ".join(switch.words)
    if switch.complete == "filetype":
      body = f'mapfile -t COMPREPLY < <(compgen -W "{words} $({FILETYPES})" -- "$cur")'
    elif switch.complete == "command":
      body = f"mapfile -t COMPREPLY < <(compgen -W '{words}' -- \"$cur\"; compgen -c -- \"$cur\")"
    elif words:
      body = f"mapfile -t COMPREPLY < <(compgen -W '{words}' -- \"$cur\")"
    else:
      body = ":"  # A number: nothing to offer, and not a file either.
    # A value that may be left out comes only after =; after a space, the word is a file.
    condition = "((equals))" if switch.optional else "true"
    cases.append(f"    {'|'.join(switch.forms)})\n      if {condition}; then\n        {body}\n        return\n      fi\n"
                 "      ;;")
  switches = " ".join(form + ("=" if switch.optional and form.startswith("--") else "")
                      for switch in nvcat.switches for form in switch.forms)
  commands = " ".join(name for command in nvcat.commands for name in [command.name, *command.aliases])
  operand_cases = []
  for command in nvcat.commands:
    if command is spec.HELP_COMMAND:
      continue
    words = " ".join(word for word, _ in command.operands)
    operand_cases.append(f"      {'|'.join([command.name, *command.aliases])})\n"
                         f"        ((COMP_CWORD == 2)) && mapfile -t COMPREPLY < <(compgen -W '{words}' -- \"$cur\")\n"
                         "        return\n        ;;")
  names = " ".join(command.name for command in nvcat.commands)
  operand_cases.append(f"      help)\n        ((COMP_CWORD == 2)) && mapfile -t COMPREPLY < <(compgen -W \"{names} $({TOPIC_WORDS})\" -- "
                       "\"$cur\")\n        return\n        ;;")
  dispatch_switches = " ".join(form for switch in dispatch.switches for form in switch.forms)
  newline = "\n"
  return f'''# bash completion for nvcat and nvcat-dispatch, generated from nvcat_spec.py. Load with:
# source <(nvcat completion bash)
_nvcat() {{
  local cur=${{COMP_WORDS[COMP_CWORD]}} prev=${{COMP_WORDS[COMP_CWORD-1]}} equals=0
  # --switch=value: bash splits the word at the =.
  if [[ $cur == = ]]; then
    cur= equals=1
  elif [[ $prev == = ]]; then
    prev=${{COMP_WORDS[COMP_CWORD-2]}} equals=1
  fi
  COMPREPLY=()
  if ((COMP_CWORD >= 2)) && [[ $cur != -* ]]; then
    case ${{COMP_WORDS[1]}} in
{newline.join(operand_cases)}
    esac
  fi
  case $prev in
{newline.join(cases)}
  esac
  if [[ $cur == -* ]]; then
    mapfile -t COMPREPLY < <(compgen -W '{switches}' -- "$cur")
    [[ ${{COMPREPLY[*]}} == *= ]] && compopt -o nospace 2>/dev/null
    return
  fi
  compopt -o filenames 2>/dev/null
  mapfile -t COMPREPLY < <(compgen -f -- "$cur")
  if ((COMP_CWORD == 1)); then
    local command
    for command in {commands}; do
      [[ $command == "$cur"* ]] && COMPREPLY+=("$command")
    done
  fi
}}

_nvcat_dispatch() {{
  local cur=${{COMP_WORDS[COMP_CWORD]}}
  COMPREPLY=()
  if [[ $cur == -* ]]; then
    mapfile -t COMPREPLY < <(compgen -W '{dispatch_switches} --' -- "$cur")
    return
  fi
  compopt -o filenames 2>/dev/null
  mapfile -t COMPREPLY < <(compgen -f -- "$cur")
}}
complete -F _nvcat nvcat
complete -F _nvcat_dispatch nvcat-dispatch
'''


# zsh

def zsh_text(text):
  """Text for inside a single-quoted _arguments spec's [description]."""
  return text.replace("\\", "\\\\").replace("'", "'\\''").replace("[", "\\[").replace("]", "\\]").replace(":", "\\:")


def zsh_word(word, text=""):
  """A single-quoted _describe entry, word:description."""
  entry = word.replace(":", "\\:") + (f":{text}" if text else "")
  return "'" + entry.replace("'", "'\\''") + "'"


def zsh_describe(tag, description, pairs):
  entries = " ".join(zsh_word(word, text) for word, text in pairs)
  return [f"  local -a {tag}=({entries})", f"  _describe -t {tag} {shlex.quote(description)} {tag}"]


def zsh_value_function(switch):
  lines = [f"{function_name(switch)}() {{", "  local ret=1"]
  pairs = described(switch)
  if pairs:
    entries = " ".join(zsh_word(word, text) for word, text in pairs)
    lines += [f"  local -a values=({entries})",
              f"  _describe -t values {shlex.quote(switch.value.lower())} values && ret=0"]
  if switch.complete == "filetype":
    lines += ['  local -a filetypes=(${(f)"$(' + topic_pairs("filetype", ":") + ')"})',
              "  _describe -t filetypes filetype filetypes && ret=0"]
  elif switch.complete == "command":
    lines.append("  _command_names -e && ret=0")
  elif switch.complete == "number" and not pairs:
    lines.append(f"  _message -e values {shlex.quote(switch.value)}")
  lines += ["  return ret", "}"]
  return lines


def zsh_specs(program):
  """_arguments specs of program's switches: the short and long forms of one switch exclude each other, and so do
  the switches of one argparse group; help and version exclude everything."""
  groups = {}
  for switch in program.switches:
    if switch.group:
      groups.setdefault(switch.group, []).extend(switch.forms)
  specs = []
  for switch in program.switches:
    if switch is spec.HELP or "--version" in switch.forms:
      exclusion = "(- *)"
    else:
      excluded = list(dict.fromkeys(groups.get(switch.group, []) + switch.forms))
      exclusion = f"({' '.join(excluded)})" if len(excluded) > 1 else ""
    description = zsh_text(switch.summary)
    for form in switch.forms:
      if not switch.value:
        specs.append(f"'{exclusion}{form}[{description}]'")
        continue
      long = form.startswith("--")
      if switch.optional:
        name = f"{form}=-" if long else f"{form}-"
      else:
        name = f"{form}=" if long else f"{form}+"
      specs.append(f"'{exclusion}{name}[{description}]:{switch.value.lower()}:{function_name(switch)}'")
  return specs


def zsh():
  nvcat, dispatch = spec.NVCAT, spec.DISPATCH
  functions = []
  for switch in value_switches(nvcat):
    functions += [*zsh_value_function(switch), ""]
  functions += ["_nvcat_commands() {",
                *zsh_describe("commands", "command", [(command.name, command.summary) for command in nvcat.commands]),
                "}", "",
                "_nvcat_first() {", "  local ret=1", "  _nvcat_commands && ret=0", "  _files && ret=0", "  return ret",
                "}", ""]
  sub_cases = []
  for command in nvcat.commands:
    name = command.name.replace("-", "_")
    if command is spec.HELP_COMMAND:
      functions += ["_nvcat_command_help() {",
                    f"  _arguments -s -S {' '.join(zsh_specs(command))} '1: :_nvcat_operand_help'", "}", "",
                    "# A command, or a topic: the values switches and commands take, then the filetypes.",
                    "_nvcat_operand_help() {", "  local ret=1", "  _nvcat_commands && ret=0",
                    "  # One nvcat help --list: word, kinds and summary, tab-separated.",
                    "  local line",
                    "  local -a values filetypes fields",
                    '  for line in ${(f)"$(' + TOPICS + ')"}; do',
                    "    fields=(\"${(@ps:\\t:)line}\")",
                    "    [[ ,$fields[2], == *,value,* ]] && values+=(\"${fields[1]//:/\\\\:}:$fields[3]\")",
                    "    [[ ,$fields[2], == *,filetype,* ]] && filetypes+=(\"${fields[1]//:/\\\\:}:$fields[3]\")",
                    "  done",
                    "  _describe -t values 'value topic' values && ret=0",
                    "  _describe -t filetypes 'filetype topic' filetypes && ret=0", "  return ret", "}", ""]
      sub_cases.append("      help) _nvcat_command help; return ;;")
      continue
    functions += [f"_nvcat_command_{name}() {{",
                  f"  _arguments -s -S {' '.join(zsh_specs(command))} '1: :_nvcat_operand_{name}'", "}", "",
                  f"_nvcat_operand_{name}() {{", *zsh_describe("operands", "argument", command.operands), "}", ""]
    sub_cases.append(f"      {'|'.join([command.name, *command.aliases])}) _nvcat_command {name}; return ;;")
  specs = " \\\n    ".join(zsh_specs(nvcat))
  dispatch_specs = " \\\n    ".join(zsh_specs(dispatch))
  newline = "\n"
  return f'''#compdef nvcat nvcat-dispatch
# zsh completion for nvcat and nvcat-dispatch, generated from nvcat_spec.py. Load with:
# source <(nvcat completion zsh), or save as _nvcat in a directory on $fpath.
{newline.join(functions)}
# A command's arguments, in a context of its own (nvcat-COMMAND), as git's subcommands have.
_nvcat_command() {{
  local curcontext="${{curcontext%:*:*}}:nvcat-$1:"
  shift words
  (( CURRENT-- ))
  _nvcat_command_$1
}}

_nvcat_dispatch() {{
  _arguments -s -S \\
    {dispatch_specs} \\
    '1:file:_files'
}}

_nvcat() {{
  if [[ $service == nvcat-dispatch ]]; then
    _nvcat_dispatch
    return
  fi
  if (( CURRENT > 2 )); then
    case ${{words[2]}} in
{newline.join(sub_cases)}
    esac
  fi
  _arguments -s -S \\
    {specs} \\
    '1: :_nvcat_first' \\
    '*:file:_files'
}}

if [[ ${{funcstack[1]}} == _nvcat ]]; then
  _nvcat "$@"
elif (( $+functions[compdef] )); then
  compdef _nvcat nvcat nvcat-dispatch
fi
'''


# fish

def fish_quote(text):
  return shlex.quote(text) if text else "''"


def fish_lines(program):
  name = program.name
  lines = []
  for switch in program.switches:
    parts = [f"complete -c {name}"]
    parts += [f"-s {form[1:]}" for form in switch.forms if not form.startswith("--")]
    parts += [f"-l {form[2:]}" for form in switch.forms if form.startswith("--")]
    if switch.value and not switch.optional:
      parts.append("-x")
    parts += ["-d", fish_quote(switch.summary)]
    line = " ".join(parts)
    if switch.value and switch.optional:
      # Without -x or -r, fish offers the values after = only: after a space the word is a file. The switch's own line
      # comes last, as fish describes the switch with the last one.
      long = next(form[2:] for form in switch.forms if form.startswith("--"))
      lines += [f"complete -c {name} -l {long} -f -a {fish_quote(word)}" + (f" -d {fish_quote(text)}" if text else "")
                for word, text in described(switch)]
    lines.append(line)
    if not switch.value or switch.optional:
      continue
    long = next(form[2:] for form in switch.forms if form.startswith("--"))
    for word, text in described(switch):
      lines.append(f"complete -c {name} -l {long} -x -a {fish_quote(word)}" + (f" -d {fish_quote(text)}" if text else ""))
    if switch.complete == "filetype":
      lines.append(f"complete -c {name} -l {long} -x -a {fish_quote('(' + topic_pairs('filetype', TAB) + ')')}")
    elif switch.complete == "command":
      lines.append(f"complete -c {name} -l {long} -x -a '(__fish_complete_command)'")
  return lines


def fish():
  nvcat = spec.NVCAT
  first = "'test (count (commandline -opc)) -eq 1'"
  lines = ["# fish completion for nvcat and nvcat-dispatch, generated from nvcat_spec.py. Load with:",
           "# nvcat completion fish | source, or save as ~/.config/fish/completions/nvcat.fish (and nvcat-dispatch.fish)"]
  for command in nvcat.commands:
    lines.append(f"complete -c nvcat -n {first} -a {command.name} -d {fish_quote(command.summary)}")
    names = " ".join([command.name, *command.aliases])
    condition = f"'test (count (commandline -opc)) -eq 2; and contains -- (commandline -opc)[2] {names}'"
    if command is spec.HELP_COMMAND:
      for other in nvcat.commands:
        lines.append(f"complete -c nvcat -n {condition} -f -a {other.name} -d {fish_quote(other.summary)}")
      lines.append(f"complete -c nvcat -n {condition} -f -a {fish_quote('(' + topic_pairs(None, TAB) + ')')}")
      for switch in command.switches:
        parts = [f"complete -c nvcat -n {condition}"]
        parts += [f"-s {form[1:]}" for form in switch.forms if not form.startswith("--")]
        parts += [f"-l {form[2:]}" for form in switch.forms if form.startswith("--")]
        lines.append(" ".join(parts + ["-d", fish_quote(switch.summary)]))
      continue
    for word, text in command.operands:
      lines.append(f"complete -c nvcat -n {condition} -f -a {fish_quote(word)} -d {fish_quote(text)}")
  lines += fish_lines(nvcat) + fish_lines(spec.DISPATCH)
  return "\n".join(lines) + "\n"
