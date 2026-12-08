#!/usr/bin/env bash
# Measure graph construction and the selected real A* call in the router process.
set -euo pipefail
cd "$(dirname "$0")/.."
tree=$(cat "${1:?prepared build directory}/tree")
lib=$(realpath "${2:?CUDA field library}")
out=$(realpath -m "${3:?new results directory}")
mode=${4:-selected}
case "$mode" in selected|workload) ;; *) exit 2 ;; esac
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
src="$tree/openroad/src/drt/src/dr/FlexGridGraph_maze.cpp"
orig=results/drt-static-guidance-v1/guided.cpp
printf '%s  %s\n' 23daf8dc8eb433e59d856e4781dbe73bc173d08712546332797e272c89a5585c "$orig" | sha256sum -c -
patch --fuzz=0 -o "$out/candidate.cpp" "$orig" < patches/drt-live-gpu-field.patch
if [[ $mode == workload ]]; then
  mv "$out/candidate.cpp" "$out/live.cpp"
  patch --fuzz=0 -o "$out/candidate.cpp" "$out/live.cpp" < patches/drt-workload-gpu-field.patch
fi
cp "$src" "$out/before.cpp"
finish() {
  local rc=$?
  if cmp -s "$src" "$out/candidate.cpp"; then
    cp "$out/before.cpp" "$src" || rc=1
  elif ! cmp -s "$src" "$out/before.cpp"; then
    rc=1
  fi
  echo "$rc" > "$out/run.exit"
}
trap finish EXIT
echo building > "$out/state"
cp "$out/candidate.cpp" "$src"
bash scripts/build_drt_offline.sh "$tree" 9>&- > "$out/build.log" 2>&1
cp -L "$tree/openroad/bazel-bin/openroad" "$out/router"
sha256sum "$out"/{candidate.cpp,router} "$lib" > "$out/inputs.sha256"
set -a
source results/drt-full-fused-three-new-20261206-221305/optimized.env
set +a
export ENABLE_GPU=0 OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE HW2_DRT_PROFILE=0
unset HW2_DRT_USE_POTENTIAL HW2_DRT_BOUND_DUMP HW2_DRT_GUIDANCE_TRIGGER
if [[ $mode == workload ]]; then
  unset HW2_DRT_POTENTIAL_CALL
  export HW2_DRT_GPU_FIELD_LIBRARY="$lib"
  for stage in initial repair; do
    for threshold in 0 131072; do
      python3 scripts/test_drt_online_trigger.py "$out/router" "$out/$stage-$threshold" \
        --stage "$stage" --threshold "$threshold" --gpu-library "$lib"
    done
    snap=results/drt-worker-ablation-20261205-100326/snapshot
    if [[ $stage == repair ]]; then snap=results/drt-first-repair-capture-20261205-120354/snapshot; fi
    export HW2_WORKER_DUMP="$PWD/$snap/dump"
    HW2_WORKER_NAME=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["worker"])' "$snap/snapshot.json")
    export HW2_WORKER_NAME HW2_DRT_TRACE_PATHS=0
    for trial in A1 B1 B2 A2; do
      export HW2_DRT_GPU_TRIGGER=0
      if [[ $trial == B* ]]; then export HW2_DRT_GPU_TRIGGER=131072; fi
      base="$out/$stage-$trial"
      export HW2_WORKER_DRC="$base.drc"
      echo "$stage $trial" > "$out/state"
      python3 scripts/time_command.py "$base.kv" "$base.log" -- "$out/router" -exit -no_init "$snap/replay.tcl"
      cmp "$base.drc" "$out/$stage-0/worker.drc"
      grep -F 'End number of markers ' "$base.log" > "$base.markers"
      cmp "$base.markers" "results/drt-static-guidance-v1/$stage-reference.markers"
      if [[ $trial == B* ]]; then grep -q '^HW2_GPU_FIELD ' "$base.log"; fi
    done
  done
  echo passed > "$out/state"
  exit 0
fi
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
  for mode in check-A check-B A1 B1 B2 A2; do
    echo "$stage $mode" > "$out/state"
    base="$out/$stage-$mode"
    unset HW2_DRT_GPU_FIELD_LIBRARY
    if [[ $mode == *B* ]]; then export HW2_DRT_GPU_FIELD_LIBRARY="$lib"; fi
    export HW2_DRT_TRACE_PATHS=0 HW2_WORKER_DRC="$base.drc"
    if [[ $mode == check-* ]]; then export HW2_DRT_TRACE_PATHS=1; fi
    python3 scripts/time_command.py "$base.kv" "$base.log" -- "$out/router" -exit -no_init "$snap/replay.tcl"
    grep '^HW2_LIVE_QUERY ' "$base.log" > "$base.query"
    if [[ $mode == *B* ]]; then grep '^HW2_GPU_FIELD ' "$base.log" >> "$base.query"; fi
    ref="results/drt-static-guidance-v1/$stage-reference"
    grep -F 'End number of markers ' "$base.log" > "$base.markers"
    cmp "$ref.markers" "$base.markers"
    cmp "$ref.drc" "$base.drc"
    if [[ $mode == check-* ]]; then
      grep '^HW2_MAZE_TRACE ' "$base.log" | sed -E 's/ expanded=[0-9]+//' > "$base.routes"
      cmp "$ref.routes" "$base.routes"
    fi
  done
done
echo passed > "$out/state"
