#!/usr/bin/env bash
# Class timer for stage 06. Fresh downstream outputs also feed RCX, STA, and GDS.
set -euo pipefail
cd "$(dirname "$0")/.."
pilot=$(realpath "${1:?validated routed pilot directory}")
envfile=$(realpath "${2:?course tool environment}")
out=$(realpath -m "${3:?new result directory}")
access=${4:-default}
clip=${5:-default}
upstream=${6:-checkpoint}
first_repair_limit=${7:-default}
second_repair_limit=${8:-default}
mirror=${HW2_MIRROR_CTS:-0}
validate=${HW2_FULL_VALIDATION:-0}
case "$validate" in 0|1) ;; *) exit 2;; esac
if [[ "$validate" == 1 && "$upstream" != fresh_gpu ]]; then exit 2; fi
case "$mirror" in 0|1) ;; *) exit 2;; esac
case "$upstream" in checkpoint|fresh_gpu) ;; *) echo "unexpected upstream mode: $upstream" >&2; exit 2;; esac
ref="$PWD/results/course-rerun-20261204-114145/cpu"
input_hash=4489aa67a4d2d6376e60c40c85a9c58243d7bc471c79ef079bbc4c6b4d0e0df2
if [[ -n ${HW2_REPLAY_FROM:-} ]]; then
    test "$upstream" = checkpoint
    ref=$(realpath "$HW2_REPLAY_FROM")
    test "$(cat "$ref/run.exit")" = 0
    grep -Fq 'HPWL backend: GPU (HW2 fused CUDA HPWL)' "$ref/logs/03_placement.log"
    read -r input_hash _ < "$ref/new-upstream.sha256"
fi
test "$(cat "$pilot/run.exit")" = 0
grep -Fxq HW2_ROUTE_MARKERS=0 "$pilot/stage.log"
grep -Eq '^HW2_DESIGN_IS_ROUTED=(1|true)$' "$pilot/stage.log"
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
mkdir -p "$out"/{bin,work,netlist,logs,metrics}
source "$envfile"
export HW2_ROUTER="${HW2_ROUTER:-$PWD/results/drt-axis-native-formal-v1/axis_native}"
export HW2_COURSE_OPENROAD="$PWD/build/openroad-gpu"
test -x "$HW2_ROUTER" && test -x "$HW2_COURSE_OPENROAD"
sha256sum -c "${HW2_ROUTER_MANIFEST:-results/drt-full-axis-native-node2-v1/binary.sha256}" > "$out/binary-check"
if [[ "$upstream" == checkpoint ]]; then
    cp "$ref"/work/{2_floorplan,3_place,4_cts}.odb "$out/work/"
    cp "$ref/netlist/synth.v" "$out/netlist/"
    cp "$ref/logs/01_synth.log" "$out/logs/"
    cp "$ref/metrics/02_floorplan.kv" "$out/metrics/"
    if [[ "$mirror" == 1 ]]; then
        cmp "$ref/work/4_cts.odb" "$out/work/4_cts.odb"
        sha256sum "$out/work/4_cts.odb" >> "$out/binary-check"
    else
        cp "$ref/work/5_grt.odb" "$out/work/"
        printf '%s  %s\n' "$input_hash" "$out/work/5_grt.odb" | sha256sum -c - >> "$out/binary-check"
    fi
else
    cp "${HW2_PLACEMENT_PROBE_FILE:-results/course-rerun-20261204-114145/placement-probe.tcl}" "$out/placement-probe.tcl"
    nvidia-smi --query-gpu=name,uuid,driver_version --format=csv > "$out/gpu.txt"
    sha256sum "$HW2_COURSE_OPENROAD" >> "$out/binary-check"
fi
export HW2_PLACEMENT_TCL="$out/placement-probe.tcl"
export HW2_MIRROR_CTS="$mirror" HW2_GRT_TCL="$out/05_mirror.tcl"
if [[ "$mirror" == 1 ]]; then
    python3 scripts/make_grt_mirror.py /work/flow/05_global_route.tcl "$HW2_GRT_TCL"
fi
export HW2_COURSE_AS_KB="$(ulimit -S -v)" HW2_GPU_RSS_REPORT="$out/placement_peak_rss.kib"
export HW2_GPU_GUARD="$PWD/scripts/run_gpu_rss_guard.py"
export HW2_UPSTREAM="$upstream"
export HW2_COURSE_STAGE="$out/06_policy.tcl"
flags=(--reconnect-pg)
if [[ "$access" != default ]]; then flags+=(--min-access "$access"); fi
if [[ "$clip" != default ]]; then flags+=(--first-clip "$clip"); fi
if [[ -n ${HW2_REPAIR_CLIP:-} ]]; then flags+=(--repair-clip "$HW2_REPAIR_CLIP"); fi
if [[ "$first_repair_limit" != default ]]; then flags+=(--first-repair-limit "$first_repair_limit"); fi
if [[ "$second_repair_limit" != default ]]; then flags+=(--second-repair-limit "$second_repair_limit"); fi
python3 scripts/make_drt_course_stage.py /work/flow/06_detail_route.tcl "$pilot/route.tcl" "$HW2_COURSE_STAGE" "${flags[@]}"
cat > "$out/bin/openroad" <<'WRAP'
#!/usr/bin/env bash
set -eu
if [[ "${*: -1}" == */06_detail_route.tcl ]]; then
    exec env ENABLE_GPU=0 "$HW2_ROUTER" -exit -no_init "$HW2_COURSE_STAGE"
elif [[ "$HW2_MIRROR_CTS" == 1 && "${*: -1}" == */05_global_route.tcl ]]; then
    exec "$HW2_COURSE_OPENROAD" -exit -no_init "$HW2_GRT_TCL"
elif [[ "$HW2_UPSTREAM" == fresh_gpu && "${*: -1}" == */03_placement.tcl ]]; then
    ulimit -S -v "$HW2_COURSE_AS_KB"
    exec env ENABLE_GPU=1 HW2_HPWL_SUBGROUP=32 python3 "$HW2_GPU_GUARD" 9437184 "$HW2_GPU_RSS_REPORT" "$HW2_COURSE_OPENROAD" -exit -no_init "$HW2_PLACEMENT_TCL"
else
    exec "$HW2_COURSE_OPENROAD" "$@"
fi
WRAP
chmod +x "$out/bin/openroad"
export PATH="$out/bin:$PATH" BASELINE_DIR_EXT="$out" ENABLE_GPU=0 OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE
export SMOKE=0 CORE_UTIL_EXT=30 RTL_NUM_LANES_EXT=4 RTL_SIMT_STACK_DEPTH_EXT=8 KEEP_HIER_EXT=1 SKIP_VALIDATE_EXT=1 RESUME=1
if [[ "$validate" == 1 ]]; then
    export SKIP_VALIDATE_EXT=0
    export HW2_REAL_MAGIC
    HW2_REAL_MAGIC=$(command -v magic)
    export HW2_VALIDATION_START="$out/validation_start_ns"
    cat > "$out/bin/magic" <<'MAGIC'
#!/usr/bin/env bash
set -eu
if [[ ${STAGE:-} == 10_drc && ! -e "$HW2_VALIDATION_START" ]]; then
    python3 -c 'import time; print(time.monotonic_ns())' > "$HW2_VALIDATION_START"
fi
exec "$HW2_REAL_MAGIC" "$@"
MAGIC
    chmod +x "$out/bin/magic"
fi
if [[ "$upstream" == fresh_gpu ]]; then export RESUME=0; fi
unset ONLY WORK_DIR_EXT FENCE FENCE_EXT DRT_END_ITER DRT_END_ITER_EXT
set -a
source "$pilot/settings.env"
source "$pilot/initial-policy.env"
set +a
export HW2_DRT_HEURISTIC_NUMERATOR=2 HW2_DRT_FRONTIER_SLACK=0 HW2_DRT_TRACE_PATHS=0 HW2_DRT_PROFILE=0
cp "$pilot/settings.env" "$out/settings.env"
echo running > "$out/state"
ulimit -S -v 9437184
if [[ "$validate" == 1 ]]; then python3 -c 'import time; print(time.monotonic_ns())' > "$out/flow_start_ns"; fi
/usr/bin/time -f 'elapsed_s=%e' -o "$out/flow_wall.kv" bash /work/flow/run_all.sh > "$out/flow.log" 2>&1
if [[ "$validate" == 1 ]]; then
    for stage in 10_drc 10_klayout_drc 10_lvs; do test -s "$out/metrics/time_$stage.kv"; done
    test -s "$out/validation_start_ns"
    test -s "$out/rpt/drc_klayout.lyrdb" && test -s "$out/rpt/lvs.klayout.lyrdb"
fi
test -s "$out/work/6_route.odb" && test -s "$out/def/route.def" && test -s "$out/gds/NutShellGPUbackend.gds"
test -s "$out/metrics/time_detail_route.kv"
grep -Eq '^HW2_DESIGN_IS_ROUTED=(1|true)$' "$out/logs/06_detail_route.log"
grep -Fxq HW2_ROUTE_MARKERS=0 "$out/logs/06_detail_route.log"
if [[ "$upstream" == fresh_gpu ]]; then
    grep -Fq 'HPWL backend: GPU (HW2 fused CUDA HPWL)' "$out/logs/03_placement.log"
    test -s "$out/metrics/time_synth.kv" && test -s "$out/metrics/time_placement.kv"
    sha256sum "$out/work/5_grt.odb" > "$out/new-upstream.sha256"
fi
echo measured > "$out/state"
