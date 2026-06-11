#!/usr/bin/env bash
#
# Portable unit test for modules/osu-launch.sh — runs anywhere bash does
# (no Nix, no osu! needed). Verifies the import/dedup/passthrough logic.
#
#   ./tests/launcher-test.sh
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
launcher="$here/../modules/osu-launch.sh"

workdir=$(mktemp -d)
trap 'rm -rf "$workdir"' EXIT

# A stub "osu!" that records the args it was launched with, one per line.
stub="$workdir/osu-stub"
arglog="$workdir/args.log"
cat > "$stub" <<EOF
#!$(command -v bash)
: > "$arglog"
for a in "\$@"; do printf '%s\n' "\$a" >> "$arglog"; done
EOF
chmod +x "$stub"

# Three "store paths" to import.
list="$workdir/import-list"
printf '%s\n' /nix/store/aaa-one.osz /nix/store/bbb-two.osz /nix/store/ccc-skin.osk > "$list"

run() {
  HOME="$workdir/home" XDG_DATA_HOME="" \
    OSU_IMPORT_LIST="$list" OSU_REAL_BIN="$stub" \
    bash "$launcher" "$@"
}

pass=0 fail=0
check() { # description expected-count [grep-pattern]
  local desc=$1 want=$2 pat=${3:-}
  local got; got=$(wc -l < "$arglog" | tr -d ' ')
  if [ "$got" = "$want" ] && { [ -z "$pat" ] || grep -qxF -- "$pat" "$arglog"; }; then
    echo "  ok   - $desc"; pass=$((pass+1))
  else
    echo "  FAIL - $desc (got $got args, wanted $want)"; cat "$arglog" | sed 's/^/         /'; fail=$((fail+1))
  fi
}

echo "test: first launch imports all three files"
run
check "all 3 files passed to osu!" 3 /nix/store/aaa-one.osz

echo "test: second launch imports nothing (dedup via state file)"
run
check "0 files passed" 0

echo "test: a newly-added file is imported, old ones skipped"
printf '%s\n' /nix/store/ddd-four.osz >> "$list"
run
check "only the new file passed" 1 /nix/store/ddd-four.osz

echo "test: user args are forwarded (and combined with new imports)"
printf '%s\n' /nix/store/eee-five.osz >> "$list"
run --no-update
# expect: ddd already imported, eee new -> [eee-five.osz, --no-update]
check "new import + user arg both forwarded" 2 --no-update

echo
echo "passed: $pass, failed: $fail"
[ "$fail" -eq 0 ]
