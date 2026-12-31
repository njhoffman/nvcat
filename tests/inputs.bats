#!/usr/bin/env bats
# Input files: Markdown extension aliases in any case, symbolic links, unreadable inputs, empty inputs, and
# a renderer that dies mid-render.

bats_require_minimum_version 1.5.0

setup() {
  ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  NVCAT=$ROOT/nvcat
  FIXTURES=$BATS_TEST_DIRNAME/fixtures
  HELPERS=$BATS_TEST_DIRNAME/helpers
}

# The filetype and engine nvcat used for a file, from --timings-json.
detected() {
  "$NVCAT" --paging=never --columns 60 --lines 3 --timings-json "$@" 2>&1 >/dev/null |
    python3 -c 'import json, sys; facts = json.loads(sys.stdin.read().splitlines()[-1]); print(facts["filetype"], facts["engine"])'
}

@test "every Markdown extension renders with render-markdown in lower, upper and mixed case" {
  extensions=$(python3 -c 'import json, sys; print(" ".join(next(e for e in json.load(open(sys.argv[1]))["filetypes"] if e["filetype"] == "markdown")["extensions"]))' "$ROOT/filetypes.json")
  [ -n "$extensions" ]
  for extension in $extensions; do
    upper=$(tr a-z A-Z <<<"$extension")
    mixed=$(tr a-z A-Z <<<"${extension:0:1}")${extension:1}
    for name in "doc.$extension" "DOC.$upper" "Doc.$mixed"; do
      cp "$FIXTURES/markdown/sample.md" "$BATS_TEST_TMPDIR/$name"
      result=$(detected "$BATS_TEST_TMPDIR/$name")
      [ "$result" = "markdown render-markdown" ] || { echo "$name: $result"; return 1; }
    done
  done
}

@test "uppercase extensions of other table filetypes are detected" {
  cp "$FIXTURES/kdl/config.kdl" "$BATS_TEST_TMPDIR/CONFIG.KDL"
  [ "$(detected "$BATS_TEST_TMPDIR/CONFIG.KDL" | cut -d' ' -f1)" = kdl ]
}

@test "a symbolic link is detected by its own name first" {
  ln -s "$FIXTURES/ebnf/grammar.ebnf" "$BATS_TEST_TMPDIR/grammar.md"
  [ "$(detected "$BATS_TEST_TMPDIR/grammar.md")" = "markdown render-markdown" ]
}

@test "a symbolic link without a known name is detected by its target" {
  # Neovim does not detect .ebnf, so only the table, applied to the target, finds it.
  ln -s "$FIXTURES/ebnf/grammar.ebnf" "$BATS_TEST_TMPDIR/grammar"
  [ "$(detected "$BATS_TEST_TMPDIR/grammar" | cut -d' ' -f1)" = ebnf ]
}

@test "a chain of symbolic links renders the final target" {
  ln -s "$FIXTURES/markdown/sample.md" "$BATS_TEST_TMPDIR/one.md"
  ln -s "$BATS_TEST_TMPDIR/one.md" "$BATS_TEST_TMPDIR/two"
  run --separate-stderr "$NVCAT" --paging=never --columns 60 "$BATS_TEST_TMPDIR/two"
  [ "$status" -eq 0 ]
  [[ $output == *'Title'* ]]
}

@test "unreadable inputs are named with the reason" {
  cd "$BATS_TEST_TMPDIR"
  ln -s nowhere.md broken.md
  ln -s loop-b loop-a
  ln -s loop-a loop-b
  mkdir directory.md
  for case in "missing.md:no such file" "broken.md:broken symbolic link to nowhere.md" \
              "loop-a:too many levels of symbolic links" "directory.md:not a regular file" \
              "~nosuchuser/x:no such file"; do
    run "$NVCAT" --paging=never --columns 60 "${case%%:*}"
    [ "$status" -eq 1 ]
    [ "$output" = "nvcat: ${case%%:*}: ${case#*:}" ] || { echo "$output"; return 1; }
  done
}

@test "a file without read permission is named" {
  [ "$(id -u)" -ne 0 ] || skip "root reads any file"
  printf '# x\n' > "$BATS_TEST_TMPDIR/secret.md"
  chmod 000 "$BATS_TEST_TMPDIR/secret.md"
  run "$NVCAT" --paging=never --columns 60 "$BATS_TEST_TMPDIR/secret.md"
  [ "$status" -eq 1 ]
  [ "$output" = "nvcat: $BATS_TEST_TMPDIR/secret.md: permission denied" ]
}

@test "empty inputs render as nothing in every mode" {
  : > "$BATS_TEST_TMPDIR/empty.kdl"
  : > "$BATS_TEST_TMPDIR/empty.md"
  for arguments in "$BATS_TEST_TMPDIR/empty.kdl" "--lines 5 $BATS_TEST_TMPDIR/empty.md" \
                   "--all $BATS_TEST_TMPDIR/empty.md"; do
    run --separate-stderr "$NVCAT" --paging=never --columns 60 $arguments
    [ "$status" -eq 0 ] && [ -z "$stderr" ] || { echo "$arguments: $status $stderr"; return 1; }
    [ -z "$(sed 's/\x1b\[[0-9;]*m//g' <<<"$output" | tr -d '[:space:]')" ]
  done
  run --separate-stderr bash -c "'$NVCAT' --paging=never --columns 60 - < /dev/null"
  [ "$status" -eq 0 ]
  [ -z "$(sed 's/\x1b\[[0-9;]*m//g' <<<"$output" | tr -d '[:space:]')" ]
}

@test "a Neovim killed mid-render is reported, not hung on" {
  before=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); from common import embedded_nvims; print(" ".join(map(str, sorted(embedded_nvims()))))' "$HELPERS")
  source "$HELPERS/slow_input.sh"
  slow_input "$BATS_TEST_TMPDIR/slow.md"
  "$NVCAT" --paging=never --columns 100 --lines 40 --timeout 60 "$BATS_TEST_TMPDIR/slow.md" \
    > /dev/null 2> "$BATS_TEST_TMPDIR/stderr" &
  pid=$!
  victim=
  for _ in $(seq 1 100); do
    victim=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); from common import embedded_nvims; before = set(map(int, sys.argv[2].split())); print(" ".join(map(str, embedded_nvims() - before)))' "$HELPERS" "$before")
    [ -n "$victim" ] && break
    sleep 0.05
  done
  [ -n "$victim" ]
  kill -9 $victim
  code=0
  wait "$pid" || code=$?
  [ "$code" -eq 1 ]
  grep -q '^nvcat: Neovim exited before completing the preview' "$BATS_TEST_TMPDIR/stderr"
}

@test "a byte that is not UTF-8 shows as itself and leaves the other characters alone; a latin1 file is still latin1" {
  cd "$BATS_TEST_TMPDIR"
  printf 'caf\xc3\xa9 \xe2\x9c\x93\nbad \xff byte\n\xf0\x9f\x98\x80 end\n' > mixed.txt
  run --separate-stderr "$NVCAT" -c --color never --columns 60 mixed.txt
  [ "$status" -eq 0 ]
  [ "$output" = $'café ✓\nbad <ff> byte\n😀 end' ] || { echo "$output"; return 1; }
  printf 'caf\xe9\nna\xefve\n' > latin.txt
  run --separate-stderr "$NVCAT" -c --color never --columns 60 latin.txt
  [ "$output" = $'café\nnaïve' ] || { echo "$output"; return 1; }
  # Markdown, with such a byte in a link's URL, which reaches nvcat apart from the text, and in a table.
  printf '# Caf\xc3\xa9 \xc3\xa9\xc3\xa9\n\n[link](http://x.com/\xe9y) \xff\n\n| \xc3\xa1 | b |\n|---|---|\n| \xfe | c |\n' > mixed.md
  run --separate-stderr "$NVCAT" -c --columns 60 --hyperlinks always mixed.md
  [ "$status" -eq 0 ]
  [ -z "$stderr" ] || { echo "$stderr"; return 1; }
  [[ $output == *Café* && $output == *'http://x.com/%E9y'* && $output == *'<ff>'* && $output == *'<fe>'* ]] || { echo "$output"; return 1; }
}

@test "a non-numeric fzf size variable is a usage error naming the variable" {
  for variable in FZF_PREVIEW_COLUMNS FZF_PREVIEW_LINES; do
    for value in abc -3 1.5 '10 x'; do
      run --separate-stderr env "$variable=$value" "$NVCAT" "$FIXTURES/markdown/sample.md"
      [ "$status" -eq 2 ] || { echo "$variable=$value: $status $stderr"; return 1; }
      [[ $stderr == *"$variable must be a whole number, got '$value'"* ]]
      [[ $stderr != *Traceback* ]]
    done
  done
}

@test "a terminal or fzf size outside the limits is fitted to them; a size asked for is refused" {
  file=$ROOT/tests/fixtures/just/justfile
  for size in 3 600; do
    COLUMNS=$size run "$NVCAT" --lines 2 "$file"
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    FZF_PREVIEW_COLUMNS=$size FZF_PREVIEW_LINES=2000 run "$NVCAT" "$file"
    [ "$status" -eq 0 ] || { echo "$output"; return 1; }
    run "$NVCAT" --columns "$size" --lines 2 "$file"
    [ "$status" -eq 1 ]
    [[ $output == *'Supported dimensions'* ]]
  done
}

@test "empty fzf size variables count as unset" {
  run --separate-stderr env FZF_PREVIEW_COLUMNS= FZF_PREVIEW_LINES= "$NVCAT" --columns 80 --paging=never \
    "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 0 ]
  [[ $output == *Title* ]]
}

@test "a modeline in stdin names its filetype, and --filetype overrides it" {
  [ "$(printf -- '-- vim: ft=lua\nlocal x = 1\n' | detected -)" = "lua treesitter" ]
  [ "$(printf 'local x = 1\n-- vim: ft=lua\n' | detected -)" = "lua treesitter" ]
  [ "$(printf -- '-- vim: ft=lua\nlocal x = 1\n' | detected --filetype markdown -)" = "markdown render-markdown" ]
  [ "$(printf '# Heading\n\ntext\n' | detected -)" = "markdown render-markdown" ]
  # A filetype Neovim cannot highlight is not taken from a modeline, and a syn= modeline means Vim's regex syntax.
  [ "$(printf '<!-- vim: ft=nosuchfiletype -->\n# Heading\n' | detected -)" = "markdown render-markdown" ]
  [ "$(printf -- '-- vim: syn=lua\nlocal x = 1\n' | detected -)" = "lua syntax" ]
}

@test "without a file, piped stdin is rendered as with -" {
  run --separate-stderr bash -c "printf '# Piped heading\n\ntext\n' | '$NVCAT' --paging=never --columns 60"
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [[ $output == *'Piped heading'* ]]
  run --separate-stderr bash -c "printf 'local piped = 1\n' | '$NVCAT' --paging=never --columns 60 --filetype lua"
  [ "$status" -eq 0 ]
  [[ $output == *'piped'* ]]
}

@test "a pipe the shell opened is read as stdin is, by a worker's client too" {
  [ "$(detected <(printf -- '-- vim: ft=lua\nlocal x = 1\n'))" = "lua treesitter" ]
  [ "$(detected <(printf '# Heading\n'))" = "markdown render-markdown" ]
  run "$NVCAT" --paging=never --color never --columns 60 <(printf '# Piped heading\n')
  [ "$status" -eq 0 ]
  [[ $output == *'Piped heading'* ]]
  run python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import nvcat_client
print([bool(nvcat_client.request_from(["--all", name])) for name in ("/dev/fd/63", "a.md")])' "$ROOT"
  [ "$output" = '[False, True]' ] || { echo "$output"; return 1; }
  run "$NVCAT" --follow <(echo text)
  [ "$status" -eq 1 ] && [ "$output" = 'nvcat: --follow needs a file, not a pipe' ]
}

@test "several files are printed in order, each as it is alone" {
  cd "$BATS_TEST_TMPDIR"
  printf '# One\n' >one.md
  printf 'key = 1\n' >two.toml
  printf '# Dash\n' >-dash.md
  { "$NVCAT" --columns 60 one.md; "$NVCAT" --columns 60 two.toml; "$NVCAT" --columns 60 -- -dash.md; } >alone
  "$NVCAT" --columns 60 -- one.md two.toml -dash.md | cmp - alone
  "$NVCAT" --columns 60 one.md two.toml ./-dash.md | cmp - alone
  "$NVCAT" one.md --columns 60 two.toml ./-dash.md | cmp - alone  # An option between files.
  run bash -c "printf 'piped\n' | '$NVCAT' --color never one.md - <(echo 'key = 1')"
  [ "$status" -eq 0 ]
  [[ ${lines[0]} == *One* && ${lines[1]} == piped* && ${lines[2]} == 'key = 1' ]] || { echo "$output"; return 1; }
}

@test "several files: one that fails does not stop the rest, and the exit status is 1" {
  cd "$BATS_TEST_TMPDIR"
  printf 'key = 1\n' >two.toml
  run --separate-stderr "$NVCAT" --color never two.toml missing.md two.toml
  [ "$status" -eq 1 ]
  [ "$output" = $'key = 1\nkey = 1' ]
  [ "$stderr" = 'nvcat: missing.md: no such file' ]
}

@test "several files are printed without color, with an external pager, with -c and in a pipe; --follow takes one" {
  cd "$BATS_TEST_TMPDIR"
  seq 200 | sed 's/^/key = /' >long.toml
  for flags in '--color never' '--color never --pager less' '-c --color never'; do
    run timeout 20 script -qec "'$NVCAT' $flags long.toml long.toml" /dev/null </dev/null
    [ "$status" -eq 0 ]
    [ "$(grep -c '^key = 200' <<<"$output")" -eq 2 ]
  done
  run timeout 20 script -qec "'$NVCAT' -p --pager less long.toml long.toml" /dev/null </dev/null
  [ "$status" -eq 1 ] && [[ $output == *'only the nvim pager, in color, pages several files'* ]]
  "$NVCAT" -p --color never long.toml long.toml >out  # Not a terminal: printed.
  [ "$(wc -l <out)" -eq 400 ]
  run "$NVCAT" -p --lines 5 long.toml long.toml
  [ "$status" -eq 1 ] && [[ $output == *'remove --lines'* ]]
  run "$NVCAT" --follow long.toml long.toml
  [ "$status" -eq 2 ] && [[ $output == *'--follow takes one file'* ]]
}

@test "several files: a line with its name before each on a terminal and in fzf, none in a pipe" {
  cd "$BATS_TEST_TMPDIR"
  printf 'key = 1\n' >one.toml
  printf 'key = 2\n' >$'two\e[31m.toml'
  run timeout 20 script -qec "stty cols 40; '$NVCAT' -c --color never one.toml missing.md two*.toml" /dev/null </dev/null
  [ "$status" -eq 1 ]
  output=${output//$'\r'/}
  [ "$(grep -v '^nvcat:' <<<"$output")" = "── one.toml ────────────────────────────
key = 1

── two?[31m.toml ───────────────────────
key = 2" ] || { echo "$output"; return 1; }
  [[ $output == *'nvcat: missing.md: no such file'* ]]
  # They fit the screen: printed without -c too.
  run timeout 20 script -qec "stty cols 40 rows 24; '$NVCAT' one.toml one.toml" /dev/null </dev/null
  [ "$status" -eq 0 ] && [ "$(grep -c 'one.toml' <<<"$output")" -eq 2 ]
  [[ $output != *$'\e[?1049h'* ]]
  FZF_PREVIEW_COLUMNS=40 run "$NVCAT" --all --color never one.toml one.toml
  [ "$(grep -c '^── one.toml ─' <<<"$output")" -eq 2 ]
  run "$NVCAT" --color never one.toml one.toml
  [ "$output" = $'key = 1\nkey = 1' ]
}

@test "several files: a closed pipe and a signal stop the rest" {
  cd "$BATS_TEST_TMPDIR"
  printf 'key = 1\n' >two.toml
  mapfile -t many < <(printf 'two.toml\n%.0s' {1..60})
  start=$SECONDS
  "$NVCAT" "${many[@]}" | head -1 >/dev/null
  [ $((SECONDS - start)) -lt 4 ]
  "$NVCAT" "${many[@]}" >out 2>/dev/null &
  pid=$!
  for _ in $(seq 1 200); do [ -s out ] && break; sleep 0.05; done  # Before its first line, Python may not have started.
  kill -TERM "$pid"
  result=0
  wait "$pid" || result=$?
  [ "$result" -eq 130 ]
  lines=$(wc -l <out)
  sleep 0.5
  [ "$(wc -l <out)" -eq "$lines" ]
  [ "$lines" -lt 60 ]
}

@test "a signal right after nvcat starts a process for a file, a pager or piped input stops that process too" {
  run timeout 30 python3 - "$ROOT" <<'PY'
import os, signal, sys, time, types
sys.path.insert(0, sys.argv[1])
import nvcat_cli
signal.signal(signal.SIGTERM, nvcat_cli.cancel)
fork, children = os.fork, []
def interrupted():
  child = fork()
  if child:
    children.append(child)
    os.kill(os.getpid(), signal.SIGTERM)  # Before the caller has the PID.
  return child
os.fork = interrupted
args = types.SimpleNamespace(files=[], filetype=None, timings=False)
def streamed():
  with nvcat_cli.appending(os.pipe()[0], os.devnull, None):
    pass
for start in (lambda: nvcat_cli.each_file(args, [("a", __file__ if "__file__" in globals() else sys.argv[1], None)]),
              lambda: nvcat_cli.edit_loop(args, {"editor": "true", "nvim": "nvim"}, ["a"]), streamed):
  try:
    if start() is None:  # The child, which would render.
      time.sleep(20)
      os._exit(0)
  except nvcat_cli.Cancelled:
    if not children:
      os._exit(130)
  try:
    os.kill(children[-1], 0)
    print("left running")
    os.kill(children[-1], signal.SIGKILL)
  except ProcessLookupError:
    print("stopped")
  children.clear()
PY
  [ "$output" = $'stopped\nstopped\nstopped' ] || { echo "$output"; return 1; }
}

@test "without a file on a terminal, a usage error names what is missing" {
  run script -qec "'$NVCAT' --paging=never" /dev/null
  [ "$status" -ne 0 ]
  [[ $output == *'nvcat: error: a file is required (or pipe the input into nvcat)'* ]]
}

@test "--check needs no file alongside other options" {
  run "$NVCAT" --check --nvim "$(command -v nvim)"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [[ $output == *'nvim '* ]]
}

@test "a generated regex filetype is detected and highlighted with its syntax file" {
  run detected "$FIXTURES/sed/strip.sed"
  [ "$output" = "sed syntax" ]
  run "$NVCAT" --paging=never --columns 60 --all "$FIXTURES/sed/strip.sed"
  [ "$status" -eq 0 ]
  [[ $output == *$'\e['* ]]
}

@test "--filetypes lists both tables in match order without a file" {
  run --separate-stderr "$NVCAT" --filetypes
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "${lines[0]}" = $'markdown\tfiletypes.json\t*.md *.markdown *.mdown *.mdwn *.mkd *.mkdn *.mdx *.qmd *.rmd *.smd\t' ]
  [[ $output == *$'\nconf\tfiletypes.json\t*.conf '*$'\t*.rules\n'* ]]
  [[ $output == *$'\njust\tfiletypes.json\t*.just justfile .justfile\t\n'* ]]
  [[ $output == *$'\nsed\tregex\t*.sed\t\n'* ]]
  # Filetypes only content detection gives come last, with no globs of their own.
  [[ $output == *$'\ncweb\tregex\t\t*.w\n'* ]]
  [[ $output == *$'\nprogress\tregex\t\t*.w *.i\n'* ]]
  [ "$(grep -n $'^cweb\t' <<<"$output" | cut -d: -f1)" -gt "$(grep -n $'^conf\t' <<<"$output" | cut -d: -f1)" ]
  # One line per filetype: nanorc's names and extensions are separate entries in the table.
  [ "$(grep -c $'^nanorc\t' <<<"$output")" -eq 1 ]
  [[ $(grep $'^nanorc\t' <<<"$output") == *'*/etc/nanorc'*'*.nanorc'* ]]
  [ "$(grep -c $'^auto\t' <<<"$output")" -eq 0 ]
  expected=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import filetypes
print(len(filetypes.accepted() - {"markdown"} | {"markdown"}))' "$ROOT")
  [ "${#lines[@]}" -eq "$expected" ]
  while IFS=$'\t' read -r filetype table globs detected; do
    [ -n "$filetype" ] && [ -n "$globs$detected" ] || { echo "bad line: $filetype"; return 1; }
    [[ $table == filetypes.json || $table == regex ]] || { echo "bad table: $table"; return 1; }
  done <<<"$output"
}

@test "--filetype auto renders the filetype Neovim detects by content" {
  run detected --filetype auto "$FIXTURES/auto/report.w"
  [ "$output" = "progress syntax" ]
  run detected --filetype auto "$FIXTURES/auto/.cshrc"
  [ "$output" = "csh syntax" ]
}

@test "--filetype auto hands a filetype outside nvcat's tables to bat without a notice" {
  run --separate-stderr "$NVCAT" --paging=never --columns 60 --all --filetype auto "$FIXTURES/auto/shape.idl"
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$output" = "$(bat --color=always --paging=never --style=plain --terminal-width=60 -- "$FIXTURES/auto/shape.idl")" ]
  run --separate-stderr "$NVCAT" --paging=never --columns 60 --all --filetype auto --fallback=none "$FIXTURES/auto/shape.idl"
  [ "$status" -ne 0 ]
  [[ $stderr == *"Neovim detected idl, which nvcat does not render with --filetype auto"* ]]
}

@test "--filetype any renders whatever Neovim can highlight, and hands the rest to bat" {
  run detected --filetype any "$FIXTURES/auto/shape.idl"
  [[ $output == "idl "* ]]
  run detected --filetype any "$FIXTURES/markdown/sample.md"
  [ "$output" = "markdown render-markdown" ]
  printf 'def f():\n  return 1\n' >"$BATS_TEST_TMPDIR/a.py"
  run detected --filetype any "$BATS_TEST_TMPDIR/a.py"
  [[ $output == "python "* ]]
  # a modeline decides here too
  printf '# vim: ft=python\n' >"$BATS_TEST_TMPDIR/modeline.unknown"
  run detected --filetype any "$BATS_TEST_TMPDIR/modeline.unknown"
  [[ $output == "python "* ]]
  # types bat colors better
  for name in a.csv a.tsv a.jsx .gitignore .gitconfig; do
    printf 'x\n' >"$BATS_TEST_TMPDIR/$name"
    run "$NVCAT" --all --filetype any --fallback=none "$BATS_TEST_TMPDIR/$name"
    [ "$status" -eq 1 ] || { echo "$name: rendered"; return 1; }
  done
  printf 'hello\n' >"$BATS_TEST_TMPDIR/a.unknown"
  run --separate-stderr "$NVCAT" --paging=never --columns 60 --all --filetype any --color=never "$BATS_TEST_TMPDIR/a.unknown"
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
  [ "$output" = hello ]
  run --separate-stderr "$NVCAT" --all --filetype any --fallback=none "$BATS_TEST_TMPDIR/a.unknown"
  [ "$status" -eq 1 ]
  [[ $stderr == *"does not render with --filetype any"* ]]
}

@test "without --filetype, content-detected files render with whatever Neovim detects" {
  run detected "$FIXTURES/auto/shape.idl"
  [[ $output == "idl "* ]]
}

@test "files bat claims use Neovim's detection, not a generated glob" {
  printf 'golang.org/x/text v0.3.0 h1:abc=\n' > "$BATS_TEST_TMPDIR/go.sum"
  run detected "$BATS_TEST_TMPDIR/go.sum"
  [[ $output == "gosum "* ]]
}

@test "--filetypes survives a closed pipe" {
  run bash -c '"$1" --filetypes | head -1' _ "$NVCAT"
  [ "$status" -eq 0 ]
  [ "$output" = $'markdown\tfiletypes.json\t*.md *.markdown *.mdown *.mdwn *.mkd *.mkdn *.mdx *.qmd *.rmd *.smd\t' ]
}
