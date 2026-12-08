#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(realpath -m "${1:?new result directory}")
screen=${2:?retry and penalty screening}
guides=${3:?guide screening}
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
test "$(cat "$screen/run.exit")" = 0
test "$(cat "$guides/state")" = passed
router="$PWD/results/drt-axis-native-formal-v1/axis_native"
snap=results/drt-first-repair-capture-20261205-120354/snapshot
export HW2_WORKER_DUMP="$PWD/$snap/dump"
HW2_WORKER_NAME=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["worker"])' "$snap/snapshot.json")
export HW2_WORKER_NAME
sha256sum -c "$screen/inputs.sha256" > "$out/verification.log"
set -a
source results/drt-full-fused-three-new-20261206-221305/optimized.env
set +a
export ENABLE_GPU=0 OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE HW2_DRT_PROFILE=1 HW2_DRT_TRACE_PATHS=0
for run in A1 B1 C1 C2 B2 A2; do
  case "$run" in
    A*) original="$screen/all" ;;
    B*) original="$guides/repair-drc_free" ;;
    C*) original="$screen/free_guides" ;;
  esac
  echo "$run" > "$out/state"
  export HW2_WORKER_DRC="$out/$run.drc"
  python3 scripts/time_command.py "$out/$run.kv" "$out/$run.log" -- "$router" -exit -no_init "$original.tcl"
  cmp "$original.drc" "$HW2_WORKER_DRC"
  grep 'End number of markers' "$original.summary" > "$out/$run.expected"
  grep 'End number of markers' "$out/$run.log" | cmp - "$out/$run.expected"
  grep '^HW2_DRT_WORKER ' "$out/$run.log" > "$out/$run.profile"
done
echo passed > "$out/state"
