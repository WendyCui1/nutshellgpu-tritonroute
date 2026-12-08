#!/usr/bin/env bash
# Only compare bound strength; these captures include per-search edge costs.
set -euo pipefail
cd "$(dirname "$0")/.."
graphs=$(realpath "${1:?directory with captures}")
checker=$(realpath "${2:?independent fine Dijkstra checker}")
out=$(realpath -m "${3:?new output directory}")
test -x "$checker"
test "$(cat "$graphs/run.exit")" = 0
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
python3 tests/test_drt_projected_field.py > "$out/self-test.log" 2>&1
for sample in initial repair; do
  echo "$sample" > "$out/state"
  python3 scripts/probe_drt_projected_field.py "$graphs/$sample.graph" "$out/$sample.bounds" > "$out/$sample.log"
  "$checker" "$graphs/$sample.graph" --verify-bound "$out/$sample.bounds" > "$out/$sample.check"
done
echo passed > "$out/state"
