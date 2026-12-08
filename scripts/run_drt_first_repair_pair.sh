#!/usr/bin/env bash
# Compare the first repair pass with the identical, freshly generated initial routing.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(realpath -m "${1:?new result directory}")
screen=${2:?completed repair worker screening directory}
export HW2_PHASE=${3:-repair}
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
case "$HW2_PHASE" in
  repair) test "$(cat "$screen/run.exit")" = 0; grep -q 'Updated=true' "$screen/free_guides.summary" ;;
  initial) grep -q 'Updated=true' "$screen/initial-all_free.summary" ;;
  *) exit 2 ;;
esac
router="$PWD/results/drt-axis-native-formal-v1/axis_native"
export HW2_DRT_ODB="$PWD/results/drt-pin-index-20261205-215515/paired/baseline_a.odb"
sha256sum "$router" "$HW2_DRT_ODB" > "$out/inputs.sha256"
sha256sum -c results/drt-full-axis-native-node2-v1/binary.sha256
printf '%s  %s\n' 2b3c44ba43d80907c2b8653ce2d02111f0228730e1836bb9e8b0796a3e18d371 "$HW2_DRT_ODB" | sha256sum -c -
set -a
source results/drt-full-fused-three-new-20261206-221305/optimized.env
set +a
export ENABLE_GPU=0 OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE HW2_DRT_TRACE_PATHS=0 HW2_DRT_PROFILE=0
cat > "$out/round.tcl" <<'TCL'
read_db $::env(HW2_DRT_ODB)
set_thread_count 2
detailed_route -single_step_dr -no_pin_access -verbose 1 -output_drc $::env(HW2_DRT_OUTPUT)/route.drc.rpt
set guide [expr {$::env(HW2_PHASE) eq "initial" && $::env(HW2_POLICY) eq "candidate" ? "false" : "true"}]
set initial_start [clock microseconds]
drt::step_dr 7 0 3 8 0 8 0.95 1 $guide
puts "INITIAL_US=[expr {[clock microseconds]-$initial_start}]"
set initial [detailed_route_num_drvs]
puts "INITIAL_END_DRV=$initial"
if {$guide && $initial != 47083} {error "initial routing differs from archived baseline"}
if {$::env(HW2_PHASE) eq "repair"} {
  puts "REPAIR_START_DRV=$initial"
  set start [clock microseconds]
  if {$::env(HW2_POLICY) eq "reference"} {
    drt::step_dr 7 -2 3 8 8 8 0.95 1 true
  } else {
    drt::step_dr 7 -2 8 8 32 8 0.95 0 false
  }
  puts "REPAIR_US=[expr {[clock microseconds]-$start}]"
  puts "REPAIR_END_DRV=[detailed_route_num_drvs]"
}
drt::step_end
puts "PHASE_ROUTED=[design_is_routed -verbose]"
write_def $::env(HW2_DRT_OUTPUT)/route.def
TCL
for mode in reference candidate; do
  export HW2_POLICY="$mode" HW2_DRT_OUTPUT="$out/$mode"
  mkdir "$HW2_DRT_OUTPUT"
  echo "$mode" > "$out/state"
  (ulimit -v 9437184; python3 scripts/time_command.py "$out/$mode/time.kv" "$out/$mode/stage.log" -- \
     "$router" -exit -no_init "$out/round.tcl")
  grep -E '^(INITIAL|REPAIR|PHASE)_' "$out/$mode/stage.log" > "$out/$mode/metrics"
  if [[ $HW2_PHASE == repair && $mode == reference ]]; then grep -x 'REPAIR_END_DRV=36595' "$out/$mode/metrics"; fi
done
echo measured > "$out/state"
