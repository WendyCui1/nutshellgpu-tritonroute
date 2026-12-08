#!/usr/bin/env bash
# Compare 4K and 16K exact-cost pages on one saved worker.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
base="$(realpath "${1:?4K OpenROAD binary}")"
wide="$(realpath "${2:?16K OpenROAD binary}")"
snapshot="$(realpath "${3:?saved worker snapshot}")"
out="$(realpath -m "${4:?new evidence directory}")"
test -x "$base" && test -x "$wide" && test -f "$snapshot/snapshot.json"
mkdir "$out"
trap 'rc=$?; printf "%s\n" "$rc" > "$out/run.exit"' EXIT
exec 9>"$root/results/course-rerun.lock"
flock -x 9

export ENABLE_GPU=0 OMP_DYNAMIC=FALSE
export HW2_WORKER_DUMP="$snapshot/dump"
worker="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["worker"])' "$snapshot/snapshot.json")"
export HW2_WORKER_NAME="$worker"
sha256sum "$base" "$wide" "$snapshot/dump/design.odb" \
  "$snapshot/dump/$worker/worker.bin" > "$out/input.sha256"

run_case() {
  local name="$1" bin="$2" bucket="$3" trace="$4"
  printf '%s\n' "$name" > "$out/state.txt"
  python3 scripts/time_command.py "$out/$name.kv" "$out/$name.log" -- \
    env -u LD_PRELOAD -u MALLOC_CONF \
    HW2_DRT_LONG_EDGE=0 HW2_DRT_RULE_MEMO=0 \
    HW2_DRT_TARGET_SET_HEURISTIC=0 HW2_DRT_TARGET_GEOMETRY=1 \
    HW2_DRT_COMPACT_CHILD=1 HW2_DRT_EARLY_TAIL_REJECTION=0 \
    HW2_DRT_GROUP_EDGE_LOADS=1 HW2_DRT_FIXED_CORNER_INDEX=1 \
    HW2_DRT_PREDECESSOR_STORAGE=2 HW2_DRT_HEURISTIC_NUMERATOR=2 \
    HW2_DRT_FRONTIER_SLACK=0 HW2_DRT_PROFILE=1 \
    HW2_DRT_TRACE_PATHS="$trace" \
    HW2_DRT_WAVEFRONT_MEMO=1 HW2_DRT_BUCKET_QUEUE="$bucket" \
    HW2_DRT_BUCKET_STALE=1 HW2_DRT_INDEXED_NEIGHBORS=1 \
    HW2_DRT_INTEGER_TRACEBACK=1 HW2_DRT_COMPACT_WAVEFRONT=1 \
    HW2_DRT_SHARED_PARENT_COMMIT=1 HW2_DRT_REUSE_EDGE_VIEW=1 \
    HW2_DRT_DIRECT_FRONTIER=1 HW2_DRT_COMPACT_MEMO=1 \
    HW2_DRT_PLANAR_STRIDES=1 HW2_DRT_EXACT_COST_PAGE=1 \
    HW2_WORKER_DRC="$out/$name.drc.rpt" \
    "$bin" -exit -no_init "$snapshot/replay.tcl"
  grep -F 'End number of markers ' "$out/$name.log" > "$out/$name.markers"
  grep '^HW2_DRT_WORKER ' "$out/$name.log" > "$out/$name.profile"
  if [[ "$trace" == 1 ]]; then
    grep '^HW2_MAZE_TRACE ' "$out/$name.log" > "$out/$name.paths"
    test -s "$out/$name.paths"
    ! grep -q '^HW2_MAZE_TRACE found=0 ' "$out/$name.paths"
    grep -q '^HW2_DRT_EXACT_COST_PAGE width=' "$out/$name.log"
  fi
}

run_case reference_trace "$base" 2 1
run_case page16k_trace "$wide" 3 1
cmp "$out/reference_trace.paths" "$out/page16k_trace.paths"
cmp "$out/reference_trace.markers" "$out/page16k_trace.markers"
cmp "$out/reference_trace.drc.rpt" "$out/page16k_trace.drc.rpt"
run_case reference_a "$base" 2 0
run_case page16k_a "$wide" 3 0
run_case page16k_b "$wide" 3 0
run_case reference_b "$base" 2 0
cmp "$out/reference_trace.markers" "$out/reference_a.markers"
cmp "$out/reference_trace.markers" "$out/reference_b.markers"
cmp "$out/reference_trace.markers" "$out/page16k_a.markers"
cmp "$out/reference_trace.markers" "$out/page16k_b.markers"
cmp "$out/reference_trace.drc.rpt" "$out/reference_a.drc.rpt"
cmp "$out/reference_trace.drc.rpt" "$out/reference_b.drc.rpt"
cmp "$out/reference_trace.drc.rpt" "$out/page16k_a.drc.rpt"
cmp "$out/reference_trace.drc.rpt" "$out/page16k_b.drc.rpt"
python3 scripts/summarize_drt_worker.py "$out" > "$out/summary.json"
printf 'finished\n' > "$out/state.txt"
