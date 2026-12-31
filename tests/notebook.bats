#!/usr/bin/env bats
# Jupyter notebooks, shown as Markdown.

bats_require_minimum_version 1.5.0

setup() {
  ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  NVCAT=$ROOT/nvcat
  unset FZF_PREVIEW_COLUMNS FZF_PREVIEW_LINES NVIM
  export NVCAT_CONFIG=/nonexistent NVCAT_NERD_FONT=0
  cd "$BATS_TEST_TMPDIR"
  python3 - <<'PY'
import json
code = lambda source, outputs=(), count=1, **more: {"cell_type": "code", "source": source, "outputs": list(outputs), "execution_count": count,
                                                    "metadata": {}, **more}
cells = [
  {"cell_type": "markdown", "source": ["# Title\n", "\n", "Some **bold** text"]},
  code(["def f():\n", "  return 1"], [{"output_type": "stream", "name": "stdout", "text": ["10%\r100%\n", "sec"]},
                                      {"output_type": "stream", "name": "stdout", "text": "ond\n"},
                                      {"output_type": "execute_result", "data": {"text/plain": "RESULT", "text/html": "<b>no</b>"}}], 7),
  code("plot()", [{"output_type": "display_data", "data": {"image/png": "QUJD" * 3000000, "text/plain": "<Figure>"}}], 8),
  code("1/0", [{"output_type": "error", "ename": "E", "evalue": "v", "traceback": ["\x1b[31mZeroDivisionError\x1b[0m: \x1b]0;x\x07oops"]}], 9),
  code("loop()", [{"output_type": "stream", "text": "".join(f"row {i}\n" for i in range(1, 121))}], None),
  {"cell_type": "markdown", "source": "```\nleft open"},
  code("%%bash\necho '```'", []),
  {"cell_type": "raw", "source": "raw text"},
  {"cell_type": "markdown", "source": "The end"},
]
book = {"nbformat": 4, "metadata": {"language_info": {"name": "python"}}, "cells": cells}
json.dump(book, open("all.ipynb", "w"))
json.dump({**book, "cells": cells[:2]}, open("small.ipynb", "w"), indent=1)
json.dump({"nbformat": 3, "worksheets": [{"cells": [{"cell_type": "heading", "level": 2, "source": "Old"}, {"cell_type": "code", "input": "x = 1",
  "language": "python", "outputs": [{"output_type": "pyout", "text": "OLD OUT", "prompt_number": 1}], "prompt_number": 1}]}]}, open("v3.ipynb", "w"))
PY
}

@test "a notebook's cells, outputs, errors and images, also when its images are over nvcat's limit" {
  [ "$(stat -c %s all.ipynb)" -gt 11000000 ]
  run --separate-stderr "$NVCAT" --color=never --columns 60 --all all.ipynb
  [ "$status" -eq 0 ]
  [ -z "$stderr" ] || { echo "$stderr"; return 1; }
  for text in Title 'Some bold text' 'def f():' '100%' second RESULT 'Out 7:' '[image/png]' 'ZeroDivisionError: oops' 'row 50' '70 more lines' \
    'left open' 'echo' 'raw text' 'The end'; do
    [[ $output == *"$text"* ]] || { echo "no $text"; echo "$output"; return 1; }
  done
  for text in '10%'$'\r' '<b>' '<Figure>' 'row 51' '\u' QUJD '^['; do
    [[ $output != *"$text"* ]] || { echo "has $text"; echo "$output"; return 1; }
  done
}

@test "a notebook's code has its language's colors, and an open fence ends with its cell" {
  "$NVCAT" --color=always --columns 60 --all --timings-json all.ipynb 2> timings > out
  grep -q '"engine": "render-markdown"' timings
  [ "$(grep 'return' out | grep -o '38;2;[0-9;]*' | sort -u | wc -l)" -ge 2 ]
  python3 - "$ROOT" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import notebook
text = notebook.markdown("all.ipynb")
assert "```\nleft open\n```\n\n````bash\n%%bash\necho '```'\n````\n" in text, text[-600:]
assert "```python\ndef f():" in text
PY
}

@test "nbformat 3, and what is no notebook: shown as JSON" {
  run "$NVCAT" --color=never --columns 60 v3.ipynb
  [[ $output == *Old*'x = 1'*'Out 1:'*'OLD OUT'* ]] || { echo "$output"; return 1; }
  for content in '{"cells": 3}' '[1, 2]' '{"cells": [{"cell_type": "code"}, 5]}' '{ broken' '{"cells": [{"cell_type": "code", "source": {"a": 1}, "outputs": 4}]}'; do
    printf '%s\n' "$content" > bad.ipynb
    run --separate-stderr "$NVCAT" --color=never --columns 90 bad.ipynb
    [ "$status" -eq 0 ]
    [ "$output" = "$content" ] || { echo "$output"; return 1; }
  done
}

@test "the JSON itself with --syntax regex and --highlight-line, whose line is the file's" {
  [ "$("$NVCAT" --color=never --columns 60 --lines 2 --syntax regex small.ipynb)" = $'{\n "nbformat": 4,' ]
  line=$(grep -n '# Title' small.ipynb | cut -d: -f1)
  "$NVCAT" --columns 60 --lines 5 --highlight-line "$line" small.ipynb | grep '48;2' | grep -q '# Title'
}

@test "from stdin with --filetype ipynb, through nvcat-dispatch, and beside another file" {
  "$NVCAT" --columns 60 small.ipynb > alone
  grep -q RESULT alone
  "$NVCAT" --columns 60 --filetype ipynb - < small.ipynb | cmp - alone
  [ "$("$ROOT/nvcat-dispatch" --print small.ipynb)" = ipynb ]
  printf 'text\n' > a.md
  [ "$("$NVCAT" --columns 60 small.ipynb a.md)" = "$(cat alone; "$NVCAT" --columns 60 a.md)" ]
}

@test "the pager shows a notebook, alone and among several" {
  timeout 60 python3 "$BATS_TEST_DIRNAME/helpers/piped_session.py" "'$NVCAT' --paging=always small.ipynb; echo rc=\$?" '[["Title", "G"], ["RESULT", "q"]]' > out
  grep -q 'rc=0' out
  printf 'text\n' > a.md
  timeout 60 python3 "$BATS_TEST_DIRNAME/helpers/piped_session.py" "'$NVCAT' --paging=always a.md small.ipynb; echo rc=\$?" '[["text", "L"], ["Title", "q"]]' > out
  grep -q 'rc=0' out
}

@test "the worker shows a notebook as nvcat does without it" {
  export NVCAT_WORKER_DIR=$PWD/worker FZF_PREVIEW_COLUMNS=60 FZF_PREVIEW_LINES=30
  mkdir -m 700 worker
  NVCAT_WORKER=0 "$NVCAT" small.ipynb > alone
  NVCAT_WORKER=0 "$NVCAT" --highlight-line 9 small.ipynb > line
  grep -q RESULT alone
  NVCAT_WORKER=1 "$NVCAT" small.ipynb > /dev/null
  for _ in $(seq 1 200); do [ -S worker/worker.socket ] && break; sleep 0.02; done
  NVCAT_WORKER=1 "$NVCAT" small.ipynb | cmp - alone
  NVCAT_WORKER=1 "$NVCAT" --highlight-line 9 small.ipynb | cmp - line
  previews=$(python3 - <<'PY'
import json, socket
for message in ('{"stats": true}', '{"quit": true}'):
  connection = socket.socket(socket.AF_UNIX)
  connection.connect("worker/worker.socket")
  connection.sendall(message.encode() + b"\n")
  if "stats" in message:
    print(json.loads(connection.makefile().read())["previews"])
PY
)
  [ "$previews" -ge 2 ]
}
