#!/usr/bin/env bash
# Exercise the actual shell function with controlled Make output and no build inputs.
set -euo pipefail
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
sed -n '/^checked_make() {$/,/^}$/p' "$ROOT/tools/dev/tg" > "$work/function.sh"
# shellcheck source=/dev/null
source "$work/function.sh"
make_py() { printf '%s\n' "$1" >&2; return "$2"; }
checked_make 'build completed' 0
if checked_make 'foo.mm:2:7: warning: unsafe' 0; then exit 1; fi
if checked_make 'no diagnostics' 43; then exit 1; else [ "$?" = 43 ]; fi

# Use a disposable directory. Exercise the two cleanup helpers only on fake names.
DSYM_ARCHIVE="$work/archives"
export DSYM_KEEP=2
say() { :; }
sed -n '/^prune_dsym_archive() {$/,/^}$/p' "$ROOT/tools/dev/tg" > "$work/function.sh"
# shellcheck source=/dev/null
source "$work/function.sh"
for name in 1 2 3 4 '1.2.3junk' $'hello\n3'; do
  mkdir -p "$DSYM_ARCHIVE/$name"
  touch "$DSYM_ARCHIVE/$name/uuids.txt"
done
prune_dsym_archive 3
[ ! -d "$DSYM_ARCHIVE/1" ] && [ ! -d "$DSYM_ARCHIVE/2" ] || exit 1
[ -d "$DSYM_ARCHIVE/3" ] && [ -d "$DSYM_ARCHIVE/4" ] || exit 1
[ -d "$DSYM_ARCHIVE/1.2.3junk" ] && [ -d "$DSYM_ARCHIVE/"$'hello\n3' ] || exit 1
script="$ROOT/tools/dev/tg"
ROOT="$work"
mkdir -p "$ROOT/build-output/profile"
export keep=1
for name in '20261201-122230' '20261202-170035' $'weird\n20261202-170035'; do
  touch "$ROOT/build-output/profile/$name.gz" "$ROOT/build-output/profile/$name.txt"
done
sed -n '/^  # Sort generated timestamps only/,/^  done | LC_ALL=C sort/p' "$script" > "$work/function.sh"
# shellcheck source=/dev/null
source "$work/function.sh"
[ ! -f "$ROOT/build-output/profile/20261201-122230.gz" ]
[ ! -f "$ROOT/build-output/profile/20261201-122230.txt" ]
[ -f "$ROOT/build-output/profile/20261202-170035.gz" ]
[ -f "$ROOT/build-output/profile/"$'weird\n20261202-170035.gz' ]
