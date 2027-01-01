#!/usr/bin/env bats
# End-to-end rendering through Neovim. Skipped when nvcat --check reports missing required dependencies;
# filetypes with neither a parser nor a Vim syntax file here are skipped by name.

bats_require_minimum_version 1.5.0

setup_file() {
  local report
  report=$("$BATS_TEST_DIRNAME/../nvcat" --check 2>&1) ||
    skip "nvcat --check failed: $(grep -E '^(error|  error)' <<<"$report" | head -3 | tr '\n' ' ')"
  # Languages --check shows with regex syntax (no parser or highlights query on this machine).
  REGEX_LANGS=" $(sed -n 's/^  regex syntax *\([^(]*\).*/\1/p' <<<"$report" | tr -d ',') "
  export REGEX_LANGS
  # These tests count colors, so they use a theme that has them whatever this machine's config is.
  export NVCAT_THEME=$BATS_TEST_DIRNAME/helpers/theme.lua
}

setup() {
  ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  NVCAT=$ROOT/nvcat
  FIXTURES=$BATS_TEST_DIRNAME/fixtures
}

colors() {
  grep -o '38;2;[0-9;]*m' <<<"$1" | sort -u | wc -l
}

render_entry() {
  local filetype=$1 file
  file=$(find "$FIXTURES/$filetype" -type f ! -name Chart.yaml ! -name 'plain.*' | sort | head -1)
  run "$NVCAT" --columns 80 --all --filetype "$filetype" -- "$file" < /dev/null
  [ "$status" -eq 0 ] || { echo "$filetype: $output"; return 1; }
  checked=$((checked + 1))
  if [ "$(colors "$output")" -lt 3 ]; then
    # Regex syntax without a Vim syntax file for it: nothing to highlight with on this machine.
    if [[ $REGEX_LANGS == *" $2 "* ]]; then
      unsupported+=("$filetype")
      return 0
    fi
    echo "$filetype: only $(colors "$output") colors"
    return 1
  fi
}

@test "every filetype entry renders with highlighting" {
  unsupported=()
  checked=0
  while read -r filetype lang; do
    render_entry "$filetype" "$lang"
  done < <(python3 -c '
import sys; sys.path.insert(0, sys.argv[1]); import filetypes
for e in filetypes.load(): print(e["filetype"], e.get("lang", e["filetype"]))' "$ROOT")
  [ "$checked" -eq "$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import filetypes; print(len(filetypes.load()))' "$ROOT")" ]
  if ((${#unsupported[@]})); then
    skip "the rest rendered; no parser or Vim syntax here for: ${unsupported[*]}"
  fi
}

@test "the log parser's own captures have colors, and a theme's groups win" {
  python3 "$BATS_TEST_DIRNAME/helpers/has_parser.py" log || skip "no log parser here"
  run "$NVCAT" --columns 80 --all --filetype log -- "$FIXTURES/log/app.log" < /dev/null
  [ "$status" -eq 0 ]
  [ "$(colors "$output")" -ge 3 ]
  theme=$BATS_TEST_TMPDIR/theme.lua
  cat > "$theme" <<'THEME'
return { apply = function()
  vim.api.nvim_set_hl(0, "@log.date", { fg = "#010203" })
end }
THEME
  NVCAT_THEME=$theme run "$NVCAT" --columns 80 --all --filetype log -- "$FIXTURES/log/app.log" < /dev/null
  [ "$status" -eq 0 ]
  [[ $output == *"38;2;1;2;3"* ]]
}

@test "regex-syntax filetypes highlight comments" {
  run "$NVCAT" --columns 80 --all --filetype tmux -- "$FIXTURES/tmux/.tmux.conf"
  [ "$status" -eq 0 ]
  first=$(head -1 <<<"$output")
  [[ $first == *$'\e[0;3;'* ]]  # Comment is italic in helpers/theme.lua
  [[ $first == *'# prefix'* ]]
}

@test "the table detects the filetype when --filetype is omitted" {
  run "$NVCAT" --columns 80 --all -- "$FIXTURES/kdl/config.kdl"
  [ "$status" -eq 0 ]
  [ "$(colors "$output")" -ge 3 ]
}

@test "files outside the table use Neovim detection" {
  run "$NVCAT" --columns 80 --all -- "$FIXTURES/bat/style.css"
  [ "$status" -eq 0 ]
  [ "$(colors "$output")" -ge 3 ]
}

@test "stdin renders as Markdown" {
  run bash -c "'$NVCAT' --columns 40 - < '$FIXTURES/markdown/sample.md'"
  [ "$status" -eq 0 ]
  [[ $output == *'Title'* ]]
  [[ $output == *'item'* ]]
}

@test "Markdown fixture renders headings and code" {
  run "$NVCAT" --columns 60 --all -- "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 0 ]
  [[ $output == *'Title'* ]]
  [[ $output == *'print'* ]]
}

@test "viewport rendering works for non-Markdown files" {
  run "$NVCAT" --columns 60 --lines 2 --filetype just -- "$FIXTURES/just/justfile"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 2 ]
}

@test "start line past the end fails cleanly" {
  run "$NVCAT" --columns 60 --lines 5 --start-line 999 --filetype kdl -- "$FIXTURES/kdl/config.kdl"
  [ "$status" -eq 1 ]
  [[ $output == *'exceeds document length'* ]]
}

@test "dispatch renders through the real nvcat" {
  NVCAT=$ROOT/nvcat run "$ROOT/nvcat-dispatch" "$FIXTURES/tmux/.tmux.conf"
  [ "$status" -eq 0 ]
  [ "$(colors "$output")" -ge 3 ]
}

@test "a viewport of a 600-row table renders (conceal_lines per-line hook disabled)" {
  table=$BATS_TEST_TMPDIR/table.md
  { echo '| a | b | c | d |'; echo '|---|---|---|---|'
    for i in $(seq 1 600); do echo "| \`f$i\` | \`.e$i\`, 1 pattern | \`p\` |  |"; done; } > "$table"
  run "$NVCAT" --paging=never --columns 120 --lines 20 --timeout 3 -- "$table"
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 20 ]
}

@test "a viewport counts rows only past its screen, and tells a document that fits from one that does not" {
  # The document is 12 rows in the 60 columns used here: a wrapped paragraph, then a list.
  doc=$BATS_TEST_TMPDIR/doc.md
  { printf 'word %.0s' $(seq 1 30); echo; echo; for i in $(seq 1 8); do echo "- item $i"; done; } > "$doc"
  full=$("$NVCAT" --paging=never --columns 60 --all -- "$doc")
  rows=$(wc -l <<<"$full")
  [ "$rows" -eq 12 ]
  for lines in 1 2 5 $((rows - 1)) $rows $((rows + 1)) 40; do
    viewport=$("$NVCAT" --paging=never --columns 60 --lines "$lines" -- "$doc")
    [ "$viewport" = "$(head -n "$lines" <<<"$full")" ] || { echo "--lines $lines"; return 1; }
  done
  # From the end: only the rows that remain.
  [ "$("$NVCAT" --paging=never --columns 60 --lines 5 --start-line 9 -- "$doc" | wc -l)" -eq 2 ]
  run python3 - "$ROOT" "$doc" <<'PY'
import os, shutil, sys, tempfile
sys.path.insert(0, sys.argv[1])
import nvcat_cli
nvim = os.environ.get("NVCAT_NVIM") or shutil.which("nvim")
for lines in (11, 12, 13):  # What the pager's probe asks, at its edge.
  with tempfile.TemporaryDirectory(dir="/tmp") as temporary:
    renderer = nvcat_cli.Renderer(nvim, nvcat_cli.find_paths(), temporary, 60, lines, 4)
    try:
      _, info = renderer.render(sys.argv[2], 60, lines, 1, False, {"filetype": "markdown", "lang": "markdown"})
    finally:
      renderer.close()
  print(lines, info["total_height"] <= lines)
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = $'11 False\n12 True\n13 True' ]
}

@test "a document's filetype is set once, or again where nvcat's differs from Neovim's" {
  printf '{{ .Values.name }}\n' > "$BATS_TEST_TMPDIR/plain.yaml"
  run python3 - "$ROOT" "$FIXTURES/markdown/sample.md:markdown" "$FIXTURES/kdl/config.kdl:kdl" "$BATS_TEST_TMPDIR/plain.yaml:helm" <<'PY'
import os, shutil, sys, tempfile
sys.path.insert(0, sys.argv[1])
import nvcat_cli
nvim = os.environ.get("NVCAT_NVIM") or shutil.which("nvim")
with tempfile.TemporaryDirectory(dir="/tmp") as temporary:
  renderer = nvcat_cli.Renderer(nvim, nvcat_cli.find_paths(), temporary, 60, 20, 8)
  try:
    renderer.request("nvim_exec_lua", "seen = {} vim.api.nvim_create_autocmd('FileType', { callback = function(event) "
                     "if vim.bo[event.buf].buflisted then table.insert(seen, event.match) end end })", [])
    for argument in sys.argv[2:]:
      path, filetype = argument.rsplit(":", 1)
      renderer.request("nvim_exec_lua", "nvcat.reset() seen = {}", [])
      renderer.render(path, 60, 20, 1, False, {"filetype": filetype, "lang": filetype})
      print(*renderer.request("nvim_exec_lua", "return seen", []))
  finally:
    renderer.close()
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = $'markdown\nkdl\nyaml helm' ] || { echo "$output"; return 1; }
}

@test "a viewport loads only the languages of its rows, unless the document may have HTML" {
  # The bundled parsers: c on the first screen, vim far below it.
  doc=$BATS_TEST_TMPDIR/doc.md html=$BATS_TEST_TMPDIR/html.md quoted=$BATS_TEST_TMPDIR/quoted.md
  { printf '# Title\n\n```c\nint x;\n```\n\n'; printf 'a < b, List<int>\n\n%.0s' $(seq 1 200); printf '```vim\nlet x = 1\n```\n'; } > "$doc"
  { cat "$doc"; printf '\n<details>\n\n</details>\n'; } > "$html"
  { cat "$doc"; printf '\n> - [x] <details>\n'; } > "$quoted"
  run python3 - "$ROOT" "$doc" "$html" "$quoted" "$doc" <<'PY'
import os, shutil, sys, tempfile
sys.path.insert(0, sys.argv[1])
import nvcat_cli
nvim = os.environ.get("NVCAT_NVIM") or shutil.which("nvim")
with tempfile.TemporaryDirectory(dir="/tmp") as temporary:
  # One Neovim, as in a worker: a document with HTML between two without must not change the last.
  renderer = nvcat_cli.Renderer(nvim, nvcat_cli.find_paths(), temporary, 60, 20, 8)
  try:
    for path in sys.argv[2:]:
      renderer.request("nvim_exec_lua", "nvcat.reset()", [])
      renderer.render(path, 60, 20, 1, False, {"filetype": "markdown", "lang": "markdown"})
      children = renderer.request("nvim_exec_lua", "return vim.tbl_keys(vim.treesitter.get_parser(0):children())", [])
      print(os.path.basename(path), "c" in children, "vim" in children)
  finally:
    renderer.close()
PY
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = $'doc.md True False\nhtml.md True True\nquoted.md True True\ndoc.md True False' ] || { echo "$output"; return 1; }
}

@test "back-to-back renders are not dropped by render-markdown's debounce" {
  # Two renders on one Neovim land well inside a 50 ms debounce window; a throttled update never signals.
  run python3 - "$ROOT" "$FIXTURES/markdown/sample.md" <<'PY'
import importlib.machinery, importlib.util, shutil, sys, tempfile
root, path = sys.argv[1], sys.argv[2]
sys.path.insert(0, root)
loader = importlib.machinery.SourceFileLoader("nvcat_module", root + "/nvcat_cli.py")
spec = importlib.util.spec_from_loader("nvcat_module", loader)
module = importlib.util.module_from_spec(spec)
loader.exec_module(module)
with tempfile.TemporaryDirectory(dir="/tmp") as temporary:
    renderer = module.Renderer(shutil.which("nvim"), module.find_paths(), temporary, 80, 10, 4)
    try:
        for _ in range(3):
            renderer.render(path, 80, 10, 1, True, {"filetype": "markdown", "lang": "markdown"})
    finally:
        renderer.close()
print("ok")
PY
  [ "$status" -eq 0 ]
  [ "$output" = ok ]
}

@test "--syntax regex applies to filetypes whose ftplugin starts Tree-sitter (Lua)" {
  printf -- '-- comment\nlocal x = "s"\n' > "$BATS_TEST_TMPDIR/sample.lua"
  treesitter=$("$NVCAT" --paging=never --columns 40 "$BATS_TEST_TMPDIR/sample.lua")
  run --separate-stderr "$NVCAT" --paging=never --columns 40 --syntax regex --timings-json \
    "$BATS_TEST_TMPDIR/sample.lua"
  [ "$status" -eq 0 ]
  [[ $stderr == *'"engine": "syntax"'* ]]
  [ "$output" != "$treesitter" ]
}

@test "a table on the first line shown has its top border, and its wrapped rows are drawn" {
  cd "$BATS_TEST_TMPDIR"
  printf '| name | note |\n|---|---|\n| one | first |\n\nafter\n' > first.md
  printf '| name | a long note that wraps |\n|---|---|\n| one | first cell with words |\n| two | second cell with words |\n\nend\n' > wrapped.md
  show() { "$NVCAT" --paging=never --color=never --columns 24 "$@"; }
  # As below a blank line, where Neovim draws the border by itself. And no blank row at the end for one that is not shown.
  for name in first wrapped; do
    { echo; cat $name.md; } > below.md
    show $name.md > got
    show below.md > expected
    grep -q '[┌╭].*[┐╮]' got && ! grep -q '|' got
    diff got expected
    [ -n "$(tail -n 1 got)" ]
  done
  show --lines 3 wrapped.md > got
  head -n 3 expected | diff got -
  # A viewport that starts with a wrapped row has no rows of the one before it.
  show --start-line 4 --lines 20 wrapped.md > got
  sed -n '/two/,$p' expected | diff got -
  # The line to highlight keeps its own text, which the highlight is on.
  show --highlight-line 3 --lines 20 wrapped.md | grep -q '^| one | first cell'
}

@test "a table row of empty cells is drawn, and what follows it is still Markdown; a header alone has a bottom border" {
  cd "$BATS_TEST_TMPDIR"
  show() { "$NVCAT" --paging=never --color=never --columns 40 "$1"; }
  # The Markdown parser fails on such a row. As the same table with a letter in the cell, but for the letter.
  for empty in '|   |   |' '| | |'; do
    printf '%s\n' '# Top' '' '| A | B |' '|---|---|' '| a | b |' "$empty" '| c | d |' '' '> | q | r |' '> |---|---|' '> | 1 | 2 |' '> |  |  |' '' \
      '# AFTER' '' '- item' > empty.md
    sed -e 's/^|[[:space:]]*|[[:space:]]*|$/| X |   |/' -e 's/^> |  |  |$/> | X |  |/' empty.md > letter.md
    show letter.md | tr X ' ' > expected
    show empty.md > got
    diff got expected
  done
  printf '%s\n' '| A | B |' '|---|---|' '| a | b |' $'|\t| |' '' '# AFTER' > tab.md
  show tab.md > got
  ! grep -q '[|#]' got
  # A cell without a space costs only its own row.
  printf '%s\n' '| A | B | C |' '|---|---|---|' '| a | b | c |' '|x|||' '| d | e | f |' '' '# AFTER' > none.md
  show none.md > got
  grep -q '│ d │ e │ f │' got && ! grep -q '# AFTER' got
  printf '%s\n' 'text' '' '| A | B |' '|---|---|' '' 'end' '' '| a header too long for the screen | another that is also too long |' '|---|---|' '' 'end' > header.md
  show header.md > got
  [ "$(grep -c '[└╰].*[┘╯]' got)" -eq 2 ]
  ! grep -q '|' got
}

@test "table rows with too few or too many cells are drawn as GitHub does: filled up, or without the cells past the header's" {
  cd "$BATS_TEST_TMPDIR"
  printf '%s\n' '| name | **note** | n |' '|:-----|:--------:|--:|' '| one |' '| `two` | **b** | 2 | dropped |' '| three | 3' '4 | [l](u) | 4 | dropped' \
    '| five | words that do not fit in the width of this screen |' '| six | 6 | 6 |' '' '> | a | b |' '> |---|---|' '> | 1 |' '> | 1 | words in **a quote** and `code` that do not fit either |' '' 'end' > uneven.md
  printf '%s\n' '| name | **note** | n |' '|:-----|:--------:|--:|' '| one |  |  |' '| `two` | **b** | 2 |' '| three | 3 |  |' '| 4 | [l](u) | 4 |' \
    '| five | words that do not fit in the width of this screen |  |' '| six | 6 | 6 |' '' '> | a | b |' '> |---|---|' '> | 1 |  |' '> | 1 | words in **a quote** and `code` that do not fit either |' '' 'end' > even.md
  # Every character with its color, but a space's foreground.
  visible() {
    python3 -c 'import re, sys
style = ""
for line in sys.stdin.read().split("\n"):
  cells = []
  for sequence, character in re.findall(r"\x1b\[([0-9;]*)m|(.)", line):
    style = style if character else sequence
    cells += [character if character == " " else character + style] if character else []
  print("|".join(cells).rstrip("| "))'
  }
  for columns in 100 40; do
    "$NVCAT" --paging=never --color=always --columns $columns even.md | visible > expected
    "$NVCAT" --paging=never --color=always --columns $columns uneven.md | visible > got
    cmp got expected || { "$NVCAT" --paging=never --color=never --columns $columns uneven.md; return 1; }
  done
  ! "$NVCAT" --paging=never --color=never --columns 100 uneven.md | grep '[|]\|dropped'
  # A row that is drawn whole has the quote's color: that of the same row where it fits.
  printf '%s\n' 'text' '' '> | a | b |' '> |---|---|' '> | 1 | some words that wrap |' > quoted.md
  word() { "$NVCAT" --paging=never --color=always --columns "$1" quoted.md | visible | grep -o 's[^|]*|o[^|]*|m[^|]*|e[^|]*' | head -n 1; }
  [ -n "$(word 60)" ]
  [ "$(word 60)" = "$(word 24)" ]
  # A line without any pipe is the text below the table.
  printf '%s\n' '| a | b |' '|---|---|' '| 1 | 2 |' 'text' > text.md
  [ "$("$NVCAT" --paging=never --color=never --columns 40 text.md | tail -n 1)" = text ]
}

@test "table rows without a first or a last pipe are drawn as with them" {
  # Each table with all its pipes, and the same with outer ones left out: every character, and the color of each but a space.
  # No spare spaces in the last column: before a pipe they widen it, unless the config trims cells, and without one they are no part of it.
  visible() {
    python3 -c 'import re, sys
for line in sys.stdin.read().split("\n"):
  style, cells = "", []
  for sequence, character in re.findall(r"\x1b\[([0-9;]*)m|(.)", line):
    style = style if character else sequence
    if character:
      cells.append(character if character == " " else character + style)
  print(repr("|".join(cells).rstrip("| ")))'
  }
  cat > "$BATS_TEST_TMPDIR/closed.md" <<'MD'
# Tables

| name | **note** | n |
|:-----|:--------:|--:|
| one  | `code` x | 1 |
| two  |  [l](u) 日本 | 22 |

> | a | b |
> |---|---|
> | 1 | 2 |

- item

  | a | b |
  |---|---|
  | 1 | 2 |
MD
  python3 - "$BATS_TEST_TMPDIR" <<'PY'
import re, sys
closed = open(sys.argv[1] + "/closed.md").read().split("\n")
last = lambda line: re.sub(r"\|$", "", line)
first = lambda line: re.sub(r"^([> ]*)\|", r"\1", line)
for name, change in {
  "last": lambda number, line: last(line),
  "first": lambda number, line: first(line),
  "both": lambda number, line: first(last(line)),
  "mixed": lambda number, line: [last, str, first][number % 3](line),
}.items():
  open(f"{sys.argv[1]}/{name}.md", "w").write("\n".join(change(number, line) for number, line in enumerate(closed)))
PY
  # Also where the cells must wrap.
  for columns in 60 20; do
    "$NVCAT" --paging=never --color=always --columns "$columns" "$BATS_TEST_TMPDIR/closed.md" | visible > "$BATS_TEST_TMPDIR/expected"
    grep -q '│' "$BATS_TEST_TMPDIR/expected"
    for name in last first both mixed; do
      "$NVCAT" --paging=never --color=always --columns "$columns" "$BATS_TEST_TMPDIR/$name.md" | visible > "$BATS_TEST_TMPDIR/got"
      cmp "$BATS_TEST_TMPDIR/got" "$BATS_TEST_TMPDIR/expected" || {
        echo "$name at $columns"
        "$NVCAT" --paging=never --color=never --columns "$columns" "$BATS_TEST_TMPDIR/$name.md"
        return 1
      }
    done
  done
}
