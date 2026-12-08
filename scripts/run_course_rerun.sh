#!/usr/bin/env bash
# Run both variants with the course timer, then validate their saved GDS files.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
out="$(realpath -m "${1:?provide a new result directory}")"
test -x "$root/build/openroad-gpu"
test "$(readlink -f /work)" = "$root/course"
test -f "$root/setup/course-env.sh"

exec 9>"$root/results/course-rerun.lock"
flock -n 9 || { echo "A course rerun is already running" >&2; exit 1; }
mkdir "$out"
trap 'status=$?; printf "%s\n" "$status" > "$out/run.exit"' EXIT
mkdir "$out/bin"
cat > "$out/bin/openroad" <<'SH'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${*: -1}" == */03_placement.tcl ]]; then
    "$HW2_BINARY" -exit -no_init "$HW2_PLACEMENT_PROBE" 2>&1 |
        tee "$BASELINE_DIR/logs/hw2-placement-backend.log"
    grep -Fqx "HPWL backend: $HW2_EXPECTED_BACKEND" \
        <(sed -n 's/^.*HPWL backend: /HPWL backend: /p' \
            "$BASELINE_DIR/logs/hw2-placement-backend.log")
else
    exec "$HW2_BINARY" "$@"
fi
SH
chmod +x "$out/bin/openroad"
cat > "$out/placement-probe.tcl" <<'TCL'
set_debug_level GPL init 1
source $::env(FLOW_DIR)/03_placement.tcl
TCL
bash -n "$out/bin/openroad"
source "$root/setup/course-env.sh"
export PATH="$out/bin:$PATH"
export HW2_BINARY="$root/build/openroad-gpu"
export HW2_PLACEMENT_PROBE="$out/placement-probe.tcl"
export SMOKE=0 CORE_UTIL_EXT=30 RTL_NUM_LANES_EXT=4 RTL_SIMT_STACK_DEPTH_EXT=8 KEEP_HIER_EXT=1
unset ONLY WORK_DIR_EXT RTL_RF_REGS_EXT RTL_IMEM_SIZE_EXT DRT_END_ITER DRT_END_ITER_EXT FENCE FENCE_EXT
sha256sum "$HW2_BINARY" /work/flow/run_all.sh /work/flow/collect_metrics.sh > "$out/input.sha256"

for mode in cpu custom_gpu; do
    export BASELINE_DIR_EXT="$out/$mode"
    if [[ "$mode" == cpu ]]; then
        export ENABLE_GPU=0 HW2_EXPECTED_BACKEND='CPU (OpenMP)'
        unset HW2_HPWL_SUBGROUP
    else
        export ENABLE_GPU=1 HW2_HPWL_SUBGROUP=32
        export HW2_EXPECTED_BACKEND='GPU (HW2 fused CUDA HPWL)'
    fi
    printf 'timed_%s\n' "$mode" > "$out/state.txt"
    RESUME=0 SKIP_VALIDATE_EXT=1 bash /work/flow/run_all.sh > "$out/$mode.timed.log" 2>&1
    test -s "$BASELINE_DIR_EXT/gds/NutShellGPUbackend_annotated.gds"
    mkdir "$BASELINE_DIR_EXT/timed"
    cp "$BASELINE_DIR_EXT/"{baseline_result.csv,stage_time_summary.txt} "$BASELINE_DIR_EXT/timed/"
    awk '$1 == "TOTAL" && $2 > 0 {print; found = 1} END {exit !found}' \
        "$BASELINE_DIR_EXT/timed/stage_time_summary.txt"
done

for mode in cpu custom_gpu; do
    export BASELINE_DIR_EXT="$out/$mode"
    printf 'validation_%s\n' "$mode" > "$out/state.txt"
    RESUME=1 SKIP_VALIDATE_EXT=0 bash /work/flow/run_all.sh > "$out/$mode.validation.log" 2>&1
    test -s "$BASELINE_DIR_EXT/rpt/drc_klayout.lyrdb"
    test -s "$BASELINE_DIR_EXT/logs/10_lvs.log"
done
printf 'finished\n' > "$out/state.txt"
