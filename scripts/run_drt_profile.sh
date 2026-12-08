#!/usr/bin/env bash
# Wait for uninstrumented experiments, then profile the first two route iterations.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
out="$(realpath -m "${1:?new result directory}")"
input="$(realpath "${2:?baseline 5_grt.odb}")"
shift 2
test -s "$input"
: "${HW2_OPENROAD_SOURCE:?set isolated OpenROAD source path}"
mkdir "$out"
restore_patch=0
finish() {
    local status=$?
    if [[ "$restore_patch" == 1 ]]; then
        patch -s -R -d "$HW2_OPENROAD_SOURCE" -p1 < patches/drt-worker-profile.patch || status=1
    fi
    printf '%s\n' "$status" > "$out/run.exit"
    exit "$status"
}
trap finish EXIT
printf 'waiting_for_uninstrumented_ablation\n' > "$out/state.txt"
exec 9>"$root/results/course-rerun.lock"
flock -x 9
printf 'building_profile_binary\n' > "$out/state.txt"
patch --dry-run -d "$HW2_OPENROAD_SOURCE" -p1 < patches/drt-worker-profile.patch
patch -s -d "$HW2_OPENROAD_SOURCE" -p1 < patches/drt-worker-profile.patch
restore_patch=1
source setup/gpu-env.sh
# Keep the parent lock while building; Bazel's persistent server must not inherit it.
bash scripts/build_openroad.sh --config=gpu "$@" > "$out/build.log" 2>&1 9>&-
cp -L "$HW2_OPENROAD_SOURCE/bazel-bin/openroad" "$out/openroad-profile"
patch -s -R -d "$HW2_OPENROAD_SOURCE" -p1 < patches/drt-worker-profile.patch
restore_patch=0

source setup/course-env.sh
set -a
source /work/flow/env.config
set +a
export BASELINE_DIR="$out" WORK_DIR="$out/work" CORE_UTIL=30
export FLOW_THREADS=2 ENABLE_GPU=0 HW2_DRT_PROFILE=1 DRT_END_ITER=1
unset HW2_HPWL_SUBGROUP
mkdir "$WORK_DIR"
cp "$input" "$WORK_DIR/5_grt.odb"
sha256sum "$input" "$out/openroad-profile" > "$out/input.sha256"
printf 'profiling_routing_iterations_0_and_1\n' > "$out/state.txt"
python3 scripts/time_command.py "$out/time.kv" "$out/route.log" -- \
    "$out/openroad-profile" -exit -no_init /work/flow/06_detail_route.tcl
awk '
    /^HW2_DRT_WORKER / {
        split($2, iteration, "=")
        i = iteration[2]
        for (k = 3; k <= NF; ++k) {
            split($k, m, "=")
            sum[i, m[1]] += m[2]
        }
        workers[i]++
    }
    END {
        if (length(workers) == 0) exit 1
        print "iteration,workers,route_queue_seconds,maze_seconds,gc_seconds,maze_calls,gc_calls"
        for (i in workers) {
            printf "%d,%d,%.6f,%.6f,%.6f,%.0f,%.0f\n", i, workers[i], \
                sum[i,"total_ns"]/1e9, sum[i,"maze_ns"]/1e9, sum[i,"gc_ns"]/1e9, \
                sum[i,"maze_calls"], sum[i,"gc_calls"]
        }
    }
' "$out/route.log" > "$out/worker_summary.csv"
printf 'finished\n' > "$out/state.txt"
