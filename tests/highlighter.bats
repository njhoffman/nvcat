#!/usr/bin/env bats
# The row index profile.lua adds to Neovim's Tree-sitter highlighter (NVCAT_HIGHLIGHT_INDEX): it applies on
# Neovim 0.12 and later until neovim#42735 (where NVCAT_HIGHLIGHT_INDEX=1 still forces it), reports why when it
# cannot, and never changes the output.

bats_require_minimum_version 1.5.0

setup() {
  ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  NVCAT=$ROOT/nvcat
  NVIM=${NVCAT_NVIM:-$(command -v nvim)}
  FIXTURES=$BATS_TEST_DIRNAME/fixtures
}

# run a headless Neovim that is killed when it hangs, so that it fails its test and is not left spinning. SIGKILL,
# since a busy Lua loop ignores SIGTERM.
headless() {
  run timeout -s KILL "${NVCAT_TEST_LIMIT:-60}" "$NVIM" --headless "$@"
  # 137 from GNU's timeout, 124 from the Rust coreutils'.
  [[ $status != 137 && $status != 124 ]] || { echo "Neovim was killed after ${NVCAT_TEST_LIMIT:-60} s: $*"; return 1; }
}

# Run Lua in a clean headless Neovim with profile.lua loaded; LUA's io.write output is the result.
profile_lua() {
  local script=$BATS_TEST_TMPDIR/probe.lua
  printf '%s\n' "$1" "dofile('$ROOT/profile.lua')" "$2" >"$script"
  headless --clean -l "$script"
}

# 0 when this Neovim is 0.12 or later, the first release with the highlighter's on_range path.
on_range_neovim() {
  "$NVIM" --version | head -1 | awk '{ split(substr($2, 2), v, "."); exit !(v[1] > 0 || v[2] >= 12) }'
}

# The same render with the index on and off.
same_output() {
  local indexed plain
  indexed=$(NVCAT_HIGHLIGHT_INDEX=1 "$NVCAT" --paging=never --columns 100 "$@") || return 1
  plain=$(NVCAT_HIGHLIGHT_INDEX=0 "$NVCAT" --paging=never --columns 100 "$@") || return 1
  [ -n "$indexed" ] || { echo "empty output: $*"; return 1; }
  [ "$indexed" = "$plain" ] || { echo "output differs with the index: $*"; return 1; }
}

# A Markdown table of n rows whose cells inject markdown_inline trees, as in docs/upstream.
table() {
  local n=$1 i
  printf '# Table\n\nSome `inline` text before it.\n\n| a | b | c | d |\n|---|---|---|---|\n'
  for ((i = 1; i <= n; i++)); do
    printf '| `f%d` | `.e%d`, *x* | `p` | **y** |\n' "$i" "$i"
  done
  printf '\n```lua\nlocal x = 1\n```\n\nAfter the `table`.\n'
}

@test "the highlighter internals the index relies on are present (fails when Neovim changes them)" {
  on_range_neovim || skip "Neovim before 0.12 has no on_range highlighter path"
  NVCAT_HIGHLIGHT_INDEX=1 profile_lua '' 'io.write(nvcat.index_highlighter())'
  [ "$status" -eq 0 ]
  [ "$output" = on ] || { echo "Neovim's highlighter changed: $output; update index_highlighter in profile.lua"; return 1; }
}

@test "before Neovim 0.12 the index reports itself unavailable" {
  on_range_neovim && skip "Neovim 0.12 or later"
  profile_lua '' 'io.write(nvcat.index_highlighter())'
  [ "$status" -eq 0 ]
  [ "$output" = "unavailable: TSHighlighter._on_range is missing" ]
}

@test "a highlighter without on_range_impl is left alone" {
  NVCAT_HIGHLIGHT_INDEX=1 profile_lua "package.loaded['vim.treesitter.highlighter'] = {
      _on_range = function() end, prepare_highlight_states = function() end,
      for_each_highlight_state = function() end }" \
    'io.write(nvcat.index_highlighter())'
  [ "$status" -eq 0 ]
  [ "$output" = "unavailable: TSHighlighter._on_range does not call on_range_impl" ]
}

@test "a highlighter that stores root ranges (neovim#42735) does not need the index" {
  stub="package.loaded['vim.treesitter.highlighter'] = {
      _on_range = function() end, for_each_highlight_state = function() end,
      prepare_highlight_states = function(self) self._highlight_states = { { root_range = {} } } end }"
  profile_lua "$stub" 'io.write(nvcat.index_highlighter())'
  [ "$status" -eq 0 ]
  [ "$output" = "not needed: Neovim's highlighter has the neovim#42735 fix" ]
  NVCAT_HIGHLIGHT_INDEX=0 profile_lua "$stub" 'io.write(nvcat.index_highlighter())'
  [ "$output" = off ]
  # =1 goes on to the remaining checks; this stub has no on_range_impl to patch.
  NVCAT_HIGHLIGHT_INDEX=1 profile_lua "$stub" 'io.write(nvcat.index_highlighter())'
  [ "$output" = "unavailable: TSHighlighter._on_range does not call on_range_impl" ]
}

@test "Neovim's own highlighter is detected as fixed or not by its root_range field" {
  on_range_neovim || skip "Neovim before 0.12 has no on_range highlighter path"
  profile_lua '' "local fixed = string.dump(require('vim.treesitter.highlighter').prepare_highlight_states)
      :find('root_range', 1, true) ~= nil
    io.write(tostring(fixed), ' ', nvcat.index_highlighter())"
  [ "$status" -eq 0 ]
  [[ $output == "false on" || $output == "true not needed: Neovim's highlighter has the neovim#42735 fix" ]]
}

@test "an on_range_impl that no longer walks the highlight states is left alone" {
  NVCAT_HIGHLIGHT_INDEX=1 profile_lua "local function on_range_impl(self) return self.other end
    package.loaded['vim.treesitter.highlighter'] = {
      _on_range = function(...) return on_range_impl(...) end,
      prepare_highlight_states = function(self) self._highlight_states = { tstree = 1 } end,
      for_each_highlight_state = function(self) return self._highlight_states end }" \
    'io.write(nvcat.index_highlighter())'
  [ "$status" -eq 0 ]
  [ "$output" = "unavailable: the highlighter no longer uses for_each_highlight_state" ]
}

@test "--timings-json reports the index, and NVCAT_HIGHLIGHT_INDEX=0 turns it off" {
  run --separate-stderr "$NVCAT" --paging=never --columns 80 --all --timings-json "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 0 ]
  reported=$(python3 -c 'import json, sys; print(json.loads(sys.stdin.read())["highlight_index"])' <<<"$stderr")
  if on_range_neovim; then
    [[ $reported == on || $reported == "not needed: Neovim's highlighter has the neovim#42735 fix" ]]
  else
    [ "$reported" = "unavailable: TSHighlighter._on_range is missing" ]
  fi
  NVCAT_HIGHLIGHT_INDEX=0 run --separate-stderr "$NVCAT" --paging=never --columns 80 --all --timings-json \
    "$FIXTURES/markdown/sample.md"
  [ "$status" -eq 0 ]
  [ "$(python3 -c 'import json, sys; print(json.loads(sys.stdin.read())["highlight_index"])' <<<"$stderr")" = off ]
}

@test "the conceal index is on where Neovim asks the highlighter for line heights (fails when Neovim changes it)" {
  profile_lua '' "local asks = type(require('vim.treesitter.highlighter')._on_conceal) == 'function'
    io.write(tostring(asks), ' ', nvcat.index_conceal())"
  [ "$status" -eq 0 ]
  [[ $output == "true on" || $output == "false not needed:"* ]] ||
    { echo "Neovim's highlighter changed: $output; update index_conceal in profile.lua"; return 1; }
  NVCAT_HIGHLIGHT_INDEX=0 profile_lua '' 'io.write(nvcat.index_conceal())'
  [ "$output" = off ]
}

@test "a highlighter without the parts the conceal index needs is left alone" {
  profile_lua "package.loaded['vim.treesitter.highlighter'] = {
      _on_conceal = function(self) self:prepare_highlight_states() end, on_changedtree = function() end,
      prepare_highlight_states = function(self) self._highlight_states = self.tree:for_each_tree() end }" \
    'io.write(nvcat.index_conceal())'
  [ "$status" -eq 0 ]
  [ "$output" = "unavailable: the highlighter no longer uses root_range" ]
}

@test "the conceal index gives every row the trees Neovim gives it, also after an edit" {
  table 120 >"$BATS_TEST_TMPDIR/table.md"
  cat "$ROOT/benchmarks/small.md" >>"$BATS_TEST_TMPDIR/table.md"
  profile_lua '' "local H = require('vim.treesitter.highlighter')
    if type(H._on_conceal) ~= 'function' then io.write('same 0') return end
    local stock = H.prepare_highlight_states
    assert(nvcat.index_conceal() == 'on')
    vim.cmd.edit('$BATS_TEST_TMPDIR/table.md')
    vim.treesitter.start(0, 'markdown')
    local self = H.active[vim.api.nvim_get_current_buf()]
    local rows, differing = 0, 0
    local function describe(prepare, row)
      prepare(self, row, row)
      local out = {}
      for _, state in ipairs(self._highlight_states) do
        state.next_row = state.next_row + 1 -- As drawing does: it must not show in the next answer.
        table.insert(out, { state.tstree:root():id(), state.root_range, state.next_row, state.highlighter_query._lang })
      end
      return vim.inspect(out)
    end
    local function check()
      vim.treesitter.get_parser(0):parse(true)
      for _ = 1, 2 do
        for row = 0, vim.api.nvim_buf_line_count(0) - 1 do
          rows = rows + 1
          local got, want = describe(H.prepare_highlight_states, row), describe(stock, row)
          if got ~= want then differing = differing + 1 end
        end
      end
    end
    check()
    vim.api.nvim_buf_set_lines(0, 2, 3, false, { 'New *text*', '', '> a \`quote\`', '' })
    check()
    vim.api.nvim_buf_set_lines(0, 10, 60, false, {})
    check()
    io.write(differing == 0 and rows > 500 and 'same' or ('differs in ' .. differing .. ' of ' .. rows))"
  [ "$status" -eq 0 ]
  [[ $output == same* ]] || { echo "$output"; return 1; }
}

@test "the index leaves complete Markdown renders unchanged" {
  for file in "$FIXTURES/markdown/sample.md" "$ROOT/benchmarks/medium.md" "$ROOT/benchmarks/code.md"; do
    same_output --all "$file"
  done
  table 300 >"$BATS_TEST_TMPDIR/table.md"
  same_output --all --budget 0 "$BATS_TEST_TMPDIR/table.md"
}

@test "the index leaves table viewports unchanged, including the first and last rows" {
  file=$BATS_TEST_TMPDIR/table.md
  table 600 >"$file"
  for start in 1 5 300 590; do
    same_output --lines 30 --start-line "$start" "$file"
  done
}

@test "the index leaves a narrow, wrapping render unchanged" {
  file=$BATS_TEST_TMPDIR/table.md
  table 40 >"$file"
  indexed=$(NVCAT_HIGHLIGHT_INDEX=1 "$NVCAT" --paging=never --columns 24 --all "$file")
  plain=$(NVCAT_HIGHLIGHT_INDEX=0 "$NVCAT" --paging=never --columns 24 --all "$file")
  [ "$indexed" = "$plain" ]
}

@test "the index leaves Tree-sitter code renders unchanged" {
  for file in "$ROOT/gen-dispatch" "$ROOT/filetypes.py" "$FIXTURES/astro/"*; do
    same_output --all "$file"
  done
}

# What a render of $1 makes Neovim do, counted rather than timed, so that load cannot change it: the document's trees, the
# visits to them, and the languages loaded. $2: True for complete output.
work() {
  python3 - "$ROOT" "$NVIM" "$1" "$2" <<'PY'
import sys, tempfile
sys.path.insert(0, sys.argv[1])
import nvcat_cli
with tempfile.TemporaryDirectory(dir="/tmp") as temporary:
  renderer = nvcat_cli.Renderer(sys.argv[2], nvcat_cli.find_paths(), temporary, 100, 40, 60)
  try:
    renderer.request("nvim_exec_lua", """
      nvcat_visits, nvcat_languages = 0, {}
      local tree, query = require("vim.treesitter.languagetree"), vim.treesitter.query
      local each, get = tree.for_each_tree, query.get
      tree.for_each_tree = function(self, fn)
        return each(self, function(...)
          nvcat_visits = nvcat_visits + 1
          return fn(...)
        end)
      end
      query.get = function(lang, name)
        nvcat_languages[lang] = true
        return get(lang, name)
      end""", [])
    renderer.render(sys.argv[3], 100, 40, 1, sys.argv[4] == "True", {"filetype": "markdown", "lang": "markdown"})
    print(*renderer.request("nvim_exec_lua", """
      local visits, trees = nvcat_visits, 0
      vim.treesitter.get_parser(0):for_each_tree(function() trees = trees + 1 end)
      local languages = vim.tbl_keys(nvcat_languages)
      table.sort(languages)
      return { trees, visits, table.concat(languages, ",") }""", []))
  finally:
    renderer.close()
PY
}

@test "a render visits the document's trees a few times, not once for each line (fails when Neovim gets slower)" {
  table 600 >"$BATS_TEST_TMPDIR/table.md"
  for complete in False True; do
    # 8 to 17 visits per tree on 0.11 to 0.14; without the index, 0.14 takes 88 and 620.
    read -r trees visits _ <<<"$(work "$BATS_TEST_TMPDIR/table.md" "$complete")"
    ((trees > 100 && visits > 0 && visits < trees * 30)) || { echo "complete $complete: $visits visits, $trees trees"; return 1; }
  done
}

@test "a viewport loads only the languages on its screen" {
  { printf '```lua\nx = 1\n```\n\n'; printf 'text\n\n%.0s' {1..200}; printf '```c\nint x;\n```\n'; } >"$BATS_TEST_TMPDIR/fences.md"
  read -r _ _ languages <<<"$(work "$BATS_TEST_TMPDIR/fences.md" False)"
  [[ ,$languages, == *,lua,* && ,$languages, != *,c,* ]] || { echo "$languages"; return 1; }
  read -r _ _ languages <<<"$(work "$BATS_TEST_TMPDIR/fences.md" True)"
  [[ ,$languages, == *,c,* ]] || { echo "$languages"; return 1; }
}

@test "query patterns that cannot match in the document are the ones left out" {
  cat >"$BATS_TEST_TMPDIR/check.lua" <<'LUA'
local function check(text, source, expected)
  local got = nvcat.matchable_patterns(source, text)
  got = got and vim.trim(got:gsub("%s+", " "))
  assert(got == expected, ("%s\n  gave %s\n  not %s"):format(source, tostring(got), tostring(expected)))
end
local ok, message = pcall(function()
  -- A word that is missing, with the rest kept as it is; one that is there, also as one of several.
  check("a b", '((x) @c (#eq? @c "gql"))\n(y) @d', "(y) @d")
  check("a gql b", '((x) @c (#eq? @c "gql"))', nil)
  check("html", '((x) @c (#any-of? @c "css" "html"))', nil)
  check("a", '((x) @c (#any-of? @c "css" "html"))', "")
  -- Comments, strings and escapes with parentheses in them.
  check("a", '; (#eq? @c "no"\n("(" @p) ("\\"" @q) ("\\\\" @r) ((x) @c (#eq? @c "gql")) ; )', '("(" @p) ("\\"" @q) ("\\\\" @r)')
  -- A match without the capture satisfies the predicate.
  check("a", '((x)? @c (y) @d (#eq? @c "gql"))', nil)
  check("a", '((x)* @c (y) @d (#eq? @c "gql"))', nil)
  check("a", '((x (z) @c)? (y) @d (#eq? @c "gql"))', nil)
  check("a", '([(x) @c (y) @d] (#eq? @c "gql"))', nil)
  check("a", '([(x) @c (y (z) @c)] (#eq? @c "gql"))', "")
  check("a", '([f: (x) @c "y" @c]+ (#eq? @c "gql"))', "")
  check("a", '((x f: (_) @c !g . (y)) (#eq? @c "gql"))', "")
  -- What is not a word to look for, or is not looked for in the text.
  check("a", '((x) @c (#eq? @c "a\\nb"))', nil)
  check("a", '((x) @c (y) @d (#eq? @c @d))', nil)
  check("a", '((x) @c (#not-eq? @c "gql"))', nil)
  check("a", '((x) @c (#lua-match? @c "gql"))', nil)
  check("a", '((x) @c (#gsub! @c "a" "gql") (#eq? @c "gql"))', nil)
  -- Unfinished, or a syntax it does not know.
  for _, source in ipairs({ '((x) @c (#eq? @c "gql")', '(x) "open', "(x) $" }) do
    assert(not pcall(nvcat.matchable_patterns, source, "a"), source)
  end
  -- Every installed query reads, and each is whole for a text that has all of its words.
  for _, file in ipairs(vim.api.nvim_get_runtime_file("queries/*/injections.scm", true)) do
    local source = table.concat(vim.fn.readfile(file), "\n")
    local read, rest = pcall(nvcat.matchable_patterns, source, source)
    assert(read and rest == nil, file .. ": " .. tostring(rest))
  end
end)
io.stdout:write(ok and "ok" or message)
LUA
  headless --noplugin -n -i NONE -u "$ROOT/profile.lua" \
    --cmd "set rtp^=${XDG_DATA_HOME:-$HOME/.local/share}/nvim/site" -c "luafile $BATS_TEST_TMPDIR/check.lua" -c qall
  [ "$output" = ok ] || { echo "$output"; return 1; }
}

@test "a headless Neovim that hangs in Lua is killed, and fails its test" {
  local before=$SECONDS
  NVCAT_TEST_LIMIT=2
  if profile_lua "" "io.write(vim.fn.getpid()) io.flush() while true do end"; then return 1; fi
  (( SECONDS - before < 30 ))
  [[ $output =~ ^[0-9]+ ]]
  ! kill -0 "${BASH_REMATCH[0]}" 2>/dev/null
}

@test "a document's words decide its injections, in a Neovim that renders no other" {
  printf 'local x = 1\n' >"$BATS_TEST_TMPDIR/plain.lua"

  for setup in "plain true" "plain nil"; do
    read -r name one <<<"$setup"
    profile_lua "" "vim.cmd.edit('$BATS_TEST_TMPDIR/$name.lua')
      local whole = vim.treesitter.query.get('lua', 'injections')
      nvcat.document = $one
      io.write('$name $one ', tostring(vim.treesitter.query.get('lua', 'injections') == whole))"
    echo "$output"
    [ "$name$one" = plaintrue ] && expected=false || expected=true
    [ "$output" = "$name $one $expected" ] || return 1
  done
}
