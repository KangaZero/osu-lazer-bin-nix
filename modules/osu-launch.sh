#!/usr/bin/env bash
#
# osu! launch wrapper: imports any Nix-managed beatmaps/skins not yet seen,
# then hands off to the real osu! binary.
#
# Inputs (exported by the Nix wrapper; overridable for tests):
#   OSU_IMPORT_LIST - file containing one store path per line to import
#   OSU_REAL_BIN    - path to the real osu! executable
set -euo pipefail

: "${OSU_IMPORT_LIST:?OSU_IMPORT_LIST is not set}"
: "${OSU_REAL_BIN:?OSU_REAL_BIN is not set}"

data_dir="${XDG_DATA_HOME:-$HOME/.local/share}/osu"
state="$data_dir/.nix-imported"
mkdir -p "$data_dir"
touch "$state"

# Collect Nix-managed files we have not already handed to osu!.
to_import=()
while IFS= read -r f; do
  [ -n "$f" ] || continue
  if ! grep -qxF -- "$f" "$state"; then
    to_import+=("$f")
    printf '%s\n' "$f" >> "$state"
  fi
done < "$OSU_IMPORT_LIST"

# Passing files as the leading args makes osu! import them, then it continues
# to the main menu as the primary instance. With no new files this is just a
# normal launch. The ${arr[@]+...} guard keeps `set -u` happy on an empty array.
exec "$OSU_REAL_BIN" ${to_import[@]+"${to_import[@]}"} "$@"
