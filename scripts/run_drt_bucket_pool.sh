#!/usr/bin/env bash
# Quality-gate and ABBA benchmark for recycling pending A* bucket nodes.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
binary="$(realpath "${1:?candidate OpenROAD binary}")"
snapshot="$(realpath "${2:?worker snapshot directory}")"
fused="$(realpath "${3:?17-variable fused environment file}")"
out="$(realpath -m "${4:?new output directory}")"
mkdir "$out"
export ENABLE_GPU=0 OMP_DYNAMIC=FALSE
export HW2_WORKER_DUMP="$snapshot/dump"
export HW2_WORKER_NAME="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["worker"])' "$snapshot/snapshot.json")"
unset HW2_DRT_LAYER_PTR_CACHE HW2_DRT_EDGE_MEMO
set -a
# shellcheck disable=SC1090
. "$fused"
set +a

run_case() {
    local name="$1" recycle="$2" trace="$3"
    export HW2_DRT_BUCKET_NODE_RECYCLE="$recycle"
    export HW2_DRT_TRACE_PATHS="$trace" HW2_DRT_PROFILE=1
    export HW2_WORKER_DRC="$out/$name.drc.rpt"
    python3 scripts/time_command.py "$out/$name.kv" "$out/$name.log" -- \
        env -u LD_PRELOAD -u MALLOC_CONF \
        "$binary" -exit -no_init "$snapshot/replay.tcl"
    grep -F 'End number of markers ' "$out/$name.log" > "$out/$name.markers"
    grep '^HW2_DRT_WORKER ' "$out/$name.log" > "$out/$name.profile"
    if [[ "$trace" == 1 ]]; then
        grep '^HW2_MAZE_TRACE ' "$out/$name.log" > "$out/$name.paths"
        test "$(wc -l < "$out/$name.paths" | tr -d ' ')" = 750
        ! grep -q '^HW2_MAZE_TRACE found=0 ' "$out/$name.paths"
    fi
}

# Same candidate executable; only the opt-in recycling flag changes.
run_case reference 0 1
run_case recycled 1 1
cmp "$out/reference.paths" "$out/recycled.paths"
cmp "$out/reference.markers" "$out/recycled.markers"
cmp "$out/reference.drc.rpt" "$out/recycled.drc.rpt"

run_case A1_reference 0 0
run_case B1_recycled 1 0
run_case B2_recycled 1 0
run_case A2_reference 0 0
for name in A1_reference B1_recycled B2_recycled A2_reference; do
    cmp "$out/reference.markers" "$out/$name.markers"
    cmp "$out/reference.drc.rpt" "$out/$name.drc.rpt"
done

python3 - "$out" <<'PY'
from pathlib import Path
import re
import sys

out = Path(sys.argv[1])
for name in ("A1_reference", "B1_recycled", "B2_recycled", "A2_reference"):
    text = (out / f"{name}.log").read_text(errors="replace")
    match = re.search(r"HW2_DRT_WORKER iter=0 total_ns=(\d+) maze_ns=(\d+) gc_ns=(\d+)", text)
    if not match:
        raise SystemExit(f"missing internal profile for {name}")
    print(name, "total_ns maze_ns gc_ns", *match.groups())
PY
printf 'quality_and_abba_passed\n' > "$out/state.txt"
