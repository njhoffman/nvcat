#!/usr/bin/env bats
# --version agrees with VERSION, and a tagged checkout agrees with its tag.

bats_require_minimum_version 1.5.0

setup() {
  ROOT=$(cd "$BATS_TEST_DIRNAME/.." && pwd)
  NVCAT=$ROOT/nvcat
  VERSION=$(<"$ROOT/VERSION")
}

@test "VERSION holds one semantic version" {
  [[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

@test "--version prints the VERSION file without needing a file argument" {
  run --separate-stderr "$NVCAT" --version
  [ "$status" -eq 0 ]
  [ "$output" = "nvcat $VERSION" ]
}

@test "-v is --version" {
  run --separate-stderr "$NVCAT" -v
  [ "$status" -eq 0 ]
  [ "$output" = "nvcat $VERSION" ]
}

@test "--check reports the same version" {
  run "$NVCAT" --check
  [[ $output == *"nvcat        $VERSION"* ]]
}

@test "a tagged HEAD carries the tag of VERSION" {
  tags=$(git -C "$ROOT" tag --points-at HEAD 'v*' 2>/dev/null) || skip "not a git checkout"
  [ -n "$tags" ] || skip "HEAD is not tagged"
  # Uncommitted changes may be the next release in progress; the tag check applies to the tagged state.
  git -C "$ROOT" diff --quiet HEAD -- VERSION || skip "VERSION changed since the tag"
  grep -qx "v$VERSION" <<<"$tags"
}

@test "the newest CHANGELOG release is VERSION" {
  newest=$(grep -m1 -oE '^## \[[0-9]+\.[0-9]+\.[0-9]+\]' "$ROOT/CHANGELOG.md" | tr -d '#[] ')
  [ "$newest" = "$VERSION" ]
}

@test "starting does not import Python's help colors, which no option needs" {
  # _colorize is Python 3.14's; with it come dataclasses and inspect.
  # A run that ends once its options are parsed (--version and --help do format text).
  run --separate-stderr python3 -X importtime "$NVCAT" --lines 5 "$BATS_TEST_TMPDIR/missing"
  [ "$status" -eq 1 ]
  [[ $stderr == *'argparse'*'no such file'* ]]
  ! grep -E '\| +(_colorize|dataclasses|inspect)$' <<<"$stderr"
}

@test "nvcat starts with PYTHONSAFEPATH set, directly and through a symbolic link" {
  run env PYTHONSAFEPATH=1 "$ROOT/nvcat" --version
  [ "$status" -eq 0 ]
  [ "$output" = "nvcat $(cat "$ROOT/VERSION")" ]
  ln -s "$ROOT/nvcat" "$BATS_TEST_TMPDIR/linked"
  run env PYTHONSAFEPATH=1 "$BATS_TEST_TMPDIR/linked" --version
  [ "$status" -eq 0 ]
  [ "$output" = "nvcat $(cat "$ROOT/VERSION")" ]
  # Past --version: the modules nvcat_cli imports load, and a render runs.
  printf '# Safe\n' > "$BATS_TEST_TMPDIR/safe.md"
  run --separate-stderr env PYTHONSAFEPATH=1 "$ROOT/nvcat" --paging=never --columns 40 "$BATS_TEST_TMPDIR/safe.md"
  [ "$status" -eq 0 ] || { echo "$stderr"; return 1; }
  [[ $output == *Safe* ]]
}

@test "the nvcat command is a thin entry point whose code Python caches as bytecode" {
  # Two branches before it: help (nvcat_help) and the fzf preview worker (nvcat_client).
  [ "$(grep -cv '^\s*$' "$ROOT/nvcat")" -le 17 ]
  grep -q '^from nvcat_cli import command' "$ROOT/nvcat"
  # A run through the entry point leaves nvcat_cli's bytecode in __pycache__ (unless writing it is off).
  [ -n "${PYTHONDONTWRITEBYTECODE-}" ] && skip "PYTHONDONTWRITEBYTECODE is set"
  # In a copy: another run of the suite on this checkout deletes and writes the same file.
  cp "$ROOT"/{nvcat,VERSION,*.py,*.json} "$BATS_TEST_TMPDIR"
  "$BATS_TEST_TMPDIR/nvcat" --version >/dev/null
  compgen -G "$BATS_TEST_TMPDIR/__pycache__/nvcat_cli.*.pyc" >/dev/null
}
