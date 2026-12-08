#!/usr/bin/env bash
# Compare a guide-restricted first maze attempt with the existing fallback.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
binary="$(realpath "${1:?experiment binary}")"
snapshot="$(realpath "${2:?saved worker snapshot}")"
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
    local name="$1" guide_first="$2" trace="$3"
    printf '%s\n' "$name" > "$out/state.txt"
    python3 scripts/time_command.py "$out/$name.kv" "$out/$name.log" -- \
        env -u LD_PRELOAD -u MALLOC_CONF \
        HW2_DRT_GUIDE_CORRIDOR_FIRST="$guide_first" \
        HW2_DRT_TARGET_SET_HEURISTIC=0 \
        HW2_DRT_GOAL_TIEBREAK=0 \
        HW2_DRT_EARLY_TAIL_REJECTION=0 \
        HW2_DRT_GROUP_EDGE_LOADS=1 \
        HW2_DRT_FIXED_CORNER_INDEX=1 \
        HW2_DRT_PREDECESSOR_STORAGE=2 \
        HW2_DRT_HEURISTIC_NUMERATOR=2 \
        HW2_DRT_FRONTIER_SLACK=0 \
        HW2_DRT_PROFILE=1 HW2_DRT_TRACE_PATHS="$trace" \
        HW2_DRT_WAVEFRONT_MEMO=1 HW2_DRT_BUCKET_QUEUE=2 \
        HW2_DRT_BUCKET_STALE=1 HW2_DRT_INDEXED_NEIGHBORS=1 \
        HW2_DRT_INTEGER_TRACEBACK=1 HW2_DRT_COMPACT_WAVEFRONT=1 \
        HW2_DRT_SHARED_PARENT_COMMIT=1 HW2_DRT_REUSE_EDGE_VIEW=1 \
        HW2_DRT_DIRECT_FRONTIER=1 HW2_DRT_COMPACT_MEMO=1 \
        HW2_DRT_PLANAR_STRIDES=1 HW2_DRT_TARGET_GEOMETRY=1 \
        HW2_DRT_EXACT_COST_PAGE=1 \
        HW2_WORKER_DRC="$out/$name.drc.rpt" \
        "$binary" -exit -no_init "$snapshot/replay.tcl"
    grep -F 'End number of markers ' "$out/$name.log" > "$out/$name.markers"
    grep '^HW2_DRT_WORKER ' "$out/$name.log" > "$out/$name.profile"
    if [[ "$trace" == 1 ]]; then
        grep '^HW2_MAZE_TRACE ' "$out/$name.log" > "$out/$name.paths"
        test -s "$out/$name.paths"
    fi
}

run_case reference_trace 0 1
run_case guide_trace 1 1
cmp "$out/reference_trace.markers" "$out/guide_trace.markers"
reference_calls="$(wc -l < "$out/reference_trace.paths" | tr -d ' ')"
guide_attempts="$(grep -c '^HW2_DRT_GUIDE_CORRIDOR ' "$out/guide_trace.log")"
guide_failures="$(grep -c '^HW2_DRT_GUIDE_CORRIDOR found=0 ' "$out/guide_trace.log" || true)"
path_failures="$(grep -c '^HW2_MAZE_TRACE found=0 ' "$out/guide_trace.paths" || true)"
path_successes="$(grep -c '^HW2_MAZE_TRACE found=1 ' "$out/guide_trace.paths" || true)"
test "$guide_attempts" = "$reference_calls"
test "$path_failures" = "$guide_failures"
test "$path_successes" = "$reference_calls"
printf 'reference_calls=%s\nguide_attempts=%s\nguide_failures=%s\n' \
    "$reference_calls" "$guide_attempts" "$guide_failures" > "$out/quality.txt"

# Timed runs use ABBA order; only the guide-first switch differs.
run_case reference_a 0 0
run_case guide_a 1 0
run_case guide_b 1 0
run_case reference_b 0 0
printf 'finished\n' > "$out/state.txt"
