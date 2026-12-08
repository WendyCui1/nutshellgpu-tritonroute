#!/usr/bin/env bash
# Run isolated pin-access trials by default. Request a route trial separately.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
mode="${3:-pin-access}"
case "$mode" in
    pin-access|route-first-round|route-min2) ;;
    allocator-jemalloc)
        jemalloc="$(realpath "${4:?jemalloc shared library path required}")"
        test -r "$jemalloc" ;;
    *) echo "Unknown trial: $mode (expected pin-access, allocator-jemalloc, route-first-round or route-min2)" >&2; exit 2 ;;
esac
case_root="$(realpath -m "${1:?new result directory}")"
input="$(realpath "${2:?baseline 5_grt.odb}")"
test -s "$input"
test -x build/openroad-gpu
test "$(readlink -f /work)" = "$root/course"
exec 9>"$root/results/course-rerun.lock"
if [[ "$mode" == allocator-jemalloc || "$mode" == route-first-round ]]; then
    flock -x 9
else
    flock -n 9 || { echo 'Another H20 course benchmark is active' >&2; exit 1; }
fi
mkdir "$case_root"
trap 'rc=$?; printf "%s\n" "$rc" > "$case_root/run.exit"' EXIT

source setup/course-env.sh
set -a
source /work/flow/env.config
set +a
export CORE_UTIL=30 ENABLE_GPU=0
unset DRT_END_ITER HW2_HPWL_SUBGROUP
sha256sum "$input" build/openroad-gpu > "$case_root/input.sha256"

run_case() {
    local name="$1" task="$2" threads="$3" minimum="$4"
    local allocator="${5:-}"
    local -a launch=(build/openroad-gpu -exit -no_init "$case_root/$task.tcl")
    if [[ "$mode" == allocator-jemalloc ]]; then
        launch=(env -u LD_PRELOAD -u MALLOC_CONF "LD_PRELOAD=$allocator" "${launch[@]}")
    fi
    export BASELINE_DIR="$case_root/$name" WORK_DIR="$case_root/$name/work"
    export FLOW_THREADS="$threads" HW2_PIN_MIN="$minimum"
    mkdir -p "$WORK_DIR"
    cp "$input" "$WORK_DIR/5_grt.odb"
    printf '%s %s threads=%s min_access_points=%s\n' "$name" "$task" "$threads" "$minimum" > "$case_root/state.txt"
    python3 scripts/time_command.py "$BASELINE_DIR/time.kv" "$BASELINE_DIR/stage.log" -- \
        "${launch[@]}"
}

cat > "$case_root/pin_access.tcl" <<'TCL'
set ::env(STAGE) 06_detail_route
source $::env(FLOW_DIR)/config.tcl
or_load_db $D_WORK/5_grt.odb
set args [list -verbose 1]
if {$::env(HW2_PIN_MIN) ne "default"} {
    lappend args -min_access_points $::env(HW2_PIN_MIN)
}
set start [clock microseconds]
pin_access {*}$args
puts "HW2_PIN_ACCESS_US=[expr {[clock microseconds] - $start}]"
if {[info exists ::env(HW2_WRITE_PIN_DB)]} {
    write_db $D_WORK/pin_access.odb
}
TCL

cat > "$case_root/detailed_route.tcl" <<'TCL'
rename detailed_route hw2_course_detailed_route
proc detailed_route {args} {
    if {$::env(HW2_PIN_MIN) ne "default"} {
        lappend args -min_access_points $::env(HW2_PIN_MIN)
    }
    tailcall hw2_course_detailed_route {*}$args
}
source $::env(FLOW_DIR)/06_detail_route.tcl
TCL

if [[ "$mode" == pin-access ]]; then
    run_case pa-default-t2 pin_access 2 default
    run_case pa-min2-t2 pin_access 2 2
    run_case pa-default-t1 pin_access 1 default
    for name in pa-default-t2 pa-min2-t2 pa-default-t1; do
        grep -H '^HW2_PIN_ACCESS_US=' "$case_root/$name/stage.log"
    done
    printf 'pin_access_finished\n' > "$case_root/state.txt"
    exit 0
fi

if [[ "$mode" == allocator-jemalloc ]]; then
    # Keep OpenROAD, the access-point rule, thread count, and checkpoint fixed.
    # Reverse the order of the second pair to expose time-dependent host noise.
    export HW2_WRITE_PIN_DB=1
    sha256sum "$jemalloc" >> "$case_root/input.sha256"
    run_case pa-glibc-a pin_access 2 default
    run_case pa-jemalloc-a pin_access 2 default "$jemalloc"
    run_case pa-jemalloc-b pin_access 2 default "$jemalloc"
    run_case pa-glibc-b pin_access 2 default
    for name in pa-glibc-a pa-jemalloc-a pa-jemalloc-b pa-glibc-b; do
        grep -H '^HW2_PIN_ACCESS_US=' "$case_root/$name/stage.log"
        grep -qiE 'ld\.so:.*cannot be preloaded' "$case_root/$name/stage.log" && exit 1
        sha256sum "$case_root/$name/work/pin_access.odb"
        cmp "$case_root/pa-glibc-a/work/pin_access.odb" "$case_root/$name/work/pin_access.odb"
    done
    printf 'allocator_pin_access_finished\n' > "$case_root/state.txt"
    exit 0
fi

if [[ "$mode" == route-first-round ]]; then
    cat > "$case_root/route_first_round.tcl" <<'TCL'
set ::env(STAGE) 06_detail_route
source $::env(FLOW_DIR)/config.tcl
or_load_db $D_WORK/5_grt.odb
set args [list -droute_end_iter 0 -verbose 1 -output_drc $D_RPT/route_drc.rpt]
if {$::env(HW2_PIN_MIN) ne "default"} {
    lappend args -min_access_points $::env(HW2_PIN_MIN)
}
set start [clock microseconds]
detailed_route {*}$args
puts "HW2_ROUTE_US=[expr {[clock microseconds] - $start}]"
puts "HW2_ROUTE_MARKERS=[detailed_route_num_drvs]"
write_def $D_DEF/route.def
TCL
    run_case round0-default-t2 route_first_round 2 default
    run_case round0-min2-t2 route_first_round 2 2
    for name in round0-default-t2 round0-min2-t2; do
        log="$case_root/$name/stage.log"
        grep -H '^HW2_ROUTE_' "$log"
        if [[ "$(grep -ciE 'Start [0-9]+(th|st|nd|rd).+iteration' "$log")" != 1 ]]; then
            echo 'Unexpected detailed-route iteration count' >&2
            exit 1
        fi
    done
    for file in def/route.def rpt/route_drc.rpt; do
        base="$case_root/round0-default-t2/$file"
        trial="$case_root/round0-min2-t2/$file"
        test -f "$base" && test -f "$trial" || exit 1
        if cmp -s "$base" "$trial"; then
            printf '%s identical\n' "$file"
        else
            printf '%s differs\n' "$file"
        fi
    done > "$case_root/round0-output-comparison.txt"
    printf 'first_round_finished\n' > "$case_root/state.txt"
    exit 0
fi

# Isolated knob: the original convergence logic and rules still apply.
run_case route-min2-t2 detailed_route 2 2
test -s "$case_root/route-min2-t2/work/6_route.odb"
test -s "$case_root/route-min2-t2/def/route.def"
export BASELINE_DIR="$case_root/route-min2-t2" WORK_DIR="$case_root/route-min2-t2/work"
printf 'route-min2-t2 rcx_sta\n' > "$case_root/state.txt"
for stage in 07_rcx_parasitics 08_sta; do
    python3 scripts/time_command.py "$BASELINE_DIR/$stage.kv" "$BASELINE_DIR/$stage.log" -- \
        build/openroad-gpu -exit -no_init "/work/flow/$stage.tcl"
done
printf 'finished\n' > "$case_root/state.txt"
