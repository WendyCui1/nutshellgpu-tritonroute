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
env -u LD_PRELOAD -u MALLOC_CONF \
    HW2_DRT_PROFILE_DEGREE2=1 HW2_DRT_RULE_MEMO=0 \
    HW2_DRT_TARGET_SET_HEURISTIC=0 HW2_DRT_TARGET_GEOMETRY=1 \
    HW2_DRT_EARLY_TAIL_REJECTION=0 \
    HW2_DRT_GROUP_EDGE_LOADS=1 HW2_DRT_FIXED_CORNER_INDEX=1 \
    HW2_DRT_PREDECESSOR_STORAGE=2 HW2_DRT_HEURISTIC_NUMERATOR=2 \
    HW2_DRT_FRONTIER_SLACK=0 HW2_DRT_PROFILE=1 HW2_DRT_TRACE_PATHS=1 \
    HW2_DRT_WAVEFRONT_MEMO=1 HW2_DRT_BUCKET_QUEUE=2 \
    HW2_DRT_BUCKET_STALE=1 HW2_DRT_INDEXED_NEIGHBORS=1 \
    HW2_DRT_INTEGER_TRACEBACK=1 HW2_DRT_COMPACT_WAVEFRONT=1 \
    HW2_DRT_SHARED_PARENT_COMMIT=1 HW2_DRT_REUSE_EDGE_VIEW=1 \
    HW2_DRT_DIRECT_FRONTIER=1 HW2_DRT_COMPACT_MEMO=1 \
    HW2_DRT_PLANAR_STRIDES=1 HW2_DRT_EXACT_COST_PAGE=1 \
    HW2_WORKER_DRC="$out/worker.drc.rpt" \
    "$binary" -exit -no_init "$snapshot/replay.tcl" \
    > "$out/worker.log" 2>&1
grep '^HW2_DRT_DEGREE2 ' "$out/worker.log" > "$out/degree2.profile"
grep '^HW2_MAZE_TRACE ' "$out/worker.log" > "$out/maze.paths"
grep -F 'End number of markers ' "$out/worker.log" > "$out/markers.txt"
