#!/usr/bin/env bash
# Validate one static-distance GPU replay against reverse Dijkstra per worker.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(realpath -m "${1:?new output directory}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
echo fixture > "$out/state"
"${HW2_NVCC:-/usr/local/cuda/bin/nvcc}" -std=c++17 -O3 -arch=sm_90 tools/drt_static_potential.cu -o "$out/potential" > "$out/build-cuda.log" 2>&1
python3 - "$out/fixture.graph" <<'PY'
import struct,sys
# Four nodes on a line. Source 0 reaches goal 2 for 3+4; node 3 is isolated.
words=[0x47525431,4,1,1,1,0,7]
inf=2**32-1
for goal,e,w in [(0,3,inf),(0,4,70),(1,inf,30),(0,inf,inf)]:
    words.extend([goal,e,w,inf,inf,inf,inf])
open(sys.argv[1],'wb').write(struct.pack('<%dI'%len(words),*words))
PY
"$out/potential" "$out/fixture.graph" > "$out/fixture.log"
grep -q 'min_static_cost=7 route_cost=7' "$out/fixture.log"
src="$HW2_OPENROAD_SOURCE/src/drt/src/dr/FlexGridGraph_maze.cpp"
formal="$PWD/results/drt-formal-source-v1/src/drt/src/dr/FlexGridGraph_maze.cpp"
printf '%s  %s\n' 424ccf87f6979c775874d6c63680f772174ef5b54dc46aeb26b1cb269d37be01 "$formal" | sha256sum -c -
patch --fuzz=0 --output="$out/maze.capture.cpp" "$formal" < patches/drt-static-graph-capture.patch
cp -p "$src" "$out/maze.before.cpp"
finish(){
  local rc=$?
  if cmp -s "$src" "$out/maze.capture.cpp"; then cp -p "$out/maze.before.cpp" "$src" || rc=1
  elif ! cmp -s "$src" "$out/maze.before.cpp"; then rc=1; fi
  echo "$rc" > "$out/run.exit"
  exit "$rc"
}
trap finish EXIT
cp "$out/maze.capture.cpp" "$src"
echo build_capture > "$out/state"
bash scripts/build_openroad.sh --features=-thin_lto --remote_proxy=unix:/tmp/hw2-bazel-cache.sock --remote_verify_downloads=true --remote_max_connections=8 --remote_timeout=15s --remote_retries=1 --override_module=sv-lang=/opt/hw2-slang-verified --remote_cache=https://bazel.precisioninno.com --remote_upload_local_results=false 9>&- > "$out/build.log" 2>&1
cp -L "$HW2_OPENROAD_SOURCE/bazel-bin/openroad" "$out/capture"
reference="$PWD/results/drt-exact-cost-page-20261205-234301/openroad-exact-cost-page"
set -a
source results/drt-full-fused-three-new-20261206-221305/optimized.env
set +a
export ENABLE_GPU=0 OMP_DYNAMIC=FALSE HW2_DRT_TRACE_PATHS=1 HW2_DRT_PROFILE=1
for stage in initial repair; do
  snap=results/drt-worker-ablation-20261205-100326/snapshot
  if [[ $stage == repair ]]; then snap=results/drt-first-repair-capture-20261205-120354/snapshot; fi
  export HW2_WORKER_DUMP="$PWD/$snap/dump"
  HW2_WORKER_NAME=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["worker"])' "$snap/snapshot.json")
  export HW2_WORKER_NAME
  for mode in reference capture; do
    echo "$stage $mode" > "$out/state"
    unset HW2_DRT_STATIC_GRAPH
    binary="$reference"
    if [[ $mode == capture ]]; then export HW2_DRT_STATIC_GRAPH="$out/$stage.graph"; binary="$out/capture"; fi
    base="$out/$stage-$mode"
    export HW2_WORKER_DRC="$base.drc"
    "$binary" -exit -no_init "$snap/replay.tcl" > "$base.log" 2>&1
    grep '^HW2_MAZE_TRACE ' "$base.log" > "$base.paths"
    grep -F 'End number of markers ' "$base.log" > "$base.markers"
  done
  for ext in paths drc markers; do cmp "$out/$stage-reference.$ext" "$out/$stage-capture.$ext"; done
  test -s "$out/$stage.graph"
  for rep in 1 2 3; do "$out/potential" "$out/$stage.graph"; done > "$out/$stage-potential.log"
done
echo passed > "$out/state"
