#!/usr/bin/env bats
# What is shown besides the document, and in which colors: --highlight-line, --number, background, color_depth; the plugins
# of NVIM_APPNAME, and the sandbox setting.

bats_require_minimum_version 1.5.0

setup() {
  ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  NVCAT=$ROOT/nvcat
  unset FZF_PREVIEW_COLUMNS FZF_PREVIEW_LINES NVIM NVIM_APPNAME COLORFGBG NVCAT_BACKGROUND NVCAT_COLOR_DEPTH NVCAT_SANDBOX
  cd "$BATS_TEST_TMPDIR"
  seq -f 'line %g' 1 60 > lines.txt
}

plain() {
  sed 's/\x1b\[[0-9;:]*m//g; s/ *$//'
}

@test "--highlight-line puts the line in the middle of a viewport, or as near as the ends allow, and marks it alone" {
  for case in "30 28" "1 1" "2 1" "59 56" "60 56"; do
    read -r line first <<<"$case"
    "$NVCAT" --columns 40 --lines 5 --highlight-line "$line" lines.txt > out
    [ "$(plain < out)" = "$(seq -f 'line %g' "$first" $((first + 4)))" ] || { echo "$case"; plain < out; return 1; }
    [ "$(grep -c '48;2' out)" -eq 1 ]
    grep '48;2' out | plain | grep -qx "line $line"
  done
}

@test "--highlight-line with --start-line, in the complete document, and past the end" {
  "$NVCAT" --columns 40 --lines 5 --start-line 30 --highlight-line 31 lines.txt > out
  [ "$(plain < out | head -1)" = "line 30" ]
  grep '48;2' out | plain | grep -qx "line 31"
  "$NVCAT" --paging=never --columns 40 --highlight-line 3 lines.txt > out
  [ "$(wc -l < out)" -eq 60 ]
  [ "$(grep '48;2' out | plain)" = "line 3" ]
  run "$NVCAT" --columns 40 --lines 5 --highlight-line 61 lines.txt
  [ "$status" -eq 1 ]
  [[ $output == *'exceeds document length (60)'* ]]
  run "$NVCAT" --highlight-line 3 lines.txt lines.txt
  [ "$status" -eq 2 ]
}

@test "in Markdown the highlighted line is in the middle of what is drawn, whatever rows the rendering adds" {
  { seq -f 'para %g
' 1 12; printf '| a | b |\n|---|---|\n| 1 | TARGET |\n\n'; seq -f 'after %g
' 1 20; } > table.md
  line=$(grep -n TARGET table.md | cut -d: -f1)
  "$NVCAT" --color=never --columns 40 --lines 11 --highlight-line "$line" table.md > out
  [ "$(wc -l < out)" -eq 11 ]
  row=$(grep -n TARGET out | cut -d: -f1)
  [ "$row" -ge 5 ] && [ "$row" -le 7 ] || { cat out; return 1; }
}

@test "--number: source lines, blank on wrapped and rendered rows; the same in every page of a long file" {
  printf '# Title\n\n%s\n\n| a |\n|---|\n| 1 |\n' "$(printf 'word %.0s' $(seq 1 12))" > doc.md
  "$NVCAT" --color=never --paging=never -n --columns 40 doc.md > out
  [ "$(grep -oE '^ +[0-9]+' out | tr -d ' \n')" = 1234567 ] || { cat out; return 1; }
  [ "$(wc -l < out)" -gt 8 ]
  seq -f 'local x = %g' 1 700 > long.lua
  "$NVCAT" --color=never --paging=never --number --columns 40 long.lua | tr -s ' ' > out
  [ "$(sed 's/^ //' out)" = "$(for i in $(seq 1 700); do echo "$i local x = $i"; done)" ] || { head -3 out; return 1; }
}

@test "the bat fallback has the numbers and the line in the middle too" {
  { command cat lines.txt; yes filler | head -c 11000000; } > big.txt
  "$NVCAT" --color=never --columns 40 --lines 5 --number --highlight-line 30 big.txt 2>/dev/null > out
  [ "$(wc -l < out)" -eq 5 ]
  [[ $(sed -n 3p out) == *30*'line 30'* ]] || { cat out; return 1; }
}

@test "the pager opens at --highlight-line, and --number shows absolute numbers" {
  export NVCAT_NERD_FONT=0
  PAGER_FIRST=' 40 line 40' PAGER_ABSENT='line 1 ' PAGER_STEPS='[["q", null]]' TERM=xterm-256color \
    timeout 60 python3 "$BATS_TEST_DIRNAME/helpers/pager_session.py" steps lines.txt --paging=always --highlight-line 40 -n
}

@test "background: light and dark default colors, by the key, COLORFGBG, or what the terminal answers" {
  export NVCAT_CONFIG=/nonexistent
  dark=$("$NVCAT" --lines 1 --columns 20 lines.txt)
  light=$(NVCAT_BACKGROUND=light "$NVCAT" --lines 1 --columns 20 lines.txt)
  [ "$dark" != "$light" ]
  [ "$(COLORFGBG='0;15' "$NVCAT" --lines 1 --columns 20 lines.txt)" = "$light" ]
  [ "$(COLORFGBG='15;0' "$NVCAT" --lines 1 --columns 20 lines.txt)" = "$dark" ]
  [ "$(COLORFGBG='0;15' NVCAT_BACKGROUND=dark "$NVCAT" --lines 1 --columns 20 lines.txt)" = "$dark" ]
  # A terminal that answers with white, with black, and only the second question.
  for answer in "ffff/ffff/ffff $light" "0000/0000/0000 $dark" "none $dark"; do
    run timeout 30 python3 - "$NVCAT" "${answer%% *}" <<'PY'
import os, pty, sys, time
nvcat, answer = sys.argv[1:]
pid, terminal = pty.fork()
if pid == 0:
  os.execvp(nvcat, [nvcat, "--lines", "1", "--columns", "20", "lines.txt"])
output, asked = b"", False
while True:
  try:
    data = os.read(terminal, 4096)
  except OSError:
    break
  if not data:
    break
  output += data
  if not asked and b"\x1b[c" in output:
    asked = True
    if answer != "none":
      os.write(terminal, b"\x1b]11;rgb:" + answer.encode() + b"\x1b\\")
    os.write(terminal, b"\x1b[?62;c")
os.waitpid(pid, 0)
assert asked
print(output.split(b"\x1b[c")[1].decode().replace("\r\n", ""), end="")
PY
    [ "$output" = "${answer#* }" ] || { printf '%s: %q\n' "${answer%% *}" "$output"; return 1; }
  done
  run env NVCAT_BACKGROUND=pink "$NVCAT" lines.txt
  [[ $output == *"background: 'pink' is not auto, dark or light"* ]]
}

@test "color_depth 256 and 16 write no 24-bit color, in Neovim's output and in bat's" {
  printf '# Head\n\n> quote `code` [link](https://example.com)\n\n```lua\nlocal x = "s"\n```\n' > doc.md
  for width in 40 11; do
    NVCAT_COLOR_DEPTH=256 "$NVCAT" --paging=never --columns $width doc.md > out 2>/dev/null
    ! grep -qE '[34]8;2;|58:2' out
    grep -q '38;5;' out
    NVCAT_COLOR_DEPTH=16 "$NVCAT" --paging=never --columns $width doc.md > out 2>/dev/null
    ! grep -qE '[34]8;[25];|58:2' out
    grep -qE '\[0?;?[0-9;]*(3|9)[0-7]' out
  done
  python3 - "$ROOT" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from nvcat_cli import color_code
assert color_code(0xff0000, "24bit", 38) == "38;2;255;0;0"
assert color_code(0xff0000, "256", 48) == "48;5;196"
assert [color_code(c, "16", 38) for c in (0x000000, 0xff0000, 0xffffff)] == ["30", "91", "97"]
assert [color_code(c, "16", 48) for c in (0x000000, 0xff0000)] == ["40", "101"]
PY
}

@test "R Markdown, Quarto and MDX files render as Markdown, their fences in the language's colors" {
  for name in a.qmd a.Rmd a.mdx; do
    printf '# Head\n\n**bold**\n\n```{lua}\nlocal function f() return "s" end\n```\n' > $name
    "$NVCAT" --paging=never --columns 40 --timings-json $name 2> timings > out
    grep -q '"engine": "render-markdown"' timings
    ! plain < out | grep -q '\*\*'
    [ "$(grep 'function' out | grep -o '38;2;[0-9;]*' | sort -u | wc -l)" -ge 3 ]
    [ "$("$ROOT/nvcat-dispatch" --print $name)" = markdown ]
  done
}

@test "NVIM_APPNAME's plugins and parsers come before nvim's, which fill the gaps" {
  unset NVCAT_RENDER_MARKDOWN NVCAT_ICONS NVCAT_PARSER_DIR  # tests/nvim-versions can be run with these set.
  export XDG_DATA_HOME=$PWD/data
  mkdir -p data/lazyvim/lazy/render-markdown.nvim data/nvim/lazy/render-markdown.nvim data/nvim/lazy/mini.icons data/lazyvim/site/parser
  run python3 - "$ROOT" <<'PY'
import os, sys
sys.path.insert(0, sys.argv[1])
os.environ["NVCAT_CONFIG"] = "/nonexistent"
import config
for name in (None, "lazyvim"):
  if name:
    os.environ["NVIM_APPNAME"] = name
  settings = config.load()[0]
  print(*(str(settings[key]).split("/data/")[1] for key in ("render_markdown", "icons", "parser_dir")))
PY
  [ "${lines[0]}" = "nvim/lazy/render-markdown.nvim nvim/lazy/mini.icons nvim/site" ]
  [ "${lines[1]}" = "lazyvim/lazy/render-markdown.nvim nvim/lazy/mini.icons lazyvim/site" ]
}

@test "without Landlock nvcat refuses, says how to go on, and --check fails; sandbox = optional warns and renders" {
  cat > without.py <<'PY'
import sys
root, *arguments = sys.argv[1:]
sys.path.insert(0, root)
import readonly
def unavailable(*_):
  raise OSError(38, "no Landlock")
readonly.landlock_abi = readonly.restrict_writes = unavailable
import nvcat_cli
sys.argv = ["nvcat", *arguments]
nvcat_cli.command()
PY
  run python3 without.py "$ROOT" --lines 1 lines.txt
  [ "$status" -eq 1 ]
  [[ $output == *'has no Landlock'*'sandbox = "optional"'* ]]
  run python3 without.py "$ROOT" --check
  [ "$status" -eq 1 ]
  export NVCAT_SANDBOX=optional
  run --separate-stderr python3 without.py "$ROOT" --lines 1 lines.txt
  [ "$status" -eq 0 ]
  [[ $output == *'line 1'* && $stderr == *'without the write sandbox'* ]]
  run python3 without.py "$ROOT" --check
  [ "$status" -eq 0 ]
}

@test "a render has no network and cannot signal other processes; the write sandbox alone leaves both" {
  sleep 60 &
  victim=$!
  run python3 - "$ROOT" "$victim" <<'PY'
import os, signal, socket, sys, tempfile
sys.path.insert(0, sys.argv[1])
from readonly import landlock_abi, restrict_writes
abi = landlock_abi()
server = socket.create_server(("127.0.0.1", 0))
def attempt(isolated):
  if os.fork() == 0:
    restrict_writes(tempfile.gettempdir(), isolated)
    result = []
    for action in (lambda: socket.create_connection(server.getsockname(), 2).close(), lambda: os.kill(int(sys.argv[2]), 0)):
      try:
        action()
        result.append("yes")
      except PermissionError:
        result.append("no")
    print(isolated, *result, flush=True)
    os._exit(0)
  os.wait()
attempt(False)
attempt(True)
print("expected", "no" if abi >= 4 else "yes", "no" if abi >= 6 else "yes")
PY
  kill "$victim"
  [ "${lines[0]}" = "False yes yes" ] || { echo "$output"; return 1; }
  [ "${lines[1]#True }" = "${lines[2]#expected }" ] || { echo "$output"; return 1; }
}

@test "the worker serves the line switches: the same bytes as without it" {
  export NVCAT_WORKER_DIR=$PWD/worker FZF_PREVIEW_COLUMNS=60 FZF_PREVIEW_LINES=9
  mkdir -m 700 worker
  cases=("--highlight-line 30" "--start-line 12 -n" "--highlight-line=3 --number" "" "--start-line 5 --highlight-line 7")
  for i in "${!cases[@]}"; do
    # shellcheck disable=SC2086
    NVCAT_WORKER=0 "$NVCAT" ${cases[i]} lines.txt > "alone$i"
  done
  NVCAT_WORKER=1 "$NVCAT" lines.txt > /dev/null
  for _ in $(seq 1 200); do [ -S worker/worker.socket ] && break; sleep 0.02; done
  for i in "${!cases[@]}"; do
    # shellcheck disable=SC2086
    NVCAT_WORKER=1 "$NVCAT" ${cases[i]} lines.txt | cmp - "alone$i" || { echo "${cases[i]}"; return 1; }
  done
  served=$(python3 - <<'PY'
import json, socket
for message in ('{"stats": true}', '{"quit": true}'):
  connection = socket.socket(socket.AF_UNIX)
  connection.connect("worker/worker.socket")
  connection.sendall(message.encode() + b"\n")
  if "stats" in message:
    print(json.loads(connection.makefile().read())["previews"])
PY
)
  [ "$served" -eq "${#cases[@]}" ]
}

@test "the terminal is asked for its background once, also for several files, and not without color or with keys typed ahead" {
  export NVCAT_CONFIG=/nonexistent
  printf 'a\n' > a.txt
  # An input that stays open: its end would arrive as a typed Ctrl-D.
  questions() { timeout 30 script -qec "$1" /dev/null < <(sleep 5) | grep -o ']11;?' | wc -l; }
  [ "$(questions "'$NVCAT' -c a.txt a.txt a.txt")" -eq 1 ]
  [ "$(questions "'$NVCAT' -c --color never a.txt a.txt")" -eq 0 ]
  # What was typed is there for what reads the terminal next.
  run bash -c "printf 'typed\n' | timeout 30 script -qec \"sleep 0.5; '$NVCAT' -c a.txt; read -r line; echo got=\\\$line\" /dev/null"
  [[ $output == *got=typed* && $output != *']11;?'* ]] || { echo "$output"; return 1; }
}
