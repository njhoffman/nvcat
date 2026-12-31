#!/usr/bin/env bats
# --help, the man pages and the README's help blocks in help-format v1 (~/.claude/CLAUDE.md), all made from
# nvcat_spec.py: their layout, that they agree with the parser and the completions, and that help is fast and does
# nothing else. tests/helpers/help_check.py does the structural checks.

bats_require_minimum_version 1.5.0

setup() {
  ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  NVCAT=$ROOT/nvcat
  CHECK=$BATS_TEST_DIRNAME/helpers/help_check.py
  export NO_COLOR=1
  unset CLICOLOR_FORCE FZF_PREVIEW_COLUMNS COLUMNS
}

@test "help: line 1, sections in order and indented, at 60, 80 and 100 columns" {
  run python3 "$CHECK" layout
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "help: lists exactly the switches the parser takes; fzf-tab finds each one's entry; examples use only those" {
  run python3 "$CHECK" switches
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "help: each switch names exactly the values its completion offers, and each command its operands" {
  run python3 "$CHECK" values
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "help: every completion item has a summary and every literal value and filetype a topic page" {
  run python3 "$CHECK" topics
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "help: help TOPIC prints the topic's page; an unknown topic fails; --list lists them" {
  for topic in never auto zsh markdown nvcat-dispatch powerline; do
    run --separate-stderr "$NVCAT" help "$topic"
    [ "$status" -eq 0 ] && [ -z "$stderr" ]
    [[ ${lines[0]} == "nvcat $topic - "* ]]
    [[ $output == *$'\nUsage:\n  nvcat '* && $output == *$'\nDescription:\n'* && $output == *$'\nExamples:\n  nvcat '* ]]
  done
  run "$NVCAT" help zsh
  [[ $output == *'nvcat completion zsh'* && $output == *'nvcat --filetype=zsh'* ]]
  run "$NVCAT" help never
  [[ $output == *'--paging=never'*'--color=never'*'--hyperlinks=never'* ]]
  run --separate-stderr "$NVCAT" help no-such-topic
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [[ $stderr == "nvcat: unknown command or topic 'no-such-topic'"* ]]
  run --separate-stderr "$NVCAT" help --list
  [ "$status" -eq 0 ] && [ -z "$stderr" ]
  [[ ${lines[0]} == $'auto\tvalue\t'* ]]
  grep -qxP 'markdown\tfiletype\tThe markdown filetype: .*' <<<"$output"
  grep -qxP 'zsh\tvalue,filetype\t.*' <<<"$output"
  [ "$("$NVCAT" help -l)" = "$output" ]
  # The help command's own help.
  run "$NVCAT" help --help
  [[ ${lines[0]} == 'nvcat help - '* ]]
  [ "$output" = "$("$NVCAT" help -h)" ]
  [ "$output" = "$("$NVCAT" help help)" ]
}

@test "help: COMMAND --help, COMMAND -h and help COMMAND print the same; an unknown command fails" {
  for command in completion manpage help; do
    run --separate-stderr "$NVCAT" "$command" --help
    [ "$status" -eq 0 ] && [ -z "$stderr" ]
    [[ ${lines[0]} == "nvcat $command - "* ]]
    text=$output
    run "$NVCAT" "$command" -h
    [ "$output" = "$text" ]
    run "$NVCAT" help "$command"
    [ "$output" = "$text" ]
  done
  run "$NVCAT" completions --help
  [[ ${lines[0]} == 'nvcat completion - '* ]]
  run "$NVCAT" -h
  [ "$output" = "$("$NVCAT" --help)" ]
  [ "$output" = "$("$NVCAT" help)" ]
  run --separate-stderr "$NVCAT" help nosuch
  [ "$status" -eq 2 ]
  [ -z "$output" ]
  [[ $stderr == "nvcat: unknown command or topic 'nosuch'"* ]]
  run "$ROOT/nvcat-dispatch" -h
  [ "$status" -eq 0 ]
  [ "$output" = "$("$ROOT/nvcat-dispatch" --help)" ]
  [[ ${lines[0]} == 'nvcat-dispatch - '* ]]
}

@test "help: a file named help, completion or manpage still opens alone; help COMMAND is help" {
  cd "$BATS_TEST_TMPDIR"
  for name in help completion manpage; do
    printf 'FILE_NAMED_%s\n' "$name" > "$name"
    run --separate-stderr "$NVCAT" --paging=never --filetype text --columns 40 "$name"
    [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
    [[ $output == *FILE_NAMED_$name* ]]
  done
  run "$NVCAT" help manpage
  [[ ${lines[0]} == 'nvcat manpage - '* ]]
}

@test "help: width from FZF_PREVIEW_COLUMNS, then COLUMNS, at most 100; 80 when unknown" {
  widest() { awk '{ if (length > n) n = length } END { print n }'; }
  [ "$("$NVCAT" --help | widest)" -le 80 ]
  [ "$("$NVCAT" --help | widest)" -gt 70 ]
  [ "$(COLUMNS=200 "$NVCAT" --help | widest)" -le 100 ]
  [ "$(COLUMNS=200 "$NVCAT" --help | widest)" -gt 90 ]
  [ "$(COLUMNS=200 FZF_PREVIEW_COLUMNS=60 "$NVCAT" --help | tail -n +2 | grep -vE '^  (nvcat|git|fzf) ' | widest)" -le 60 ]  # An example's command cannot wrap.
  [ "$(COLUMNS=60 "$ROOT/nvcat-dispatch" --help | tail -n +2 | grep -vE '^  (nvcat-dispatch|fzf) ' | widest)" -le 60 ]
}

@test "help: color on a terminal or with CLICOLOR_FORCE, none with NO_COLOR, in the same layout" {
  unset NO_COLOR
  run "$NVCAT" --help
  [[ $output != *$'\e'* ]]
  plain=$output
  for given in 'CLICOLOR_FORCE=1 --help' 'CLICOLOR_FORCE=0 --color=always --help' 'CLICOLOR_FORCE=0 --help --color always'; do
    # shellcheck disable=SC2086
    run env ${given%% *} "$NVCAT" ${given#* }
    [ "$status" -eq 0 ]
    [[ $output == *$'\e[1mSwitches:\e[0m'* ]]
    [[ $output == *$'  \e[36m-p\e[0m \e[2mWHEN\e[0m, \e[36m--paging\e[0m=\e[2mWHEN\e[0m'* ]]
    [ "$(sed 's/\x1b\[[0-9;]*m//g' <<<"$output")" = "$plain" ]
  done
  run env NO_COLOR=1 CLICOLOR_FORCE=1 "$NVCAT" --help
  [[ $output != *$'\e'* ]]
  run env CLICOLOR_FORCE=1 "$NVCAT" --color=never --help
  [[ $output != *$'\e'* ]]
  run env CLICOLOR_FORCE=1 "$ROOT/nvcat-dispatch" --help
  [[ $output == *$'\e[1mSwitches:\e[0m'* ]]
  # On a terminal.
  run python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import nvcat_help
class Tty:
  def isatty(self): return True
print(nvcat_help.wants_color([], {}, Tty()), nvcat_help.wants_color([], {"NO_COLOR": "1"}, Tty()))' "$ROOT"
  [ "$output" = "True False" ]
}

@test "help: reads no config, needs no Neovim and imports none of nvcat_cli" {
  printf 'not = [valid toml\n' > "$BATS_TEST_TMPDIR/broken.toml"
  for arguments in --help 'completion --help' 'help manpage' 'help never' 'help markdown' 'help --list'; do
    # shellcheck disable=SC2086
    run --separate-stderr env -i HOME="$BATS_TEST_TMPDIR" PATH=/nonexistent NVCAT_CONFIG="$BATS_TEST_TMPDIR/broken.toml" \
      /usr/bin/python3 -X importtime "$NVCAT" $arguments
    [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
    [[ $output == nvcat* || $arguments == 'help --list' ]]
    ignored='filetypes|'
    [[ $arguments == 'help '[mn-]* ]] && ignored=  # Topics read the filetype tables.
    ! grep -E "\| +(nvcat_cli|msgpack|tomllib|${ignored}argparse)\$" <<<"$stderr"
  done
  # nvcat_cli answers help too, for code that imports it.
  run --separate-stderr env NVCAT_CONFIG="$BATS_TEST_TMPDIR/broken.toml" python3 -c \
    'import sys; sys.path.insert(0, sys.argv[1]); sys.argv = ["nvcat", "--help"]; import nvcat_cli; sys.exit(nvcat_cli.main())' "$ROOT"
  [ "$status" -eq 0 ]
  [[ ${lines[0]} == 'nvcat - '* ]]
}

@test "help: every help is fast: a warning above 300 ms, a failure above 2 s" {
  for arguments in '--help' 'completion --help' 'manpage --help' 'help completion' 'help --help' 'help never' \
    'help markdown' 'help --list' 'DISPATCH --help'; do
    command=("$NVCAT")
    [[ $arguments == DISPATCH* ]] && command=("$ROOT/nvcat-dispatch") arguments=${arguments#DISPATCH }
    "${command[@]}" $arguments >/dev/null  # Bytecode first.
    start=$(date +%s%N)
    # shellcheck disable=SC2086
    "${command[@]}" $arguments >/dev/null
    elapsed=$((($(date +%s%N) - start) / 1000000))
    if ((elapsed > 2000)); then
      echo "${command[*]} $arguments took $elapsed ms"
      return 1
    fi
    ((elapsed <= 300)) || echo "# warning: ${command[*]##*/} $arguments took $elapsed ms" >&3
  done
}

@test "man pages: every switch and command, and groff reads them without a warning" {
  run python3 "$CHECK" manpages
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  run "$NVCAT" manpage
  [[ ${lines[0]} == '.TH NVCAT 1 '* ]]
  [ "$output" = "$("$NVCAT" manpage nvcat)" ]
  run "$NVCAT" manpage nvcat-dispatch
  [[ ${lines[0]} == '.TH NVCAT\-DISPATCH 1 '* ]]
  run "$NVCAT" manpage bat
  [ "$status" -eq 2 ]
}

@test "just man writes both pages, current" {
  command -v just >/dev/null || skip "just is not installed"
  run env PREFIX="$BATS_TEST_TMPDIR/prefix" just --justfile "$ROOT/justfile" man
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  "$NVCAT" manpage | diff - "$BATS_TEST_TMPDIR/prefix/share/man/man1/nvcat.1"
  "$NVCAT" manpage nvcat-dispatch | diff - "$BATS_TEST_TMPDIR/prefix/share/man/man1/nvcat-dispatch.1"
}

@test "README.md's help blocks are current (just docs rewrites them)" {
  run python3 "$ROOT/nvcat_help.py" --readme --check
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}
