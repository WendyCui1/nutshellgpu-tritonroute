#!/usr/bin/env bash
# Match one saved worker and one executable across the maze variants.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
binary="$(realpath "${1:?DRT experiment binary}")"
snapshot="$(realpath "${2:?saved worker directory}")"
out="$(realpath -m "${3:?new evidence directory}")"
test -x "$binary"
test -f "$snapshot/snapshot.json"
mkdir "$out"
trap 'rc=$?; printf "%s\n" "$rc" > "$out/run.exit"' EXIT
exec 9>"$root/results/course-rerun.lock"
flock -x 9
export ENABLE_GPU=0 OMP_DYNAMIC=FALSE
export HW2_WORKER_DUMP="$snapshot/dump"
HW2_WORKER_NAME="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["worker"])' "$snapshot/snapshot.json")"
export HW2_WORKER_NAME
sha256sum "$binary" "$snapshot/dump/design.odb" \
    "$snapshot/dump/$HW2_WORKER_NAME/worker.bin" > "$out/input.sha256"

run_case() {
    local name="$1" prune="$2" weight="$3" trace="$4"
    printf '%s\n' "$name" > "$out/state.txt"
    export HW2_DRT_EARLY_TAIL_REJECTION="$prune" HW2_DRT_HEURISTIC_NUMERATOR="$weight"
    export HW2_DRT_TRACE_PATHS="$trace" HW2_WORKER_DRC="$out/$name.drc.rpt"
    python3 scripts/time_command.py "$out/$name.kv" "$out/$name.log" -- \
        "$binary" -exit -no_init "$snapshot/replay.tcl"
    grep -F 'End number of markers ' "$out/$name.log" > "$out/$name.markers"
}

run_case reference_trace 0 2 1
run_case early_trace 1 2 1
for name in reference_trace early_trace; do
    grep '^HW2_MAZE_TRACE ' "$out/$name.log" > "$out/$name.paths"
    test -s "$out/$name.paths"
done
cmp "$out/reference_trace.paths" "$out/early_trace.paths"
cmp "$out/reference_trace.markers" "$out/early_trace.markers"
if [[ -f "$out/reference_trace.drc.rpt" || -f "$out/early_trace.drc.rpt" ]]; then
    cmp "$out/reference_trace.drc.rpt" "$out/early_trace.drc.rpt"
fi

run_case reference_a 0 2 0
run_case early_a 1 2 0
run_case weighted_1_5 0 3 0
run_case weighted_2 0 4 0
run_case weighted_3 0 6 0
run_case early_b 1 2 0
run_case reference_b 0 2 0
printf 'finished\n' > "$out/state.txt"
