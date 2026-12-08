#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(realpath -m "${1:?new output directory}")
src=$(realpath "${2:?captured worker event directory}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
c++ -std=c++17 -O2 -Wall -Wextra tools/drt_frontier_batch_bound.cpp -o "$out/bound"
"$out/bound" --self-test
for stage in initial repair; do
  echo "$stage" > "$out/state"
  "$out/bound" "$src/$stage.queue" > "$out/$stage.log"
done
echo passed > "$out/state"
