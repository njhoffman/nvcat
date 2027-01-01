#!/usr/bin/env bats
# The built-in Neovim pager (--pager nvim, the default): keys, resize, signals, stdin, the auto-mode probe,
# and selecting it or an external pager through --pager, NVCAT_PAGER, and the config file.

bats_require_minimum_version 1.5.0

setup() {
  ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  NVCAT=$ROOT/nvcat
  HELPERS=$BATS_TEST_DIRNAME/helpers
  FIXTURES=$BATS_TEST_DIRNAME/fixtures
  unset NVIM FZF_PREVIEW_COLUMNS FZF_PREVIEW_LINES NVCAT_PAGER
  export NVCAT_CONFIG=$BATS_TEST_TMPDIR/config.toml
  DOCUMENT=$BATS_TEST_TMPDIR/pager.md
  { echo '# PAGER_TOP'; echo
    for i in $(seq 1 30); do echo "- item $i"; done
    echo; echo 'PAGER_MIDDLE'; echo
    for i in $(seq 31 60); do echo "- item $i"; done
    echo; echo 'PAGER_BOTTOM'; } > "$DOCUMENT"
}

session() {
  run timeout 60 python3 "$HELPERS/pager_session.py" "$@"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  [ "$output" = ok ]
}

@test "renders without raw Markdown; G, gg, search, space and q work" {
  session keys "$DOCUMENT"
}

@test "a link whose URL has control bytes sends no escapes; clean links stay links" {
  doc=$BATS_TEST_TMPDIR/evil.md
  printf '%b\n\n' '[one](http://a.example/\e]0;PWNED\ab)' '[two](http://b.example/\aPWNED)' \
    '[three](http://c.example/\xc2\x9dPWNED)' \
    '[spaced](<http://sp.example/a b>) [accent](http://ac.example/caf\xc3\xa9)' \
    '[script](javascript:alert)' '[fine](http://ok.example/)' 'END_LINKS' > "$doc"
  session unsafe-links "$doc" --paging=always
  # A byte that is not UTF-8 has Neovim read the whole file as Latin-1, so it is a document of its own.
  printf '%b\n\n' '[four](http://d.example/\x9dPWNED)' '[fine](http://ok.example/)' 'END_LINKS' > "$doc"
  session unsafe-links "$doc" --paging=always
}

@test "with color off the nvim pager gives way to less, whose text has no color" {
  NO_COLOR=1 session no-color "$DOCUMENT" --paging=always
}

@test "--syntax regex reaches the pager: raw Markdown with Vim's syntax" {
  session regex "$DOCUMENT" --syntax regex
}

@test "a broken highlights query is shown as a notification and the file falls back to regex syntax" {
  broken=$BATS_TEST_TMPDIR/broken
  mkdir -p "$broken/queries/lua"
  echo '(no_such_node) @keyword' > "$broken/queries/lua/highlights.scm"
  { echo '-- PAGER_TOP'; for i in $(seq 1 40); do echo "local x$i = \"item $i\""; done; } > "$BATS_TEST_TMPDIR/pager.lua"
  NVCAT_PARSER_DIR=$broken session warning "$BATS_TEST_TMPDIR/pager.lua"
  # The same file through the renderer reports the regex engine, so the pager is not the only evidence.
  NVCAT_PARSER_DIR=$broken run --separate-stderr "$NVCAT" --paging=never --timings-json "$BATS_TEST_TMPDIR/pager.lua"
  [[ $stderr == *'"engine": "syntax"'* ]]
}

@test "--follow shows appended lines, pauses while scrolled up, resumes on G, and reloads a truncated file" {
  session follow "$DOCUMENT" --follow
}

@test "the pager parses synchronously, except with --follow" {
  # Asynchronous parsing loses paragraphs' inline trees after a jump (see M.setup in profile.lua). The pager may
  # write only its own temporary directory, so pager_init shows the setting on screen.
  cat > "$BATS_TEST_TMPDIR/init.lua" <<'LUA'
return { apply = function()
  local value = tostring(vim.g._ts_force_sync_parsing)
  vim.defer_fn(function() vim.api.nvim_echo({ { "SYNC_PARSING=" .. value } }, false, {}) end, 200)
end }
LUA
  PAGER_EXPECT=SYNC_PARSING=true NVCAT_PAGER_INIT=$BATS_TEST_TMPDIR/init.lua session shows "$DOCUMENT" --paging=always
  PAGER_EXPECT=SYNC_PARSING=nil NVCAT_PAGER_INIT=$BATS_TEST_TMPDIR/init.lua session shows "$DOCUMENT" --follow
}

@test "Alt-f starts and stops following a file; stdin has nothing to follow" {
  session tail-toggle "$DOCUMENT" --paging=always --statusline=none
  # With a status line, it says so there: the line is "|" once tail is off.
  NVCAT_NERD_FONT=0 PAGER_TAIL_OFF='|' session tail-toggle "$DOCUMENT" --paging=always --statusline='{tail}|'
  PAGER_STEPS='[["\u001bf", "tail needs a file, not stdin"], ["q", null]]' STDIN_FILE=$DOCUMENT \
    session steps - --paging=always
}

@test "--follow keeps a non-Markdown file's highlighting when it reloads" {
  json=$BATS_TEST_TMPDIR/follow.json
  printf '["KEEP_COLOR", 1]\n' > "$json"
  session follow-colors "$json" --follow
}

@test "following that stops between a change and its reload stays stopped, and leaves the next document alone" {
  cd "$BATS_TEST_TMPDIR"
  echo one > a.log
  echo two > b.log
  cat > stop.lua <<'LUA'
local M = nvcat
M.rendered, M.filetype, M.lang, M.syntax = false, "text", "text", "regex"
local watchers, new = 0, vim.uv.new_fs_event
vim.uv.new_fs_event = function()
  watchers = watchers + 1
  return new()
end
local function append(text)
  local handle = assert(io.open("a.log", "a"))
  handle:write(text)
  handle:close()
end
vim.cmd("edit a.log")
local tail = M.follow("a.log")
-- The event arrives, but what it queues has not run yet: uv.run() does not run scheduled functions.
append("changed\n")
vim.uv.sleep(50)
vim.uv.run("nowait")
tail.stop()
vim.cmd("edit b.log")
M.signature = "b.log's"
vim.wait(200)
append("again\n")
vim.wait(1500) -- Past the timer's second.
io.write(("watchers %d, signature %s, shows %s"):format(watchers, M.signature, vim.api.nvim_buf_get_lines(0, 0, -1, false)[1]))
LUA
  run timeout -s KILL 30 "${NVCAT_NVIM:-nvim}" --headless --noplugin -n -i NONE -u "$ROOT/profile.lua" -c 'luafile stop.lua' -c 'qa!'
  [ "$output" = "watchers 1, signature b.log's, shows two" ] || { echo "$output"; return 1; }
}

@test "--follow keeps a UTF-8 file's characters when a byte that is not UTF-8 is written" {
  cd "$BATS_TEST_TMPDIR"
  { echo 'café ✓'; } > a.log
  cat > utf8.lua <<'LUA'
local M = nvcat
M.rendered, M.filetype, M.lang, M.syntax = false, "text", "text", "regex"
vim.cmd("edit a.log")
M.utf8 = false
M.follow("a.log")
for _, text in ipairs({ "bad \255 byte\n", "später\n" }) do
  local lines = vim.api.nvim_buf_line_count(0)
  local handle = assert(io.open("a.log", "a"))
  handle:write(text)
  handle:close()
  vim.wait(5000, function() return vim.api.nvim_buf_line_count(0) > lines end, 5)
end
local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
io.write(lines[1], " ", lines[2] == "bad \255 byte" and "kept" or lines[2], " ", lines[3])
LUA
  run timeout -s KILL 30 "${NVCAT_NVIM:-nvim}" --headless --noplugin -n -i NONE -u "$ROOT/profile.lua" -c 'luafile utf8.lua' -c 'qa!'
  [ "$output" = 'café ✓ kept später' ] || { echo "$output"; return 1; }
}

@test "--follow refuses stdin, an external pager, a viewport and a pipe in one line" {
  run --separate-stderr "$NVCAT" --follow - < "$DOCUMENT"
  [ "$status" -eq 1 ] && [ "$stderr" = 'nvcat: --follow needs a file, not stdin' ]
  run --separate-stderr "$NVCAT" --follow --pager less "$DOCUMENT"
  [ "$status" -eq 1 ] && [ "$stderr" = 'nvcat: --follow needs the nvim pager (--pager nvim)' ]
  run --separate-stderr "$NVCAT" --follow --lines 5 "$DOCUMENT"
  [ "$status" -eq 1 ] && [[ $stderr == 'nvcat: --follow pages the whole file;'* ]]
  run --separate-stderr "$NVCAT" --follow "$DOCUMENT"
  [ "$status" -eq 1 ] && [ "$stderr" = 'nvcat: --follow needs a terminal on stdout' ]
}

@test "-t and --tail are --follow, and -t follows a file in the pager" {
  for flag in -t --tail; do
    run --separate-stderr "$NVCAT" "$flag" - < "$DOCUMENT"
    [ "$status" -eq 1 ] && [ "$stderr" = 'nvcat: --follow needs a file, not stdin' ]
  done
  session follow "$DOCUMENT" -t
}

@test "--follow pages a file over the 10 MiB render limit" {
  big=$BATS_TEST_TMPDIR/big.log
  { echo 'PAGER_TOP'; head -c $((11 * 1024 * 1024)) /dev/zero | tr '\0' 'x' | fold -w 100; echo; echo 'PAGER_BOTTOM'; } > "$big"
  run timeout 60 python3 "$HELPERS/pager_session.py" follow-open "$big" --follow
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "a terminal resize redraws" {
  session resize "$DOCUMENT"
}

@test "SIGTERM while paging exits 130 and leaves no Neovim behind" {
  session term "$DOCUMENT"
}

@test "SIGHUP while paging leaves no Neovim behind" {
  session hup "$DOCUMENT"
}

@test "a document on stdin is paged with keys from the terminal" {
  STDIN_FILE=$DOCUMENT session keys -
}

@test "auto prints a document that fits the terminal instead of opening the pager" {
  run timeout 30 script -qec "stty rows 20 cols 80; '$NVCAT' '$FIXTURES/markdown/sample.md'; echo rc=\$?" /dev/null < /dev/null
  [[ $output == *Title* ]]
  [[ $output == *rc=0* ]]
  [[ $output != *$'\e[?1049h'* ]]  # Neovim's TUI switches to the alternate screen; printing does not.
}

@test "a document clearly taller than the terminal opens the pager without rendering it first" {
  # A Neovim that says how it was started (it cannot write a file): the first screen is nvim --embed, the pager is not.
  printf '#!/bin/sh\ncase "$*" in *--version*) exec nvim "$@" ;; *--embed*) echo probed >&2 ;; *) echo paged ;; esac\n' \
    >"$BATS_TEST_TMPDIR/nvim"
  chmod +x "$BATS_TEST_TMPDIR/nvim"
  for case in "10 text paged" "9 text probed" "41 markdown paged" "40 markdown probed"; do
    read -r count filetype expected <<<"$case"
    seq 1 "$count" >"$BATS_TEST_TMPDIR/file"
    run script -qec "stty rows 10 cols 80; env -u NVIM -u FZF_PREVIEW_LINES -u FZF_PREVIEW_COLUMNS '$NVCAT' --nvim '$BATS_TEST_TMPDIR/nvim' --filetype $filetype '$BATS_TEST_TMPDIR/file'" /dev/null
    [[ $output == *$expected* ]] || { echo "$case: $output"; return 1; }
  done
}

@test "a document as tall as the terminal is paged, since the prompt would scroll its first row away; one row less is printed" {
  for case in "9 printed" "10 paged"; do
    seq 1 "${case% *}" > "$BATS_TEST_TMPDIR/file"
    printf '#!/bin/sh\ncase "$*" in *--version*|*--embed*) exec nvim "$@" ;; *) echo paged ;; esac\n' > "$BATS_TEST_TMPDIR/nvim"
    chmod +x "$BATS_TEST_TMPDIR/nvim"
    # Markdown, whose lines alone do not decide it: each number is a paragraph line of its own row.
    run script -qec "stty rows 10 cols 80; env -u NVIM -u FZF_PREVIEW_LINES -u FZF_PREVIEW_COLUMNS '$NVCAT' --nvim '$BATS_TEST_TMPDIR/nvim' --filetype markdown '$BATS_TEST_TMPDIR/file'" /dev/null
    if [[ $output == *paged* ]]; then result=paged; else result=printed; fi
    [ "$result" = "${case#* }" ] || { echo "$case: $output"; return 1; }
  done
}

@test "several files: a binary one is a notice in the pager, not its bytes" {
  several_init
  printf 'BINARY_BYTES\0\1\2\n' > second.bin
  NVCAT_NERD_FONT=0 PAGER_FIRST='file 1/2' PAGER_ABSENT='BINARY_BYTES' \
    PAGER_STEPS='[["L", "binary input"], ["\u0005", "nothing to edit"], ["H", "PAGER_TOP"], ["q", null]]' \
    session steps second.bin "$DOCUMENT"
}

@test "always opens the pager even for a short non-Markdown file, and q quits" {
  run timeout 30 bash -c "{ sleep 2; printf q; } | script -qec \"stty rows 20 cols 80; '$NVCAT' --paging=always '$FIXTURES/kdl/config.kdl'; echo rc=\\\$?\" /dev/null"
  [[ $output == *$'\e[?1049h'* ]]
  [[ $output == *package* ]]
  [[ $output == *rc=0* ]]
}

@test "always without a terminal prints the complete document" {
  run --separate-stderr "$NVCAT" --columns 80 --paging=always "$DOCUMENT"
  [ "$status" -eq 0 ]
  [[ $output == *PAGER_BOTTOM* ]]
}

@test "the pager never modifies the source file" {
  before=$(stat -c '%Y %s' "$DOCUMENT"; sha256sum < "$DOCUMENT")
  session keys "$DOCUMENT"
  after=$(stat -c '%Y %s' "$DOCUMENT"; sha256sum < "$DOCUMENT")
  [ "$before" = "$after" ]
}

pager_command() {
  # An external pager that marks its output on stdout (Landlock lets it write only in the run directory).
  echo "sh -c 'echo ==PAGED==; cat'"
}

externally_paged() { [ "${lines[0]}" = ==PAGED== ] && [[ $output == *PAGER_BOTTOM* ]]; }

@test "--pager with a command line uses that external pager" {
  run "$NVCAT" --columns 80 --paging=always --pager "$(pager_command)" "$DOCUMENT"
  externally_paged
}

@test "NVCAT_PAGER selects an external pager" {
  NVCAT_PAGER=$(pager_command) run "$NVCAT" --columns 80 --paging=always "$DOCUMENT"
  externally_paged
}

@test "the config file's pager key selects an external pager" {
  printf "pager = \"%s\"\n" "$(pager_command | sed 's/"/\\"/g')" > "$NVCAT_CONFIG"
  run "$NVCAT" --columns 80 --paging=always "$DOCUMENT"
  externally_paged
}

@test "--pager nvim overrides an external NVCAT_PAGER" {
  # The keys scenario only passes in the Neovim pager.
  NVCAT_PAGER=$(pager_command) session keys "$DOCUMENT"
}

@test "--pager less runs less -R" {
  mkdir "$BATS_TEST_TMPDIR/bin"
  printf '#!/bin/sh\necho "==PAGED== $*"\ncat\n' > "$BATS_TEST_TMPDIR/bin/less"
  chmod +x "$BATS_TEST_TMPDIR/bin/less"
  PATH=$BATS_TEST_TMPDIR/bin:$PATH run "$NVCAT" --columns 80 --paging=always --pager less "$DOCUMENT"
  [ "${lines[0]}" = '==PAGED== -R' ]
  [[ $output == *PAGER_BOTTOM* ]]
}

@test "--check reports the pager and its source" {
  run "$NVCAT" --check
  [[ $output == *'pager            nvim  [default]'* ]]
  NVCAT_PAGER=less run "$NVCAT" --check
  [[ $output == *'pager            less  [NVCAT_PAGER]'* ]]
}

# A pager_init whose K shows the pager's state on a freshly drawn screen, since Neovim sends only the cells that change.
state_init() {
  cat > "$BATS_TEST_TMPDIR/state.lua" <<'LUA'
return { apply = function()
  vim.keymap.set("n", "K", function()
    vim.cmd("redraw!")
    local state = ("STATE wrap=%s hls=%s lines=%d ls=%d"):format(vim.wo.wrap, vim.v.hlsearch, vim.api.nvim_buf_line_count(0),
      vim.o.laststatus)
    vim.api.nvim_echo({ { state } }, false, {})
  end, { buffer = true })
end }
LUA
  export NVCAT_PAGER_INIT=$BATS_TEST_TMPDIR/state.lua
}

@test "keys that would edit do nothing and say nothing; Ctrl-d quits" {
  state_init
  PAGER_STEPS='[["ixXoOaApPdddD.~JsSrcc<>=gugUgJ", null], ["K", "lines=67"],
    ["Vjd", null], ["\u001b", null], ["K", "lines=67"], ["\u0004", null]]' \
    PAGER_ABSENT="E21" session steps "$DOCUMENT" --paging=always
  [ "$(sha1sum < "$DOCUMENT")" = "$(cd "$BATS_TEST_TMPDIR" && sha1sum < pager.md)" ]
}

@test "a table on the first line has its top border in the pager, also back at the top and from another file" {
  export NVCAT_BACKGROUND=dark
  printf '| TOPNAME | b |\n|---|---|\n| 1 | 2 |\n\n' | cat - "$DOCUMENT" > "$BATS_TEST_TMPDIR/table.md"
  export PAGER_FIRST='┌'
  PAGER_STEPS='[["G", "PAGER_BOTTOM"], ["gg", "┌"], ["40j", null], ["50k", "┌"], ["q", null]]' \
    session steps "$BATS_TEST_TMPDIR/table.md" --paging=always
  PAGER_STEPS='[["L", "PAGER_TOP"], ["H", "┌"], ["q", null]]' \
    session steps "$DOCUMENT" "$BATS_TEST_TMPDIR/table.md" --paging=always  # The helper opens the last file first.
}

@test "a long table of wrapped rows scrolls row by row; a row's own text shows for a search and a selection only" {
  "${NVCAT_NVIM:-nvim}" --headless --clean +'exe has("nvim-0.13") ? "cquit 0" : "cquit 1"' || skip "Neovim before 0.13 wraps concealed text too"
  local table=$BATS_TEST_TMPDIR/table.md
  { printf '# PAGER_TOP\n\n| n | text |\n|---|---|\n'
    for i in $(seq 1 25); do echo "| R$i | this row has more words than there is room for on a line, so that it has to take two, number$i |"; done
    printf '\nEND\n'; } > "$table"
  for keys in '["f", null], ["f", null], ["f", null], ["f", null], ["f", null], ["f", null]' \
    '["9j", null], ["5j", null], ["5j", null], ["5j", null], ["5j", null], ["5j", null]'; do
    PAGER_DUMP=$BATS_TEST_TMPDIR/dump PAGER_ABSENT='| R' PAGER_STEPS="[$keys, [\"q\", null]]" session steps "$table" --paging=always
    [ "$(grep -ao 'number[0-9]*' "$BATS_TEST_TMPDIR/dump" | sort -u | wc -l)" -eq 25 ]
  done
  PAGER_STEPS='[["/number7\r", "| R7 |"], ["\u001b", "│"], ["V", "| R7 |"], ["\u001b", "│"], ["q", null]]' session steps "$table" --paging=always
}

@test "a g that waits long for its second key still edits nothing" {
  # Past Neovim's 'timeoutlen' of a second, gu was no longer the mapping to nothing but the command, which took the q as well.
  slow='["", null], ["", null], ["", null]'
  PAGER_STEPS="[[\"g\", null], $slow, [\"u\", null], [\"q\", null]]" PAGER_ABSENT="E21" \
    session steps "$DOCUMENT" --paging=always
}

@test "Alt-Shift-{ quits" {
  PAGER_STEPS='[["\u001b{", null]]' session steps "$DOCUMENT" --paging=always
}

@test "Esc clears search highlights and Alt-w turns wrapping off and on" {
  state_init
  PAGER_STEPS='[["/item\r", null], ["K", "STATE wrap=true hls=1"], ["\u001b", null], ["K", "STATE wrap=true hls=0"],
    ["\u001bw", null], ["K", "STATE wrap=false hls=0"], ["\u001bw", null], ["K", "STATE wrap=true hls=0"], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always
}

@test "Ctrl-o quits and prints the document as --cat does, also with --follow and from stdin" {
  PAGER_STEPS='[["\u000f", null]]' PAGER_AFTER=PAGER_MIDDLE session steps "$DOCUMENT" --paging=always
  PAGER_STEPS='[["\u000f", null]]' PAGER_AFTER=PAGER_MIDDLE PAGER_FIRST=PAGER_BOTTOM session steps "$DOCUMENT" --follow
  PAGER_STEPS='[["\u000f", null]]' PAGER_AFTER=PAGER_MIDDLE STDIN_FILE=$DOCUMENT session steps - --paging=always
}

@test "Ctrl-e edits the file at the pager's line, then pages the saved file where it was" {
  cat > "$BATS_TEST_TMPDIR/editor" <<'SH'
#!/bin/sh
printf '%s\n' "$*" > "$EDITOR_ARGS"
printf 'EDITED_LINE\n' >> "$3"
SH
  chmod +x "$BATS_TEST_TMPDIR/editor"
  export EDITOR_ARGS=$BATS_TEST_TMPDIR/args NVCAT_EDITOR="$BATS_TEST_TMPDIR/editor"
  PAGER_STEPS='[["G", "PAGER_BOTTOM"], ["\u0005", "item 47"], ["G", "seen:EDITED_LINE"], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always
  [ "$(cat "$EDITOR_ARGS")" = "+67 -- $DOCUMENT" ]
  # Twice, with Ctrl-o last: each pager is a new one, and Ctrl-o still prints.
  PAGER_STEPS='[["\u0005", null], ["\u0005", null], ["\u000f", null]]' PAGER_AFTER=EDITED_LINE session steps "$DOCUMENT" --paging=always
  [ "$(grep -c EDITED_LINE "$DOCUMENT")" -eq 3 ] && [ "$(cat "$EDITOR_ARGS")" = "+1 -- $DOCUMENT" ]
  PAGER_STEPS='[["\u0005", "nothing to edit"], ["q", null]]' STDIN_FILE=$DOCUMENT session steps - --paging=always
}

@test "the status line shows the file, the position and what is on; Alt-s hides it" {
  state_init
  NVCAT_NERD_FONT=0 PAGER_FIRST=pager.md PAGER_STEPS='[["G", "Bot"], ["gg", "Top"], ["\u001bf", "tail"],
    ["/item 3\r", "[1/11]"], ["\u001bw", null], ["K", "STATE wrap=false"], ["\u001bs", null], ["K", "ls=0"],
    ["\u001bs", null], ["K", "ls=2"], ["q", null]]' session steps "$DOCUMENT" --paging=always
}

@test "--statusline takes a format of tokens, none and powerline; a bad one is refused in one line" {
  state_init
  PAGER_FIRST="pager.md>>" PAGER_STEPS='[["G", "67 of 67"], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always --statusline='<<{line} of {lines}, {file}>>'
  PAGER_STEPS='[["K", "ls=0"], ["\u001bs", null], ["K", "ls=0"], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always --statusline=none
  PAGER_FIRST=$'\ue0b0' PAGER_STEPS='[["q", null]]' session steps "$DOCUMENT" --paging=always --statusline=powerline
  NVCAT_NERD_FONT=off PAGER_FIRST='markdown |' PAGER_STEPS='[["q", null]]' \
    session steps "$DOCUMENT" --paging=always --statusline=powerline
  run --separate-stderr "$NVCAT" --paging=always --statusline='{line} {nope}' "$DOCUMENT"
  [ "$status" -eq 1 ] && [[ $stderr == 'nvcat: statusline: {nope} is not a token; use {icon} '* ]]
  NVCAT_STATUSLINE=plain run --separate-stderr "$NVCAT" --paging=always "$DOCUMENT"
  [ "$status" -eq 1 ] && [[ $stderr == "nvcat: statusline: 'plain' is not default, full"* ]]
}

@test "the status line draws each token in its own color, from the theme or NvcatStatus<Token>" {
  cat > "$BATS_TEST_TMPDIR/colors.lua" <<'LUA'
return { apply = function()
  vim.api.nvim_set_hl(0, "StatusLine", { fg = "#a0a0a0", bg = "#101010" })
  vim.api.nvim_set_hl(0, "WarningMsg", { fg = "#00f000" })
  vim.api.nvim_set_hl(0, "NvcatStatusFile", { fg = "#f00000" })
end }
LUA
  export NVCAT_PAGER_INIT=$BATS_TEST_TMPDIR/colors.lua
  # The file in its own group's color on the status line's background; tail in the theme's WarningMsg.
  PAGER_FIRST='raw:38;2;240;0;0m' PAGER_STEPS='[["\u001bf", "raw:38;2;0;240;0m"], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always
  PAGER_FIRST='raw:48;2;16;16;16m' PAGER_STEPS='[["q", null]]' session steps "$DOCUMENT" --paging=always
  # powerline: the indicators in their colors, in the C blocks.
  PAGER_FIRST=pager.md PAGER_STEPS='[["\u001bf", "raw:38;2;0;240;0m"], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always --statusline=powerline
}

@test "--scrollbar shows where the view is, with a mark for each search match, and not for a file in view" {
  PAGER_STEPS='[["G", "░"], ["gg/PAGER_BOTTOM\r", "⠂"], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always --scrollbar
  printf '# PAGER_TOP\n\nshort\n' > "$BATS_TEST_TMPDIR/short.md"
  PAGER_STEPS='[["q", null]]' PAGER_ABSENT=░ session steps "$BATS_TEST_TMPDIR/short.md" --paging=always --scrollbar
}

@test "the scrollbar is on by default; its search marks grow with the matches, and an m mark shows its letter" {
  local file=$BATS_TEST_TMPDIR/marks.txt
  { echo PAGER_TOP; echo 'needle needle needle'; seq 300; echo 'Needle'; seq 300; echo 'needle needle needle needle needle needle needle'; echo PAGER_BOTTOM; } > "$file"
  PAGER_STEPS='[["/needle\r", "⠇"], ["\u001b", null], ["gg/needle\r", "⠿"], ["mQj", "Q"], ["q", null]]' \
    session steps "$file" --paging=always
  # smartcase: with a capital, only the one line matches.
  PAGER_STEPS='[[":set ignorecase smartcase\r", null], ["/Needle\r", "⠂"], ["q", null]]' PAGER_ABSENT=⠿ session steps "$file" --paging=always
  PAGER_STEPS='[["G", "PAGER_BOTTOM"], ["q", null]]' PAGER_ABSENT=░ session steps "$file" --paging=always --no-scrollbar
}

@test "Alt-n shows line numbers, relative but for the cursor's, in each of several files and after Ctrl-e, and hides them" {
  cat > "$BATS_TEST_TMPDIR/numbers.lua" <<'LUA'
return { apply = function()
  vim.keymap.set("n", "K", function()
    vim.api.nvim_echo({ { ("NUMBERS %s %s cursorline=%s width=%d"):format(vim.wo.number, vim.wo.relativenumber,
      vim.wo.cursorlineopt, vim.fn.getwininfo(vim.api.nvim_get_current_win())[1].textoff) } }, false, {})
  end, { buffer = true })
end }
LUA
  printf 'pager_init = "%s"\n' "$BATS_TEST_TMPDIR/numbers.lua" > "$NVCAT_CONFIG"
  PAGER_STEPS='[["K", "NUMBERS false false"], ["\u001bn", null], ["K", "NUMBERS true true cursorline=number width=4"], ["\u001bn", null], ["K", "NUMBERS false false"], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always
  printf 'one\n%.0s' {1..60} > "$BATS_TEST_TMPDIR/a.txt"; printf 'two\n%.0s' {1..60} > "$BATS_TEST_TMPDIR/b.txt"
  printf '#!/bin/sh\nexit 0\n' > "$BATS_TEST_TMPDIR/editor"; chmod +x "$BATS_TEST_TMPDIR/editor"
  export NVCAT_NERD_FONT=0 PAGER_FIRST='file 1/2' NVCAT_EDITOR=$BATS_TEST_TMPDIR/editor
  PAGER_STEPS='[["\u001bn", "  1 "], ["L", null], ["K", "NUMBERS true true"], ["\u0005", "file 2/2"], ["K", "NUMBERS true true"], ["H", null], ["K", "NUMBERS true true"], ["q", null]]' \
    session steps "$BATS_TEST_TMPDIR/a.txt" "$BATS_TEST_TMPDIR/b.txt" --paging=always
}

@test "a cursorline that pager_init sets stays on in each of several files, with line numbers and without" {
  cat > "$BATS_TEST_TMPDIR/line.lua" <<'LUA'
return { apply = function()
  vim.o.cursorline, vim.o.cursorlineopt = true, "both"
  vim.keymap.set("n", "K", function()
    vim.api.nvim_echo({ { ("LINE %s %s %s"):format(vim.wo.cursorline, vim.wo.cursorlineopt, vim.wo.number) } }, false, {})
  end, { buffer = true })
end }
LUA
  printf 'pager_init = "%s"\n' "$BATS_TEST_TMPDIR/line.lua" > "$NVCAT_CONFIG"
  printf 'one\n%.0s' {1..60} > "$BATS_TEST_TMPDIR/a.txt"
  export NVCAT_NERD_FONT=0 PAGER_FIRST='file 1/2'
  PAGER_STEPS='[["K", "LINE true both false"], ["\u001bn", null], ["K", "LINE true both true"], ["L", null], ["K", "LINE true both true"], ["\u001bn", null], ["K", "LINE true both false"], ["H", null], ["K", "LINE true both false"], ["q", null]]' \
    session steps "$BATS_TEST_TMPDIR/a.txt" "$DOCUMENT" --paging=always
}

@test "Ctrl-/ lists the keys, with pager_init's, and closes with q; Alt-b hides and shows the scrollbar" {
  cat > "$BATS_TEST_TMPDIR/init.lua" <<'LUA'
return { apply = function()
  vim.keymap.set("n", "<M-x>", "<Cmd>echo 1<CR>", { buffer = true, desc = "INIT_DESCRIBED" })
  vim.keymap.set("n", "f", "<Plug>(InitForwards)", { buffer = true, remap = true })
end }
LUA
  printf 'pager_init = "%s"\n' "$BATS_TEST_TMPDIR/init.lua" > "$NVCAT_CONFIG"
  PAGER_STEPS='[["\u001f", "j k scroll"], ["\u001b[47;6u", null], ["G", "PAGER_BOTTOM"], ["\u001b[47;6u", "Keys"], [" ", "INIT_DESCRIBED"], ["\u001b", null], ["gg", "PAGER_TOP"], ["\u001b?", "Keys"], [" ", "InitForwards"], ["q", null], ["G", "PAGER_BOTTOM"], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always
  # Scrolling stops with the last line at the bottom: from there a few lines up is the top again.
  PAGER_STEPS='[["\u001f", "Keys"], ["  jjjj\u0006G", "Set mark a"], ["ztkkkkkkkkkk", "nvcat"], ["q", null], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always
  PAGER_STEPS='[["\u001bb", "░"], ["\u001f", "Scrollbar on or off"], ["q", null], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always --no-scrollbar
  several_init
  export NVCAT_NERD_FONT=0 PAGER_FIRST='file 1/3'
  # The status line keeps the file's position; and in the second file the list is the same.
  PAGER_STEPS='[["L", "file 2/3"], ["\u001f", "Quit and print all the files"], ["q", null], ["L", "file 3/3"], ["q", null]]' \
    session steps third.md "$DOCUMENT" second.toml
}

@test "the config file sets the status line, scrollbar, wrapping and icons; --no-scrollbar wins" {
  state_init
  printf 'statusline = "[{lines}]"\nscrollbar = true\nwrap = false\nnerd_font = false\n' > "$NVCAT_CONFIG"
  PAGER_FIRST='[67]' PAGER_STEPS='[["K", "STATE wrap=false"], ["G", "░"], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always
  PAGER_FIRST='[67]' PAGER_STEPS='[["G", "PAGER_BOTTOM"], ["q", null]]' PAGER_ABSENT=░ \
    session steps "$DOCUMENT" --paging=always --no-scrollbar
  printf 'scrollbar = "maybe"\n' > "$NVCAT_CONFIG"
  run --separate-stderr "$NVCAT" --paging=always "$DOCUMENT"
  [ "$status" -eq 1 ] && [[ $stderr == *'scrollbar must be true or false'* ]]
}

@test "gx opens the link at the cursor once, outside the sandbox with the user's environment; other schemes stay closed" {
  mkdir "$BATS_TEST_TMPDIR/bin"
  export OPENED=$BATS_TEST_TMPDIR/opened XDG_CONFIG_HOME=$BATS_TEST_TMPDIR/xdg
  printf '#!/bin/sh\necho "$# $1 $XDG_CONFIG_HOME" >> "$OPENED"\nsleep 1\n' > "$BATS_TEST_TMPDIR/bin/xdg-open"
  chmod +x "$BATS_TEST_TMPDIR/bin/xdg-open"
  PATH=$BATS_TEST_TMPDIR/bin:$PATH
  { cat "$DOCUMENT"; printf '\n[named](https://example.com/a?b=1&c=$(id)) LINK_ONE\n\nftp://example.com/LINK_TWO\n'; } > "$BATS_TEST_TMPDIR/links.md"
  steps='[["G", "LINK_TWO"], ["gx", "not a link that gx may open"], ["2k0l", null], ["gx", "opening https://example.com"], ["q", null]]'
  opened() {
    for _ in $(seq 1 100); do [ -s "$OPENED" ] && break; sleep 0.05; done
    [ "$(cat "$OPENED")" = "1 https://example.com/a?b=1&c=\$(id) $XDG_CONFIG_HOME" ] || { cat "$OPENED"; return 1; }
    rm "$OPENED"
  }
  PAGER_STEPS=$steps session steps "$BATS_TEST_TMPDIR/links.md" --paging=always
  opened
  PAGER_STEPS=$steps STDIN_FILE=$BATS_TEST_TMPDIR/links.md session steps - --paging=always
  opened
  # As the second of several files.
  PAGER_STEPS='[["L", null], '${steps#[} session steps "$BATS_TEST_TMPDIR/links.md" "$DOCUMENT" --paging=always
  opened
}

@test "a link from the pager's sandbox is checked again before it is opened" {
  run python3 -c '
import sys; sys.path.insert(0, sys.argv[1])
import nvcat_cli
nvcat_cli.shutil.which = lambda name: name
nvcat_cli.subprocess.Popen = lambda command, **_: print(*command)
for url in ["https://a.b/c", "file:///etc/passwd", "--help", "https://a\x1b]0;x", ""]:
  nvcat_cli.open_link(url, ["https"])' "$ROOT"
  [ "$output" = 'xdg-open https://a.b/c' ] || { echo "$output"; return 1; }
}

@test "a yank goes to the clipboard, unless it names a register" {
  cat > "$BATS_TEST_TMPDIR/init.lua" <<'LUA'
return { apply = function()
  local count = 0
  local function copy(lines)
    count = count + 1
    vim.schedule(function() vim.api.nvim_echo({ { ("COPIED=%d[%s]"):format(count, lines[1]) } }, false, {}) end)
  end
  local function paste() return {} end
  vim.g.clipboard = { name = "test", copy = { ["+"] = copy, ["*"] = copy }, paste = { ["+"] = paste, ["*"] = paste } }
end }
LUA
  NVCAT_PAGER_INIT=$BATS_TEST_TMPDIR/init.lua session yank "$DOCUMENT" --paging=always
}

@test "a yank pulses in NvcatYank's color, which fades into the background" {
  cat > "$BATS_TEST_TMPDIR/yank.lua" <<'LUA'
return { apply = function()
  vim.api.nvim_set_hl(0, "Normal", { fg = "#ffffff", bg = "#000000" })
  vim.api.nvim_set_hl(0, "NvcatYank", { bg = "#f00000" })
end }
LUA
  # The first color, then one halfway to black; and the yank still reaches the clipboard.
  NVCAT_PAGER_INIT=$BATS_TEST_TMPDIR/yank.lua PAGER_STEPS='[["yy", "raw:48;2;240;0;0m"], ["", "raw:48;2;1"], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always
  # Also in a Neovim that is busy past the first steps of the fade.
  sed -i '/NvcatYank/a vim.api.nvim_create_autocmd("TextYankPost", { callback = function() vim.wait(150) end })' "$BATS_TEST_TMPDIR/yank.lua"
  NVCAT_PAGER_INIT=$BATS_TEST_TMPDIR/yank.lua PAGER_STEPS='[["yy", "raw:48;2;240;0;0m"], ["q", null]]' session steps "$DOCUMENT" --paging=always
}

@test "pager_init runs after the pager's keys, so its mappings win, and its modules come from lua_path" {
  mkdir -p "$BATS_TEST_TMPDIR/lua"
  printf 'return { target = "G" }\n' > "$BATS_TEST_TMPDIR/lua/init_module.lua"
  cat > "$BATS_TEST_TMPDIR/init.lua" <<'LUA'
return { apply = function()
  vim.keymap.set("n", "f", require("init_module").target, { buffer = true, nowait = true })
end }
LUA
  NVCAT_LUA_PATH=$BATS_TEST_TMPDIR/lua NVCAT_PAGER_INIT=$BATS_TEST_TMPDIR/init.lua session init-key "$DOCUMENT" --paging=always
}

@test "a pager_init that fails still opens the document, with one line saying why" {
  printf 'return { apply = function() error("BROKEN_INIT\\nsecond line") end }\n' > "$BATS_TEST_TMPDIR/init.lua"
  NVCAT_PAGER_INIT=$BATS_TEST_TMPDIR/init.lua session init-broken "$DOCUMENT" --paging=always
  printf 'this is not Lua (\n' > "$BATS_TEST_TMPDIR/init.lua"
  NVCAT_PAGER_INIT=$BATS_TEST_TMPDIR/init.lua session init-broken-syntax "$DOCUMENT" --paging=always
}

@test "with the example pager_init the pager's keys still work" {
  NVCAT_PAGER_INIT=$ROOT/examples/pager-init.lua session keys "$DOCUMENT" --paging=always
}

@test "pager_init does not run for printed output or for less" {
  printf 'io.stderr:write("INIT_RAN"); return { apply = function() error("INIT_RAN") end }\n' > "$BATS_TEST_TMPDIR/init.lua"
  NVCAT_PAGER_INIT=$BATS_TEST_TMPDIR/init.lua run --separate-stderr "$NVCAT" --paging=never --columns 80 "$DOCUMENT"
  [ "$status" -eq 0 ]
  [[ $stderr != *INIT_RAN* ]]
  [[ $output != *INIT_RAN* ]]
}

# Three documents of different filetypes, the first taller than the screen.
several_init() {
  state_init
  cd "$BATS_TEST_TMPDIR"
  printf 'SECOND_FILE = 1\n' > second.toml
  printf '# THIRD_FILE\n' > third.md
}

@test "several files: L and H show the next and previous, round the ends, with a count; each keeps its place" {
  several_init
  NVCAT_NERD_FONT=0 PAGER_FIRST='file 1/3' PAGER_ABSENT='# THIRD_FILE' PAGER_STEPS='[["G", "PAGER_BOTTOM"], ["L", "SECOND_FILE"],
    ["K", "lines=1 "], ["L", "THIRD_FILE"], ["L", "PAGER_BOTTOM"], ["K", "lines=67"], ["H", "file 3/3"], ["2H", "file 1/3"],
    ["2L", "file 3/3"], ["\u001bw", null], ["H", "file 2/3"], ["K", "wrap=false"], ["q", null]]' \
    session steps third.md "$DOCUMENT" second.toml  # The session puts its FILE last.
}

@test "several files: pager_init's keys work in each, and its own L wins" {
  several_init
  sed 's/"K"/"L"/; s/STATE/OWN_L/; s/^return.*//; s/^end }$//' state.lua > own.lua
  sed -i "s|^end }\$|dofile('$PWD/own.lua') end }|" state.lua
  NVCAT_NERD_FONT=0 PAGER_FIRST='file 1/3' PAGER_STEPS='[["L", "OWN_L"], ["H", "file 3/3"], ["K", "STATE"], ["L", "OWN_L"], ["q", null]]' \
    session steps second.toml "$DOCUMENT" third.md
}

@test "several files: Ctrl-e edits the one shown and comes back to it; Ctrl-o then prints them all" {
  several_init
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "$EDITOR_ARGS"\n' > editor
  chmod +x editor
  export EDITOR_ARGS=$BATS_TEST_TMPDIR/args NVCAT_EDITOR=$BATS_TEST_TMPDIR/editor
  NVCAT_NERD_FONT=0 PAGER_FIRST='file 1/3' PAGER_AFTER=SECOND_FILE PAGER_STEPS='[["L", "file 2/3"], ["\u0005", "file 2/3"],
    ["\u000f", null]]' session steps third.md "$DOCUMENT" second.toml
  [ "$(cat args)" = '+1 -- second.toml' ]
}

@test "several files: one that cannot be read is named and skipped, and the exit status is 1; q ends it" {
  several_init
  NVCAT_NERD_FONT=0 PAGER_FIRST='file 1/2' PAGER_STATUS=1 PAGER_STEPS='[["L", "file 2/2"], ["q", null]]' \
    session steps second.toml "$DOCUMENT" missing.md
}

@test "several files: Alt-f follows the one shown, and again when it is back" {
  several_init
  NVCAT_NERD_FONT=0 PAGER_FIRST='file 1/2' PAGER_STEPS='[["\u001bf", "tail"], ["L", "file 2/2"], ["H", "tail"], ["q", null]]' \
    session steps second.toml "$DOCUMENT"
}

@test "the cursor stays in the middle, so Ctrl-b pages back after H and Ctrl-f" {
  NVCAT_PAGER_INIT= PAGER_STEPS='[["\u0006", null], ["\u0006", null], ["H", null], ["\u0002", null], ["\u0002", "PAGER_TOP"], ["q", null]]' \
    session steps "$DOCUMENT" --paging=always
}

@test "; opens the command line, in each of several files" {
  several_init
  NVCAT_NERD_FONT=0 PAGER_FIRST='file 1/2' PAGER_STEPS='[[";", "raw::"], ["67\r", "PAGER_BOTTOM"], ["L", "file 2/2"], [";qa!\r", null]]' \
    session steps second.toml "$DOCUMENT"
}

@test ":w quits and prints the file shown, alone of several, as --cat does" {
  PAGER_STEPS='[[":w\r", null]]' PAGER_AFTER=PAGER_MIDDLE session steps "$DOCUMENT" --paging=always
  PAGER_STEPS='[[":w\r", null]]' PAGER_AFTER=PAGER_MIDDLE STDIN_FILE=$DOCUMENT session steps - --paging=always
  several_init
  export NVCAT_NERD_FONT=0 PAGER_FIRST='file 1/3'
  PAGER_DUMP=$PWD/dump PAGER_AFTER=SECOND_FILE PAGER_STEPS='[["L", "file 2/3"], [";w\r", null]]' \
    session steps third.md "$DOCUMENT" second.toml
  # After the pager's screen closes: that file's text, with no other's and no heading.
  run python3 -c 'import sys; print(open(sys.argv[1], "rb").read().rpartition(b"\x1b[?1049l")[2].decode(errors="replace"))' dump
  [[ $output == *SECOND_FILE* && $output != *THIRD_FILE* && $output != *PAGER_* && $output != *──* ]] || { echo "$output"; return 1; }
  # A w in a search, or starting another command, is a w.
  PAGER_STEPS='[["/w\r", null], [":wincmd =\r", null], ["K", "lines=67"], ["q", null]]' session steps third.md "$DOCUMENT" second.toml
}
