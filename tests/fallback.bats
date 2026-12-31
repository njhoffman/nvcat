#!/usr/bin/env bats
# --budget and --fallback: complete output that takes too long goes to bat instead of failing.

bats_require_minimum_version 1.5.0

setup() {
  ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  NVCAT=$ROOT/nvcat
  FIXTURES=$BATS_TEST_DIRNAME/fixtures
}

@test "over budget, Markdown falls back to bat with a notice" {
  run --separate-stderr "$NVCAT" --paging=never --columns 80 --budget 0.000001 "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 0 ]
  [[ $stderr == *'showing bat output instead'* ]]
  [[ $output == *'Title'* ]]
  [[ $output == *$'\e['* ]]
}

@test "the fallback output matches bat's Markdown rendering" {
  run --separate-stderr "$NVCAT" --paging=never --columns 80 --budget 0.000001 "$FIXTURES/markdown/sample.md"
  expected=$(bat --color=always --paging=never --style=plain --terminal-width=80 --language=markdown -- \
    "$FIXTURES/markdown/sample.md")
  [ "$output" = "$expected" ]
}

@test "non-Markdown filetypes fall back to bat without forcing Markdown" {
  run --separate-stderr "$NVCAT" --paging=never --columns 80 --budget 0.000001 --filetype kdl -- \
    "$FIXTURES/kdl/config.kdl"
  [ "$status" -eq 0 ]
  expected=$(bat --color=always --paging=never --style=plain --terminal-width=80 -- "$FIXTURES/kdl/config.kdl")
  [ "$output" = "$expected" ]
}

@test "--fallback=none reports the budget error" {
  run "$NVCAT" --paging=never --columns 80 --budget 0.000001 --fallback=none "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 1 ]
  [[ $output == *'longer than the budget'* ]]
}

@test "the budget does not apply to viewports" {
  run --separate-stderr "$NVCAT" --paging=never --columns 80 --lines 5 --budget 0.000001 \
    "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
}

@test "--budget 0 disables the budget" {
  run --separate-stderr "$NVCAT" --paging=never --columns 80 --budget 0 "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 0 ]
  [ -z "$stderr" ]
}

@test "stdin of another filetype than Markdown falls back as that, unless bat does not know it" {
  printf -- '-- vim: ft=lua\nlocal x = 1\n' >"$BATS_TEST_TMPDIR/lua"
  lua=$(bat --color=always --paging=never --style=plain --decorations=always --strip-ansi=always --language=lua "$BATS_TEST_TMPDIR/lua")
  run --separate-stderr bash -c "'$NVCAT' --paging=never --color always --columns 80 --all --budget 0.000001 - < '$BATS_TEST_TMPDIR/lua'"
  [ "$status" -eq 0 ]
  [ "$output" = "$lua" ] || { printf '%q\n' "$output" "$lua"; return 1; }
  run --separate-stderr bash -c "'$NVCAT' --paging=never --color never --all --budget 0.000001 --filetype nosuchft - < '$BATS_TEST_TMPDIR/lua'"
  [ "$status" -eq 0 ]
  [ "$output" = $'-- vim: ft=lua\nlocal x = 1' ]
}

@test "stdin falls back too" {
  run --separate-stderr bash -c "'$NVCAT' --paging=never --columns 80 --budget 0.000001 - < '$FIXTURES/markdown/sample.md'"
  [ "$status" -eq 0 ]
  [[ $output == *'Title'* ]]
}

@test "fallback output is paged like a normal render" {
  # The stub pager marks its output on stdout: Landlock lets it write only in the run directory.
  NVCAT_PAGER="sh -c 'echo ==PAGED==; cat'" run --separate-stderr \
    "$NVCAT" --paging=always --columns 80 --budget 0.000001 "$FIXTURES/markdown/sample.md"
  [ "${lines[0]}" = ==PAGED== ]
  [[ $output == *'Title'* ]]
}

@test "a large table renders in full within the default budget or falls back, never errors" {
  table=$BATS_TEST_TMPDIR/table.md
  { echo '| a | b | c | d |'; echo '|---|---|---|---|'
    for i in $(seq 1 1500); do echo "| \`f$i\` | \`.e$i\`, 1 pattern | \`p\` |  |"; done; } > "$table"
  run --separate-stderr "$NVCAT" --paging=never --columns 120 "$table"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -ge 1500 ]
}

hanging_nvim() {
  printf '#!/bin/sh\nexec sleep 30\n' > "$BATS_TEST_TMPDIR/nvim"
  chmod +x "$BATS_TEST_TMPDIR/nvim"
  echo "$BATS_TEST_TMPDIR/nvim"
}

big_markdown() {
  # Just over 10 MiB: the heading, then filler lines.
  { echo '# Big'; yes 'filler line of text' | head -c $((10 * 1024 * 1024 + 4096)); echo; echo 'LAST'; } > "$1"
}

@test "a timeout falls back to bat for complete output" {
  run --separate-stderr "$NVCAT" --nvim "$(hanging_nvim)" --timeout 1 --paging=never --columns 80 \
    "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 0 ]
  [[ $stderr == *'1 s timeout (--timeout)'*'showing bat output instead'* ]]
  [[ $output == *'Title'* ]]
}

@test "a timeout falls back to bat for a viewport, cut to the viewport" {
  run --separate-stderr "$NVCAT" --nvim "$(hanging_nvim)" --timeout 1 --paging=never --columns 80 \
    --lines 3 --start-line 2 "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 0 ]
  expected=$(bat --color=always --paging=never --style=plain --terminal-width=80 --language=markdown \
    --line-range=2:4 -- "$FIXTURES/markdown/sample.md")
  [ "$output" = "$expected" ]
}

@test "fzf previews fall back on a timeout too" {
  run --separate-stderr env FZF_PREVIEW_COLUMNS=60 FZF_PREVIEW_LINES=4 \
    "$NVCAT" --nvim "$(hanging_nvim)" --timeout 1 "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -le 4 ]
  [[ $output == *'Title'* ]]
}

@test "--fallback=none reports the timeout and the flag" {
  run "$NVCAT" --nvim "$(hanging_nvim)" --timeout 1 --fallback=none --paging=never --columns 80 \
    "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 1 ]
  [[ $output == 'nvcat: Neovim did not answer within the 1 s timeout (--timeout)'* ]]
}

# A render-markdown that raises where it would draw: options whose callback fails, as a bug in the plugin does.
failing_plugin() {
  cp -rL "$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import config; print(config.load()[0]["render_markdown"])' "$ROOT")" \
    "$BATS_TEST_TMPDIR/plugin"
  cat >> "$BATS_TEST_TMPDIR/plugin/plugin/render-markdown.lua" <<'LUA'
require("render-markdown.core.ui").update = function()
  vim.schedule(function() error("the plugin broke") end)
end
LUA
  export NVCAT_RENDER_MARKDOWN=$BATS_TEST_TMPDIR/plugin
}

@test "an error in render-markdown goes to the fallback at once and is named, without waiting for a limit" {
  failing_plugin
  for mode in --all "--lines 10"; do
    # Limits far over the test's own: only the error can end the wait.
    run --separate-stderr timeout 40 "$NVCAT" --paging=never --columns 80 --budget 300 --timeout 300 $mode "$FIXTURES/markdown/sample.md"
    [ "$status" -eq 0 ] || { echo "$mode: $status $stderr"; return 1; }
    [[ $stderr == *'the plugin broke; showing bat output instead'* ]] || { echo "$stderr"; return 1; }
    [[ $output == *Title* ]]
  done
  run timeout 40 "$NVCAT" --paging=never --columns 80 --budget 300 --timeout 300 --fallback=none "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 1 ]
  [[ $output == *'the plugin broke' ]]
}

@test "input over 10 MiB falls back to bat without starting Neovim" {
  big_markdown "$BATS_TEST_TMPDIR/big.md"
  run --separate-stderr "$NVCAT" --nvim "$(hanging_nvim)" --paging=never --columns 80 "$BATS_TEST_TMPDIR/big.md"
  [ "$status" -eq 0 ]
  [[ $stderr == *'over the 10 MiB limit; showing bat output instead'* ]]
  [[ $output == *'Big'* ]]
  [[ $(tail -n 1 <<<"$output") == *'LAST'* ]]
}

@test "stdin over 10 MiB reaches bat in full" {
  big_markdown "$BATS_TEST_TMPDIR/big.md"
  run --separate-stderr bash -c "'$NVCAT' --paging=never --columns 80 - < '$BATS_TEST_TMPDIR/big.md'"
  [ "$status" -eq 0 ]
  [[ $(tail -n 1 <<<"$output") == *'LAST'* ]]
}

@test "endless input over 10 MiB: its first lines come at once, and all stops with the reader" {
  start=$SECONDS
  # Not run: it would wait for the end. head closes the pipe, which has to reach yes through bat and nvcat.
  timeout 20 bash -c "yes 'line of an endless log' | '$NVCAT' --color=never --paging=never --columns 80 --filetype text - 2>/dev/null | head -2" > "$BATS_TEST_TMPDIR/out"
  [ "$(cat "$BATS_TEST_TMPDIR/out")" = $'line of an endless log\nline of an endless log' ]
  [ $((SECONDS - start)) -lt 15 ]
}

@test "quitting the pager does not wait for input that is still to come" {
  cat > "$BATS_TEST_TMPDIR/run" <<SH
stty rows 10 cols 80
"$NVCAT" --color=never --columns 80 --filetype text - 2>/dev/null < <(yes SHOWN | head -c 11000000; exec sleep 25)
echo "rc=\$?"
SH
  start=$SECONDS
  run bash -c "{ sleep 3; printf q; } | timeout 20 script -qec 'bash $BATS_TEST_TMPDIR/run' /dev/null"
  [[ $output == *SHOWN* && $output == *rc=0* ]] || { tail -c 300 <<<"$output"; return 1; }
  [ $((SECONDS - start)) -lt 18 ]
}

@test "bat's output comes in chunks: nothing is lost, or split, between them" {
  python3 - > "$BATS_TEST_TMPDIR/big.txt" <<'PY'
for number in range(250000):
  print(number, "é\u009b\x07 äöü", "x" * (number % 60))
print("y" * 300000 + "\x07END", end="")
PY
  "$NVCAT" --color=never --paging=never --columns 500 --filetype text "$BATS_TEST_TMPDIR/big.txt" 2>/dev/null > "$BATS_TEST_TMPDIR/out"
  # Not the lines themselves: bat's --strip-ansi leaves an odd letter of a sequence behind by itself.
  python3 - "$ROOT" "$BATS_TEST_TMPDIR/out" "$BATS_TEST_TMPDIR/big.txt" <<'PY'
import subprocess, sys
sys.path.insert(0, sys.argv[1])
import nvcat_cli
output = open(sys.argv[2], "rb").read()
whole = subprocess.run(["bat", "--color=never", "--paging=never", "--style=plain", "--terminal-width=500", "--strip-ansi=always",
                        "--decorations=always", "--language=text", "--", sys.argv[3]], capture_output=True).stdout
assert output == nvcat_cli.UNSAFE_PLAIN.sub(b"", whole)
assert len(output) > 10_000_000 and output.rstrip().endswith(b"yEND") and output.count(b"\n") >= 250000
PY
}

@test "bat's output shows invisible and right-to-left controls as a replacement character, and keeps joiners" {
  printf 'a\u202eb\u2066c\u200bd \U1F469\u200d\U1F4BB\0\n' > "$BATS_TEST_TMPDIR/bidi.txt"
  big_markdown "$BATS_TEST_TMPDIR/big.md"
  printf '\na\u202eb\u2066c\u200bd \U1F469\u200d\U1F4BB\n' >> "$BATS_TEST_TMPDIR/big.md"
  expected=$(printf 'a\ufffdb\ufffdc\ufffdd \U1F469\u200d\U1F4BB')
  for color in always never; do
    run --separate-stderr "$NVCAT" --color=$color --paging=never --columns 80 "$BATS_TEST_TMPDIR/big.md"
    [[ $output == *"$expected"* ]] || { tail -c 300 <<<"$output"; return 1; }
  done
  tr -d '\0' < "$BATS_TEST_TMPDIR/bidi.txt" > "$BATS_TEST_TMPDIR/bidi.nvcattest"
  run env NVCAT=/nonexistent "$ROOT/nvcat-dispatch" "$BATS_TEST_TMPDIR/bidi.nvcattest"
  [[ $output == *"$expected"* ]] || { echo "$output"; return 1; }
}

@test "a width that Neovim cannot draw goes to bat at once" {
  seq -f 'word%g word word word' 1 3 > "$BATS_TEST_TMPDIR/narrow.md"
  for width in 10 11; do
    run --separate-stderr timeout 4 "$NVCAT" --color=never --paging=never --columns $width "$BATS_TEST_TMPDIR/narrow.md"
    [ "$status" -eq 0 ]
    [[ $stderr == *"Neovim cannot draw $width columns"* ]]
    [[ $output == *word3* ]]
  done
  run --separate-stderr "$NVCAT" --color=never --paging=never --columns 12 "$BATS_TEST_TMPDIR/narrow.md"
  [ -z "$stderr" ]
}

@test "input over 10 MiB in a viewport shows only the viewport" {
  big_markdown "$BATS_TEST_TMPDIR/big.md"
  run --separate-stderr "$NVCAT" --paging=never --columns 80 --lines 2 "$BATS_TEST_TMPDIR/big.md"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
}

@test "--fallback=none rejects input over 10 MiB by size" {
  big_markdown "$BATS_TEST_TMPDIR/big.md"
  run "$NVCAT" --fallback=none --paging=never --columns 80 "$BATS_TEST_TMPDIR/big.md"
  [ "$status" -eq 1 ]
  [[ $output == 'nvcat: input is 10.0 MiB, over the 10 MiB limit' ]]
}

@test "the row limit names --lines and falls back" {
  rows=$BATS_TEST_TMPDIR/rows.md
  # Few source lines that wrap to over 1000 rows, so the limit trips on the first frame.
  for i in $(seq 1 50); do printf 'word%.0s ' $(seq 1 1600); echo; echo; done > "$rows"
  run --separate-stderr "$NVCAT" --paging=never --columns 80 --budget 0 "$rows"
  [ "$status" -eq 0 ]
  [[ $stderr == *'exceeds 1000 screen rows (--lines renders a viewport)'* ]]
}

@test "complete output measures a long document only as far as the row limit" {
  seq 1 1500 | sed 's/$/ text\n/' > "$BATS_TEST_TMPDIR/long.md"
  run python3 - "$ROOT" "$BATS_TEST_TMPDIR/long.md" <<'PY'
import os, shutil, sys, tempfile
sys.path.insert(0, sys.argv[1])
import nvcat_cli
nvim = os.environ.get("NVCAT_NVIM") or shutil.which("nvim")
with tempfile.TemporaryDirectory(dir="/tmp") as temporary:
  renderer = nvcat_cli.Renderer(nvim, nvcat_cli.find_paths(), temporary, 60, 40, 30)
  limits, request = [], renderer.request
  def spy(method, *arguments):
    if "nvcat.info" in str(arguments):
      limits.append(arguments[1])
    return request(method, *arguments)
  renderer.request = spy
  try:
    renderer.render(sys.argv[2], 60, 40, 1, True, {"filetype": "markdown", "lang": "markdown"})
  except nvcat_cli.TooLarge as error:
    print(error, limits)
  finally:
    renderer.close()
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = 'complete output exceeds 1000 screen rows (--lines renders a viewport) [[1001]]' ] || { echo "$output"; return 1; }
}

@test "closing Neovim does not wait for it, busy or idle" {
  run python3 - "$ROOT" <<'PY'
import os, shutil, sys, tempfile, time
sys.path.insert(0, sys.argv[1])
import nvcat_cli
nvim = os.environ.get("NVCAT_NVIM") or shutil.which("nvim")
for busy in (True, False):
  with tempfile.TemporaryDirectory(dir="/tmp") as temporary:
    renderer = nvcat_cli.Renderer(nvim, nvcat_cli.find_paths(), temporary, 60, 20, 8)
    if busy:
      renderer.timeout = 0.2
      try:
        renderer.request("nvim_exec_lua", "local t = vim.uv.hrtime() while vim.uv.hrtime() - t < 5e9 do end", [])
      except nvcat_cli.TimedOut:
        print("timed out")
    renderer.close()
    print(renderer.process.returncode, renderer.timings.phases["close"] < 900)
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = $'timed out\n-9 True\n-9 True' ] || { echo "$output"; return 1; }
}

@test "outside Markdown there is no row limit: every line of a long file, the same on any screen" {
  for i in $(seq 1 1400); do
    if ((i % 100 == 0)); then printf '%s %s\n' "$i" "$(printf 'word%.0s ' $(seq 1 900))"; else echo "$i"; fi
  done > "$BATS_TEST_TMPDIR/long.txt"
  for lines in 10 80 2000; do
    run --separate-stderr env FZF_PREVIEW_COLUMNS=80 FZF_PREVIEW_LINES=$lines "$NVCAT" --all --paging=never \
      --color never --fallback=none --filetype text "$BATS_TEST_TMPDIR/long.txt"
    [ "$status" -eq 0 ]
    [ -z "$stderr" ]
    cmp <(tr -d ' \n' <<<"$output") <(tr -d ' \n' < "$BATS_TEST_TMPDIR/long.txt")
    [ "$(wc -l <<<"$output")" -eq "${rows:=$(wc -l <<<"$output")}" ]
  done
  [ "$rows" -gt 1400 ]
}

@test "a line taller than the screen is whole; one of over 1000 rows falls back before anything is printed" {
  { echo first; printf 'x%.0s' $(seq 1 9000); echo; echo last; } > "$BATS_TEST_TMPDIR/tall.txt"
  run --separate-stderr "$NVCAT" --paging=never --color never --columns 80 --filetype text "$BATS_TEST_TMPDIR/tall.txt"
  [ "$status" -eq 0 ]
  [ "$(wc -l <<<"$output")" -eq 115 ]  # 9000 / 80 is 113 rows.
  { seq 1 300; head -c 81000 /dev/zero | tr '\0' x; echo; } > "$BATS_TEST_TMPDIR/over.txt"
  run --separate-stderr "$NVCAT" --paging=never --color never --columns 80 --filetype text "$BATS_TEST_TMPDIR/over.txt"
  [ "$status" -eq 0 ]
  [[ $stderr == *'line 301 takes more than 1000 screen rows; showing bat output instead'* ]]
  [ "$(grep -c '^1$' <<<"$output")" -eq 1 ]
}

@test "complete output of code shows its first screen before the rest is rendered, whatever the rest takes" {
  seq 1 2000 > "$BATS_TEST_TMPDIR/long.txt"
  cat >"$BATS_TEST_TMPDIR/slow.py" <<PY
import sys, time
sys.path.insert(0, "$ROOT")
import nvcat_cli
command = sys.argv.pop(1)
turn = nvcat_cli.Renderer.turn
def slow(self, line, *size):
  time.sleep(0.5)  # All of them together longer than the budget, which is for the first screen.
  if line > 300:
    self.request("nvim_command", command)
  return turn(self, line, *size)
nvcat_cli.Renderer.turn = slow
nvcat_cli.command()
PY
  python3 "$BATS_TEST_TMPDIR/slow.py" 'echo' --paging=never --budget 2 --color never --filetype text \
    "$BATS_TEST_TMPDIR/long.txt" >"$BATS_TEST_TMPDIR/out" 2>"$BATS_TEST_TMPDIR/err"
  cmp "$BATS_TEST_TMPDIR/out" "$BATS_TEST_TMPDIR/long.txt"
  [ ! -s "$BATS_TEST_TMPDIR/err" ]
  # A failure after that: what was shown stays, with no fallback after it, and a status of its own.
  run --separate-stderr python3 "$BATS_TEST_TMPDIR/slow.py" 'qa!' --paging=never --color never --filetype text \
    "$BATS_TEST_TMPDIR/long.txt"
  [ "$status" -eq 3 ]
  [[ $stderr == 'nvcat: Neovim exited'*'the output above is incomplete'* ]]
  [ "${lines[0]}" = 1 ]
  [ "${#lines[@]}" -gt 300 ] && [ "${#lines[@]}" -lt 2000 ]
  [ "${lines[-1]}" = "${#lines[@]}" ]
}

@test "a document that needs a resize past 1000 rows still renders when it fits" {
  # 500 source lines start a 504-row grid; wrapping needs about 750 rows, and doubling asked for 1008.
  for i in $(seq 1 250); do printf 'Paragraph %s %s\n\n' "$i" "$(printf 'lorem ipsum %.0s' $(seq 1 6))"; done \
    > "$BATS_TEST_TMPDIR/wrapped.md"
  run --separate-stderr "$NVCAT" --paging=never --columns 40 --budget 0 --timeout 30 --fallback=none \
    "$BATS_TEST_TMPDIR/wrapped.md"
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [[ $output == *'Paragraph 250'* ]]
}

@test "--lines over 1000 is rejected" {
  run "$NVCAT" --lines 1001 "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 1 ]
  [[ $output == *'1–1000 lines'* ]]
}

@test "a missing bat is named when a fallback is needed" {
  mkdir "$BATS_TEST_TMPDIR/bin"
  ln -s "$(command -v python3)" "$BATS_TEST_TMPDIR/bin/python3"
  run env PATH="$BATS_TEST_TMPDIR/bin" /usr/bin/python3 "$NVCAT" --nvim "$(command -v nvim)" \
    --paging=never --columns 80 --budget 0.000001 "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 1 ]
  [[ $output == *'bat, the fallback renderer, is not installed' ]]
}

@test "a failing bat is reported without a traceback" {
  mkdir "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\nexit 3\n' > "$BATS_TEST_TMPDIR/bin/bat"
  chmod +x "$BATS_TEST_TMPDIR/bin/bat"
  run env PATH="$BATS_TEST_TMPDIR/bin:$PATH" "$NVCAT" --paging=never --columns 80 --budget 0.000001 \
    "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 1 ]
  [[ $output == *'the bat fallback failed with exit status 3' ]]
  [[ $output != *Traceback* ]]
}

@test "binary input falls back to bat instead of showing raw control bytes" {
  printf 'GDMO\0\1\2\3binary\n' > "$BATS_TEST_TMPDIR/catalog.mo"
  run --separate-stderr "$NVCAT" --paging=never --columns 80 --all --filetype gdmo -- "$BATS_TEST_TMPDIR/catalog.mo"
  [ "$status" -eq 0 ]
  [[ $stderr == *'binary input; showing bat output instead'* ]]
  [[ $output != *$'\e[0;'* ]]
}

@test "--fallback=none rejects binary input" {
  printf 'x\0y\n' > "$BATS_TEST_TMPDIR/blob.sed"
  run --separate-stderr "$NVCAT" --paging=never --fallback=none --all -- "$BATS_TEST_TMPDIR/blob.sed"
  [ "$status" -ne 0 ]
  [[ $stderr == *'binary input'* ]]
}

@test "a NUL after the first 8 KiB does not count as binary" {
  { head -c 9000 /dev/zero | tr '\0' 'a'; printf '\n\0\n'; } > "$BATS_TEST_TMPDIR/late.sed"
  run --separate-stderr "$NVCAT" --paging=never --fallback=none --columns 80 --lines 3 -- "$BATS_TEST_TMPDIR/late.sed"
  [ "$status" -eq 0 ]
}
