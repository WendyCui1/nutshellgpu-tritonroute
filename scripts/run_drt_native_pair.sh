#!/usr/bin/env bash
# Build both variants from the same source tree and replay two recorded workers.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(realpath -m "${1:?new output directory}")
experiment=${2:-native}
case "$experiment" in native|axis|axis_native|direction_inline|batch_tail|adjacency|via_spacing|short_area) ;; *) exit 2 ;; esac
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
exec 9>results/course-rerun.lock
flock -x 9
: "${HW2_OPENROAD_SOURCE:?}"
src="$HW2_OPENROAD_SOURCE/src/drt/src/dr/FlexGridGraph_maze.cpp"
formal="$PWD/results/drt-formal-source-v1/src/drt/src/dr/FlexGridGraph_maze.cpp"
expected=424ccf87f6979c775874d6c63680f772174ef5b54dc46aeb26b1cb269d37be01
printf '%s  %s\n' "$expected" "$formal" | sha256sum -c -
candidate_patch=
case "$experiment" in
  axis|axis_native) candidate_patch=patches/drt-target-axis-distances.patch ;;
  adjacency) candidate_patch=patches/drt-adjacency-expansion.patch ;;
  batch_tail) candidate_patch=patches/drt-batch-tail-prune.patch ;;
  direction_inline) candidate_patch=patches/drt-direction-inline.patch ;;
esac
header="${src%/*}/FlexGridGraph.h"
if [[ $experiment == adjacency ]]; then
  printf '%s  %s\n' 1a7cfde1e97e0945774df00ea9f59795360ed817c63adea39de90bb232a947d4 "$header" | sha256sum -c -
  cp -p "$header" "$out/header.before.h"
  patch --fuzz=0 --output="$out/header.candidate.h" "$header" < patches/drt-adjacency-header.patch
fi
worker_source=
if [[ $experiment == via_spacing ]]; then
  worker_source="${src%/*}/FlexDR_maze.cpp"
  printf '%s  %s\n' a017d1570a383eaf6bc4eff92f05bf6cd431edd456b5e5fe4a05bb7653f2bcd0 "$worker_source" | sha256sum -c -
  cp -p "$worker_source" "$out/worker.before.cpp"
  patch --fuzz=0 --output="$out/worker.candidate.cpp" "$worker_source" < patches/drt-via-spacing-local.patch
elif [[ $experiment == short_area ]]; then
  worker_source="${src%/dr/FlexGridGraph_maze.cpp}/gc/FlexGC_main.cpp"
  cp -p "$worker_source" "$out/worker.before.cpp"
  patch --fuzz=0 --output="$out/worker.candidate.cpp" "$worker_source" < patches/drt-short-area-events.patch
fi
cp -p "$src" "$out/maze.before.cpp"
finish() {
  local status=$?
  if cmp -s "$formal" "$src" || cmp -s "$out/maze.candidate.cpp" "$src" 2>/dev/null; then
    cp -p "$out/maze.before.cpp" "$src" || status=1
  elif ! cmp -s "$out/maze.before.cpp" "$src"; then
    echo "Concurrent source change; original saved in $out" >&2
    status=1
  fi
  if [[ $experiment == adjacency ]]; then
    if cmp -s "$header" "$out/header.candidate.h"; then cp -p "$out/header.before.h" "$header" || status=1
    elif ! cmp -s "$header" "$out/header.before.h"; then status=1; fi
  fi
  if [[ -n $worker_source ]]; then
    if cmp -s "$worker_source" "$out/worker.candidate.cpp"; then cp -p "$out/worker.before.cpp" "$worker_source" || status=1
    elif ! cmp -s "$worker_source" "$out/worker.before.cpp"; then status=1; fi
  fi
  echo "$status" > "$out/run.exit"
  exit "$status"
}
trap finish EXIT
cp "$formal" "$src"
sha256sum "$src" > "$out/maze.sha256"
common=(--features=-thin_lto --remote_proxy=unix:/tmp/hw2-bazel-cache.sock --remote_verify_downloads=true --remote_max_connections=8 --remote_timeout=15s --remote_retries=1 --override_module=sv-lang=/opt/hw2-slang-verified --remote_cache=https://bazel.precisioninno.com --remote_upload_local_results=false)
for variant in generic "$experiment"; do
  echo "build $variant" > "$out/state"
  opts=()
  if [[ $variant == native || $variant == axis_native ]]; then
    opts+=('--per_file_copt=.*src/drt/src/dr/FlexGridGraph_maze\.cpp@-march=native')
  fi
  if [[ $variant != generic && -n $candidate_patch ]]; then
    patch --fuzz=0 --output="$out/maze.candidate.cpp" "$formal" < "$candidate_patch"
    cp "$out/maze.candidate.cpp" "$src"
  fi
  if [[ $variant != generic && -n $worker_source ]]; then cp "$out/worker.candidate.cpp" "$worker_source"; fi
  if [[ $variant == adjacency ]]; then cp "$out/header.candidate.h" "$header"; fi
  if [[ -n ${HW2_DRT_OFFLINE_TREE:-} ]]; then
    [[ "$HW2_DRT_OFFLINE_TREE/openroad" -ef "$HW2_OPENROAD_SOURCE" ]]
    bash scripts/build_drt_offline.sh "$HW2_DRT_OFFLINE_TREE" "${opts[@]}" 9>&- > "$out/build-$variant.log" 2>&1
  else
    bash scripts/build_openroad.sh "${common[@]}" "${opts[@]}" 9>&- > "$out/build-$variant.log" 2>&1
  fi
  cp -L "$HW2_OPENROAD_SOURCE/bazel-bin/openroad" "$out/$variant"
  if [[ $variant != generic && -n $candidate_patch ]]; then cmp "$out/maze.candidate.cpp" "$src"; else sha256sum -c "$out/maze.sha256"; fi
done
if cmp -s "$out/generic" "$out/$experiment"; then echo 'identical binaries' >&2; exit 1; fi
cp results/drt-full-fused-three-new-20261206-221305/optimized.env "$out/fused.env"
set -a
source "$out/fused.env"
set +a
export ENABLE_GPU=0 OMP_DYNAMIC=FALSE HW2_DRT_PROFILE=1
for stage in initial repair; do
  snap=results/drt-worker-ablation-20261205-100326/snapshot
  if [[ $stage == repair ]]; then snap=results/drt-first-repair-capture-20261205-120354/snapshot; fi
  export HW2_WORKER_DUMP="$PWD/$snap/dump"
  HW2_WORKER_NAME=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["worker"])' "$snap/snapshot.json")
  export HW2_WORKER_NAME
  for spec in generic-quality "$experiment-quality" generic-A1 "$experiment-B1" "$experiment-B2" generic-A2; do
    variant=${spec%-*}
    base="$out/$stage-$spec"
    echo "$stage $spec" > "$out/state"
    export HW2_WORKER_DRC="$base.drc" HW2_DRT_TRACE_PATHS=0
    if [[ $spec == *quality ]]; then export HW2_DRT_TRACE_PATHS=1; fi
    export HW2_DRT_VERIFY_TARGET_GEOMETRY=0
    if [[ $experiment == axis* && $spec == "$experiment-quality" ]]; then export HW2_DRT_VERIFY_TARGET_GEOMETRY=1; fi
    python3 scripts/time_command.py "$base.kv" "$base.log" -- "$out/$variant" -exit -no_init "$snap/replay.tcl"
    grep -F 'End number of markers ' "$base.log" > "$base.markers"
    grep '^HW2_DRT_WORKER ' "$base.log" > "$base.profile"
    if [[ $spec == *quality ]]; then
      grep '^HW2_MAZE_TRACE ' "$base.log" > "$base.paths"
      if [[ $experiment == batch_tail ]]; then
        # Dropping a dead expansion changes the work counter. Keep found,
        # point count and complete path hash for every ordered search.
        sed -E 's/ expanded=[0-9]+//' "$base.paths" > "$base.routes"
        cmp "$out/$stage-generic-quality.routes" "$base.routes"
      else
        cmp "$out/$stage-generic-quality.paths" "$base.paths"
      fi
    fi
    cmp "$out/$stage-generic-quality.markers" "$base.markers"
    cmp "$out/$stage-generic-quality.drc" "$base.drc"
  done
done
echo passed > "$out/state"
