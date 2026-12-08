#!/usr/bin/env bash
# Diagnostic only: measure how much work an exact static field could remove.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(realpath -m "${1:?new results directory}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
src="$HW2_OPENROAD_SOURCE/src/drt/src/dr/FlexGridGraph_maze.cpp"
formal="$PWD/results/drt-formal-source-v1/src/drt/src/dr/FlexGridGraph_maze.cpp"
printf '%s  %s\n' 424ccf87f6979c775874d6c63680f772174ef5b54dc46aeb26b1cb269d37be01 "$formal" | sha256sum -c -
patch --fuzz=0 --output="$out/guided.cpp" "$formal" < patches/drt-capped-reverse-guidance.patch
cp -p "$src" "$out/before.cpp"
finish(){
    local rc=$?
    if cmp -s "$src" "$out/guided.cpp"; then cp -p "$out/before.cpp" "$src" || rc=1
    elif ! cmp -s "$src" "$out/before.cpp"; then rc=1; fi
    echo "$rc" > "$out/run.exit"
    exit "$rc"
}
trap finish EXIT
cp "$out/guided.cpp" "$src"
echo build > "$out/state"
bash scripts/build_openroad.sh --features=-thin_lto --remote_proxy=unix:/tmp/hw2-bazel-cache.sock --remote_verify_downloads=true --remote_max_connections=8 --remote_timeout=15s --remote_retries=1 --override_module=sv-lang=/opt/hw2-slang-verified --remote_cache=https://bazel.precisioninno.com --remote_upload_local_results=false 9>&- > "$out/build.log" 2>&1
cp -L "$HW2_OPENROAD_SOURCE/bazel-bin/openroad" "$out/router"
set -a
source results/drt-full-fused-three-new-20261206-221305/optimized.env
set +a
export ENABLE_GPU=0 OMP_DYNAMIC=FALSE HW2_DRT_TRACE_PATHS=1 HW2_DRT_PROFILE=1
"${HW2_NVCC:-/usr/local/cuda/bin/nvcc}" -std=c++17 -O3 -arch=sm_90 tools/drt_static_potential.cu -o "$out/check_bound" > "$out/check-build.log" 2>&1
for stage in initial repair; do
  snap=results/drt-worker-ablation-20261205-100326/snapshot
  export HW2_DRT_POTENTIAL_CALL=15
  if [[ $stage == repair ]]; then
    snap=results/drt-first-repair-capture-20261205-120354/snapshot
    export HW2_DRT_POTENTIAL_CALL=349
  fi
  export HW2_WORKER_DUMP="$PWD/$snap/dump"
  HW2_WORKER_NAME=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["worker"])' "$snap/snapshot.json")
  export HW2_WORKER_NAME
  for mode in reference 512 4096 32768; do
    echo "$stage $mode" > "$out/state"
    base="$out/$stage-$mode"
    unset HW2_DRT_USE_POTENTIAL HW2_DRT_BOUND_DUMP HW2_DRT_BOUND_BUDGET
    if [[ $mode != reference ]]; then
        export HW2_DRT_USE_POTENTIAL=1 HW2_DRT_BOUND_BUDGET="$mode" HW2_DRT_BOUND_DUMP="$base.bounds"
    fi
    export HW2_WORKER_DRC="$base.drc"
    "$out/router" -exit -no_init "$snap/replay.tcl" > "$base.log" 2>&1
    grep '^HW2_GUIDANCE_' "$base.log" > "$base.probe"
    grep '^HW2_MAZE_TRACE ' "$base.log" > "$base.paths"
    sed -E 's/ expanded=[0-9]+//' "$base.paths" > "$base.routes"
    grep -F 'End number of markers ' "$base.log" > "$base.markers"
    if [[ $mode != reference ]]; then
        "$out/check_bound" "results/drt-static-potential-v1/$stage.graph" --verify-bound "$base.bounds" > "$base.check"
    fi
  done
  original="results/drt-static-potential-v1/$stage-reference"
  for ext in paths drc markers; do cmp "$original.$ext" "$out/$stage-reference.$ext"; done
done
python3 scripts/summarize_drt_capped_guidance.py "$out"
echo measured > "$out/state"
