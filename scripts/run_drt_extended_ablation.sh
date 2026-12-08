#!/usr/bin/env bash
# Reuse a captured worker and measure each exact change independently.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
binary="$(realpath "${1:?experiment OpenROAD binary}")"
snapshot="$(realpath "${2:?worker snapshot}")"
out="$(realpath -m "${3:?new evidence directory}")"
test -x "$binary"
test -f "$snapshot/snapshot.json"
mkdir "$out"
trap 'rc=$?; printf "%s\n" "$rc" > "$out/run.exit"' EXIT
exec 9>"$root/results/course-rerun.lock"
flock -x 9
export ENABLE_GPU=0 OMP_DYNAMIC=FALSE HW2_WORKER_DUMP="$snapshot/dump"
HW2_WORKER_NAME="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["worker"])' "$snapshot/snapshot.json")"
export HW2_WORKER_NAME
sha256sum "$binary" "$snapshot/dump/design.odb" \
    "$snapshot/dump/$HW2_WORKER_NAME/worker.bin" > "$out/input.sha256"

run_case() {
    local name="$1" trace="$2"
    shift 2
    printf '%s\n' "$name" > "$out/state.txt"
    python3 scripts/time_command.py "$out/$name.kv" "$out/$name.log" -- \
        env -u LD_PRELOAD -u MALLOC_CONF \
        HW2_DRT_EARLY_TAIL_REJECTION=0 HW2_DRT_GROUP_EDGE_LOADS=0 \
        HW2_DRT_FIXED_CORNER_INDEX=0 HW2_DRT_PREDECESSOR_STORAGE=0 \
        HW2_DRT_HEURISTIC_NUMERATOR=2 HW2_DRT_FRONTIER_SLACK=0 HW2_DRT_TRACE_PATHS="$trace" \
        HW2_DRT_PROFILE=1 HW2_WORKER_DRC="$out/$name.drc.rpt" "$@" \
        "$binary" -exit -no_init "$snapshot/replay.tcl"
    grep -F 'End number of markers ' "$out/$name.log" > "$out/$name.markers"
    grep '^HW2_DRT_WORKER ' "$out/$name.log" > "$out/$name.profile"
    if [[ "$trace" == 1 ]]; then
        grep '^HW2_MAZE_TRACE ' "$out/$name.log" > "$out/$name.paths"
    fi
}

compare_trace() {
    local name="$1"
    cmp "$out/reference_trace.paths" "$out/$name.paths"
    cmp "$out/reference_trace.markers" "$out/$name.markers"
    if [[ -f "$out/reference_trace.drc.rpt" || -f "$out/$name.drc.rpt" ]]; then
        cmp "$out/reference_trace.drc.rpt" "$out/$name.drc.rpt"
    fi
}

cases=(tail edge corner byte sparse frontier)
flags=(HW2_DRT_EARLY_TAIL_REJECTION=1 HW2_DRT_GROUP_EDGE_LOADS=1 \
       HW2_DRT_FIXED_CORNER_INDEX=1 HW2_DRT_PREDECESSOR_STORAGE=1 \
       HW2_DRT_PREDECESSOR_STORAGE=2 HW2_DRT_FRONTIER_SLACK=2)
run_case reference_trace 1
for i in "${!cases[@]}"; do
    name="${cases[$i]}_trace"
    run_case "$name" 1 "${flags[$i]}"
    compare_trace "$name"
done

# Mirror the measured sequence to detect server drift. Trace output remains off.
run_case reference_a 0
for i in "${!cases[@]}"; do
    run_case "${cases[$i]}_a" 0 "${flags[$i]}"
done
for (( i=${#cases[@]}-1; i>=0; --i )); do
    run_case "${cases[$i]}_b" 0 "${flags[$i]}"
done
run_case reference_b 0
printf 'finished\n' > "$out/state.txt"
