#!/usr/bin/env bash
# Capture two real routing-worker frontiers and replay their queues in CUDA.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
binary="$(realpath "${1:?capture-enabled OpenROAD}")"
reference="$(realpath "${2:?directory with previously verified worker replays}")"
first="$(realpath "${3:?initial worker snapshot}")"
repair="$(realpath "${4:?repair worker snapshot}")"
out="$(realpath -m "${5:?new evidence directory}")"
test -x "$binary"
mkdir "$out"
trap 'status=$?; printf "%s\n" "$status" > "$out/run.exit"' EXIT
exec 9>"$root/results/course-rerun.lock"
flock -x 9
python3 - "$reference/selection.json" > "$out/selection.env" <<'PY'
import json
import re
import sys

flags = json.load(open(sys.argv[1]))['flags']
if not flags or not all(re.fullmatch(r'HW2_DRT_[A-Z_]+=[0-9]+', flag) for flag in flags):
    raise SystemExit('invalid experiment flags')
if 'HW2_DRT_COMPACT_WAVEFRONT=1' not in flags:
    raise SystemExit('capture requires the compact frontier')
print('\n'.join(flags))
PY
mapfile -t flags < "$out/selection.env"
export ENABLE_GPU=0 OMP_DYNAMIC=FALSE

capture() {
    local workload="$1" snapshot="$2"
    local worker
    worker="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["worker"])' "$snapshot/snapshot.json")"
    printf 'capture_%s\n' "$workload" > "$out/state.txt"
    python3 scripts/time_command.py "$out/$workload.kv" "$out/$workload.log" -- \
        env -u LD_PRELOAD -u MALLOC_CONF \
        "${flags[@]}" HW2_DRT_BUCKET_STALE=0 HW2_DRT_DIRECT_FRONTIER=0 \
        HW2_DRT_HEURISTIC_NUMERATOR=2 HW2_DRT_FRONTIER_SLACK=0 \
        HW2_DRT_PROFILE=0 HW2_DRT_TRACE_PATHS=1 \
        HW2_DRT_FRONTIER_CAPTURE="$out/$workload.queue" \
        HW2_WORKER_DUMP="$snapshot/dump" HW2_WORKER_NAME="$worker" \
        HW2_WORKER_DRC="$out/$workload.drc.rpt" \
        "$binary" -exit -no_init "$snapshot/replay.tcl"
    grep '^HW2_MAZE_TRACE ' "$out/$workload.log" > "$out/$workload.paths"
    if grep -q '^HW2_DRT_FRONTIER_CAPTURE write_failed=1$' "$out/$workload.log"; then
        echo 'frontier capture did not complete its write' >&2
        return 1
    fi
    grep '^\[DEBUG DRT-autotuner\] End number of markers ' "$out/$workload.log" > "$out/$workload.markers"
    cmp "$reference/$workload/fused_planar_strides_trace.paths" "$out/$workload.paths"
    cmp "$reference/$workload/fused_planar_strides_trace.markers" "$out/$workload.markers"
    cmp "$reference/$workload/fused_planar_strides_trace.drc.rpt" "$out/$workload.drc.rpt"
    test -s "$out/$workload.queue"
}

capture initial "$first"
capture repair "$repair"
sha256sum "$binary" "$out"/*.queue > "$out/input.sha256"
printf 'building_cuda_replay\n' > "$out/state.txt"
nvcc="${HW2_NVCC:-/usr/local/cuda/bin/nvcc}"
"$nvcc" --version > "$out/nvcc.txt"
"$nvcc" -std=c++17 -O3 -arch=sm_90 -Xcompiler=-pthread \
    tools/drt_frontier_replay.cu -o "$out/frontier_replay" > "$out/build.log" 2>&1
printf 'running_cuda_replay\n' > "$out/state.txt"
"$out/frontier_replay" "$out/initial.queue" "$out/repair.queue" > "$out/replay.log" 2>&1
printf 'finished\n' > "$out/state.txt"
