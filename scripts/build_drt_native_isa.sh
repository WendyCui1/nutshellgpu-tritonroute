#!/usr/bin/env bash
# Build one OpenROAD binary with H20-native ISA enabled only for the maze TU.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
: "${HW2_OPENROAD_SOURCE:?set the isolated OpenROAD source directory}"
out="$(realpath -m "${1:?new build output directory}")"
mkdir -p "$out"
exec 9>"$root/results/course-rerun.lock"
flock -x 9
file_filter='.*src/drt/src/dr/FlexGridGraph_maze\.cpp'
sha256sum "$HW2_OPENROAD_SOURCE/src/drt/src/dr/FlexGridGraph_maze.cpp" > "$out/source.before"
printf '%s\n' 'single change: -march=native on FlexGridGraph_maze.cpp' > "$out/README.txt"
grep -m1 '^flags' /proc/cpuinfo > "$out/cpu-flags.txt"
if bash "$root/scripts/build_openroad.sh" \
    "--per_file_copt=$file_filter@-march=native" \
    > "$out/build.log" 2>&1; then
  cp -L "$HW2_OPENROAD_SOURCE/bazel-bin/openroad" "$out/openroad-native-maze"
  sha256sum "$HW2_OPENROAD_SOURCE/src/drt/src/dr/FlexGridGraph_maze.cpp" > "$out/source.after"
  cmp "$out/source.before" "$out/source.after"
  printf '0\n' > "$out/build.exit"
else
  status=$?
  printf '%s\n' "$status" > "$out/build.exit"
  exit "$status"
fi
