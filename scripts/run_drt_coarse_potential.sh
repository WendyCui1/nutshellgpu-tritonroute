#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source_run=$(realpath "${1:?validated graph experiment}")
out=$(realpath -m "${2:?new output directory}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
test "$(cat "$source_run/run.exit")" = 0
echo build > "$out/state"
"${HW2_NVCC:-/usr/local/cuda/bin/nvcc}" -O3 -std=c++17 -arch=sm_90 tools/drt_static_potential.cu -o "$out/potential" > "$out/build.log" 2>&1
for spec in 1:7 2:4 4:0; do
  tile=${spec%:*}
  "$out/potential" "$source_run/fixture.graph" "$tile" > "$out/fixture-$tile.log"
  grep -q "coarse_bound=${spec#*:} exact_static=7" "$out/fixture-$tile.log"
done
for stage in initial repair; do
  echo "$stage" > "$out/state"
  for order in '2 4 8 16' '16 8 4 2' '4 16 2 8'; do
    for tile in $order; do "$out/potential" "$source_run/$stage.graph" "$tile"; done
  done > "$out/$stage.log"
done
echo passed > "$out/state"
