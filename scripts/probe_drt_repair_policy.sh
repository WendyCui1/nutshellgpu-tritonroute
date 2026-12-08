#!/usr/bin/env bash
# Screen algorithm choices on a saved repair worker. Timings are diagnostic.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(realpath -m "${1:?new output directory}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
router=results/drt-axis-native-formal-v1/axis_native
snap=results/drt-first-repair-capture-20261205-120354/snapshot
sha256sum "$router" "$snap"/dump/worker*/worker.bin > "$out/inputs.sha256"
set -a
source results/drt-full-fused-three-new-20261206-221305/optimized.env
set +a
export OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE ENABLE_GPU=0 HW2_DRT_PROFILE=1 HW2_DRT_TRACE_PATHS=1
export HW2_WORKER_DUMP="$PWD/$snap/dump"
HW2_WORKER_NAME=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["worker"])' "$snap/snapshot.json")
export HW2_WORKER_NAME
while read -r name settings; do
  echo "$name" > "$out/state"
  tcl="$out/$name.tcl"
  sed "/^detailed_route_run_worker/i detailed_route_worker_debug $settings" "$snap/replay.tcl" > "$tcl"
  export HW2_WORKER_DRC="$out/$name.drc"
  timeout 180 nice -n 5 "$router" -exit -no_init "$tcl" > "$out/$name.log" 2>&1
  grep -E 'Init number of markers|End number of markers|^HW2_DRT_WORKER ' "$out/$name.log" > "$out/$name.summary"
done <<'MODES'
all -ripup_mode 1
violations -ripup_mode 0
penalty -ripup_mode 0 -marker_cost 32
more_retries -ripup_mode 0 -marker_cost 32 -maze_end_iter 8
free_guides -ripup_mode 0 -marker_cost 32 -maze_end_iter 8 -follow_guide 0
MODES
cmp "$out/all.drc" results/drt-axis-native-formal-v1/repair-axis_native-quality.drc
echo measured > "$out/state"
