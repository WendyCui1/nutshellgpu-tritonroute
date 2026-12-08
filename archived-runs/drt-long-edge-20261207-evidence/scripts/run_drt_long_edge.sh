#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
binary="$(realpath "${1:?experiment binary}")"
snapshot="$(realpath "${2:?saved worker snapshot}")"
out="$(realpath -m "${3:?new evidence directory}")"
test -x "$binary"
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
    local name="$1" mode="$2" trace="$3"
    printf '%s\n' "$name" > "$out/state.txt"
    python3 scripts/time_command.py "$out/$name.kv" "$out/$name.log" -- \
        env -u LD_PRELOAD -u MALLOC_CONF \
        HW2_DRT_LONG_EDGE="$mode" HW2_DRT_RULE_MEMO=0 \
        HW2_DRT_TARGET_SET_HEURISTIC=0 HW2_DRT_TARGET_GEOMETRY=1 \
        HW2_DRT_EARLY_TAIL_REJECTION=0 \
        HW2_DRT_GROUP_EDGE_LOADS=1 HW2_DRT_FIXED_CORNER_INDEX=1 \
        HW2_DRT_PREDECESSOR_STORAGE=2 HW2_DRT_HEURISTIC_NUMERATOR=2 \
        HW2_DRT_FRONTIER_SLACK=0 HW2_DRT_PROFILE=1 \
        HW2_DRT_TRACE_PATHS="$trace" \
        HW2_DRT_WAVEFRONT_MEMO=1 HW2_DRT_BUCKET_QUEUE=2 \
        HW2_DRT_BUCKET_STALE=1 HW2_DRT_INDEXED_NEIGHBORS=1 \
        HW2_DRT_INTEGER_TRACEBACK=1 HW2_DRT_COMPACT_WAVEFRONT=1 \
        HW2_DRT_SHARED_PARENT_COMMIT=1 HW2_DRT_REUSE_EDGE_VIEW=1 \
        HW2_DRT_DIRECT_FRONTIER=1 HW2_DRT_COMPACT_MEMO=1 \
        HW2_DRT_PLANAR_STRIDES=1 HW2_DRT_EXACT_COST_PAGE=1 \
        HW2_WORKER_DRC="$out/$name.drc.rpt" \
        "$binary" -exit -no_init "$snapshot/replay.tcl"
    grep -F 'End number of markers ' "$out/$name.log" > "$out/$name.markers"
    grep '^HW2_DRT_WORKER ' "$out/$name.log" > "$out/$name.profile"
    if [[ "$trace" == 1 ]]; then
        grep '^HW2_MAZE_TRACE ' "$out/$name.log" > "$out/$name.paths"
        test -s "$out/$name.paths"
    fi
}
run_case base_trace 0 1
run_case fast_trace 1 1
! grep -q '^HW2_MAZE_TRACE found=0 ' "$out/base_trace.paths"
! grep -q '^HW2_MAZE_TRACE found=0 ' "$out/fast_trace.paths"
base_markers="$(grep -oE 'End number of markers [0-9]+' "$out/base_trace.markers" | awk '{print $NF}')"
fast_markers="$(grep -oE 'End number of markers [0-9]+' "$out/fast_trace.markers" | awk '{print $NF}')"
test -n "$base_markers" && test -n "$fast_markers"
if (( fast_markers > base_markers )); then
    printf 'quality_gate_failed base_markers=%s fast_markers=%s\n' \
        "$base_markers" "$fast_markers" > "$out/quality.txt"
    exit 1
fi
printf 'all_searches_found=1 base_calls=%s fast_calls=%s base_markers=%s fast_markers=%s paths_equal=%s drc_equal=%s\n' \
    "$(wc -l < "$out/base_trace.paths")" \
    "$(wc -l < "$out/fast_trace.paths")" \
    "$base_markers" "$fast_markers" \
    "$(cmp -s "$out/base_trace.paths" "$out/fast_trace.paths" && echo yes || echo no)" \
    "$(cmp -s "$out/base_trace.drc.rpt" "$out/fast_trace.drc.rpt" && echo yes || echo no)" \
    > "$out/quality.txt"
run_case base_a 0 0
run_case fast_a 1 0
run_case fast_b 1 0
run_case base_b 0 0
printf 'finished\n' > "$out/state.txt"
