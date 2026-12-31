#!/usr/bin/env bats
# Input from a pipe: with ANSI colors, and paged while it still comes. Several files, rendered ahead of their turn.

bats_require_minimum_version 1.5.0

setup() {
  ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  NVCAT=$ROOT/nvcat
  unset FZF_PREVIEW_COLUMNS FZF_PREVIEW_LINES NVIM
  export NVCAT_CONFIG=/nonexistent NVCAT_NERD_FONT=0
  cd "$BATS_TEST_TMPDIR"
}

session() {
  timeout 60 python3 "$BATS_TEST_DIRNAME/helpers/piped_session.py" "$@"
}

@test "piped input with colors shows them, and every other sequence is dropped" {
  printf 'a\e[31mred\e[0m \e[1;4mbold\e[0m\n\e[48;5;22mbar\e[K\e[m\n\e[38;2;1;2;3mon\nstill\n\e]0;title\a\e[2J\e]8;;http://x\e\\link\e]8;;\e\\ \e[3Jend' > input
  "$NVCAT" --columns 12 < input > out
  esc=$'\e['
  [[ $(sed -n 1p out) == *"${esc}0;38;2;205;0;0;49mred"*"${esc}0;1;4;38;2;"*mbold* ]] || { cat -v out; return 1; }
  [[ $(sed -n 2p out) == *'48;2;0;95;0mbar         '* ]]
  [[ $(sed -n 3p out) == *'38;2;1;2;3;49mon'* && $(sed -n 4p out) == *'38;2;1;2;3;49mstill'* ]]
  [ "$(sed 's/\x1b\[[0-9;:]*m//g' out | tail -1)" = 'link end' ]
  # The same from a file only when asked for: a file's own sequences are text.
  [ "$("$NVCAT" --ansi --columns 12 input)" = "$(cat out)" ]
  "$NVCAT" --color=never --columns 40 --filetype text input | grep -q '\^\[\[31mred'
  # Not where the filetype is named, nor for Markdown without colors.
  "$NVCAT" --color=never --columns 40 --filetype text - < input | grep -q '\^\[\[31mred'
  [ "$(printf '**b**\n' | "$NVCAT" --color=never --columns 40)" = b ]
}

@test "man's overstruck text is bold and underlined; a progress bar ends as it does on a terminal" {
  printf 'N\bNA\bA _\bu_\bn x\n10%%\r55%%\r100%%\r\n' | "$NVCAT" --columns 20 > out
  [ "$(sed 's/\x1b\[[0-9;:]*m//g' out)" = $'NA un x\n100%' ]
  grep -q $'\e\\[0;1;[0-9;]*mNA' out
  grep -q $'\e\\[0;4;[0-9;]*mun' out
}

@test "colors 0-15 are the theme's; a delta-sized diff takes no more than a few seconds" {
  printf 'vim.g.terminal_color_1 = "#123456"\nreturn { apply = function() end }\n' > theme.lua
  printf '\e[31mred\e[m\n' | NVCAT_THEME=$PWD/theme.lua "$NVCAT" --columns 12 | grep -q '38;2;18;52;86;49mred'
  python3 -c '
for i in range(12800):
  print("".join(f"\x1b[38;2;{(i+j)%250};9;9m+word\x1b[0m " for j in range(5)))' > diff
  start=$SECONDS
  [ "$("$NVCAT" --columns 80 --paging=never --budget 0 < diff | wc -l)" -eq 12800 ]
  [ $((SECONDS - start)) -lt 25 ]
}

@test "colors survive the fallback, and nothing else does" {
  printf '\e[31mred\e[0m \e[2Jx\n' > input
  run --separate-stderr "$NVCAT" --ansi --columns 11 input
  [ "$output" = $'\e[31mred\e[0m x' ]
  [[ $stderr == *'its own colors'* ]]
  # Also over 10 MiB, which bat could show only without them.
  [ "$({ cat input; yes $'\e[32mgreen\e[0m' | head -c 11000000; } | "$NVCAT" --paging=never 2>/dev/null | head -1)" = $'\e[31mred\e[0m x' ]
}

@test "slow piped input is paged from the first screenful, goes on at the end, and keeps its colors" {
  run session "{ seq -f \$'\\e[32mline %g\\e[0m' 1 20; sleep 2; seq -f \$'\\e[35mmore %g\\e[0m' 1 30; printf unfinished; } | '$NVCAT'; echo rc=\$?" \
    '[["line 1", "G"], ["unfinished", "q"]]'
  [[ $output == *rc=0* ]] || { echo "$output"; return 1; }
  [[ $output == *$'\e[38;2;205;0;205m'* ]]
}

@test "quitting the pager ends the writer, and leaves no process or directory" {
  run session "{ trap 'echo gone >&2; exit' PIPE; seq 1 20; while sleep 0.1; do echo more || { echo gone >&2; break; }; done; } | '$NVCAT' --filetype text; echo rc=\${PIPESTATUS[1]}" \
    '[["9", "q"], ["gone", ""]]'
  [[ $output == *rc=0* ]] || { echo "$output"; return 1; }
}

@test "piped Markdown that still comes is rendered as it comes; Ctrl-o prints what there is" {
  run session "{ seq -f '- item %g' 1 20; sleep 1; printf '\n# LATE\n\n**bold** end\n'; sleep 30; } | '$NVCAT'; echo rc=\${PIPESTATUS[1]}; kill %1 2>/dev/null; pkill -P \$\$ sleep" \
    '[["item 1", "G"], ["item 20", ""], ["LATE", ""], ["bold end", "\u000f"], ["bold end", ""]]'
  [[ $output != *'**bold'* ]]
}

@test "a binary stream goes to bat, not to the pager" {
  run session "{ printf 'BYTES\\0\\1\n%.0s' {1..20}; sleep 1; echo; } | '$NVCAT' --filetype text; echo rc=\$?" '[]'
  [[ $output == *'binary input'* && $output == *rc=0* && $output != *'?1049h'* ]] || { echo "$output"; return 1; }
}

@test "short or finished input is not paged as a stream: printed, or paged whole" {
  run session "printf 'one\ntwo\n' | '$NVCAT' --filetype text; echo rc=\$?" '[]'
  [[ $output == *one*two*rc=0* && $output != *'?1049h'* ]]
}

@test "several files render ahead: the bytes, the order and the errors of one after another" {
  for i in $(seq 1 9); do printf '# File %s\n\ntext %s\n' "$i" "$i" > "$i.md"; done
  for i in $(seq 1 9); do "$NVCAT" --columns 40 "$i.md"; done > alone
  "$NVCAT" --columns 40 ?.md | cmp - alone
  # What stderr says comes in the files' order too.
  run bash -c "'$NVCAT' --color=never --columns 40 1.md none1 2.md none2 3.md 2>&1"
  [ "$status" -eq 1 ]
  [ "$(grep -oE 'text [0-9]|none[0-9]' <<<"$output" | tr '\n' ' ')" = 'text 1 none1 text 2 none2 text 3 ' ] || { echo "$output"; return 1; }
  # A reader that goes, and a signal, end those that wait for their turn.
  "$NVCAT" --columns 40 ?.md | head -1 > /dev/null
  "$NVCAT" --columns 40 ?.md ?.md ?.md > out &
  pid=$!
  for _ in $(seq 1 200); do [ -s out ] && break; sleep 0.05; done
  kill -TERM "$pid"
  wait "$pid" || [ $? -eq 130 ]
  for _ in $(seq 1 60); do
    pgrep -f "$PWD/[0-9].md|nvcat --columns 40 1.md" > /dev/null || return 0
    sleep 0.05
  done
  pgrep -af "nvcat --columns 40 1.md"
  return 1
}

@test "nvcat killed outright takes those with it that wait for their turn" {
  for i in $(seq 1 4); do printf 'text\n' > "$i.md"; done
  mkfifo full
  "$NVCAT" --columns 40 ?.md ?.md ?.md > full &
  pid=$!
  exec 7< full
  for _ in $(seq 1 100); do [ "$(pgrep -cP "$pid")" -ge 1 ] && break; sleep 0.02; done
  kill -KILL "$pid"
  exec 7<&-
  for _ in $(seq 1 100); do
    pgrep -f "nvcat --columns 40 1.md 2.md 3.md 4.md 1.md" > /dev/null || return 0
    sleep 0.05
  done
  pgrep -af "nvcat --columns 40 1.md 2.md 3.md 4.md 1.md"
  return 1
}
