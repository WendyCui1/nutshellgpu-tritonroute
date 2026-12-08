#!/usr/bin/env bash
set -euo pipefail
d="$1"
queue="$2"
trap 'status=$?; printf "%s\n" "$status" > "$d/run.exit"' EXIT
printf 'waiting_for_h20\n' > "$d/state.txt"
exec 9>results/course-rerun.lock
flock -x 9
printf 'building\n' > "$d/state.txt"
g++ --version > "$d/compiler.txt"
g++ -std=c++20 -O3 -pthread -Wall -Wextra tools/drt_cost_page_replay.cpp -o "$d/replay" > "$d/build.log" 2>&1
g++ -std=c++20 -O2 -I tools tests/test_drt_cost_page.cpp -o "$d/check" >> "$d/build.log" 2>&1
"$d/check" > "$d/unit.log" 2>&1
/usr/local/cuda/bin/nvcc -std=c++17 -O3 -arch=sm_90 -Xcompiler=-pthread tools/drt_frontier_replay.cu -o "$d/cuda-compat" > "$d/cuda-compat.log" 2>&1
sha256sum "$queue/initial.queue" "$queue/repair.queue" "$d/replay" > "$d/input.sha256"
printf 'replaying\n' > "$d/state.txt"
"$d/replay" "$queue/initial.queue" "$queue/repair.queue" > "$d/replay.log" 2>&1
grep -Eq '^queries=1649 events=24356205 ' "$d/replay.log"
test "$(grep -c ' runs=5 median_ms=' "$d/replay.log")" = 5
printf 'finished\n' > "$d/state.txt"
