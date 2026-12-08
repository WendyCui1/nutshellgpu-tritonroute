#!/usr/bin/env bash
# Compile the opt-in policy offline, then compare its two real workers.
set -euo pipefail
cd "$(dirname "$0")/.."
project=$PWD
tree=$(cat "${1:?prepared directory}/tree")
out=$(realpath -m "${2:?new output directory}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
original=results/drt-capped-guidance-v1/guided.cpp
printf '%s  %s\n' da472a0d189107d05d864d1fb69d3d4b69fd75787f80f10e65e6a24f40718073 "$original" | sha256sum -c -
patch --fuzz=0 --output="$out/online.cpp" "$original" < patches/drt-online-guidance-trigger.patch
cp "$out/online.cpp" "$tree/openroad/src/drt/src/dr/FlexGridGraph_maze.cpp"
echo building > "$out/state"
(
    cd "$tree/openroad"
    bash "$project/scripts/build_drt_offline.sh" "$tree"
    cp -L bazel-bin/openroad "$out/router"
) > "$out/build.log" 2>&1 9>&-
sha256sum "$out"/{online.cpp,router} > "$out/binary.sha256"
for stage in initial repair; do
    for threshold in 0 8192; do
        echo "quality $stage $threshold" > "$out/state"
        python3 scripts/test_drt_online_trigger.py "$out/router" "$out/$stage-$threshold" \
          --stage "$stage" --threshold "$threshold" > "$out/$stage-$threshold.quality.log" 2>&1
    done
done
set -a
source results/drt-full-fused-three-new-20261206-221305/optimized.env
set +a
unset HW2_DRT_USE_POTENTIAL HW2_DRT_POTENTIAL_CALL HW2_DRT_BOUND_DUMP
export ENABLE_GPU=0 OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE
export HW2_DRT_TRACE_PATHS=0 HW2_DRT_PROFILE=1 HW2_DRT_BOUND_BUDGET=2048
for stage in initial repair; do
    snapshot=results/drt-worker-ablation-20261205-100326/snapshot
    if [[ $stage == repair ]]; then snapshot=results/drt-first-repair-capture-20261205-120354/snapshot; fi
    export HW2_WORKER_DUMP="$project/$snapshot/dump"
    HW2_WORKER_NAME=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["worker"])' "$snapshot/snapshot.json")
    export HW2_WORKER_NAME
    for mode in A1 B1 B2 A2; do
        echo "timing $stage $mode" > "$out/state"
        HW2_DRT_GUIDANCE_TRIGGER=0
        if [[ $mode == B* ]]; then HW2_DRT_GUIDANCE_TRIGGER=8192; fi
        export HW2_DRT_GUIDANCE_TRIGGER HW2_WORKER_DRC="$out/$stage-$mode.drc"
        python3 scripts/time_command.py "$out/$stage-$mode.time" "$out/$stage-$mode.log" -- \
          "$out/router" -exit -no_init "$snapshot/replay.tcl"
        cmp "$out/$stage-0/worker.drc" "$HW2_WORKER_DRC"
        grep '^HW2_DRT_WORKER ' "$out/$stage-$mode.log" > "$out/$stage-$mode.profile"
    done
done
echo measured > "$out/state"
