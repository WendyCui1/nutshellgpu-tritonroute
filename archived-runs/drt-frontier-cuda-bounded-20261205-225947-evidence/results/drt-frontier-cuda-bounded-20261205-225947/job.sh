set -euo pipefail
out="$1"
prior="$2"
trap 'status=$?; printf "%s\n" "$status" > "$out/run.exit"' EXIT
exec 9>results/course-rerun.lock
flock -x 9
printf 'building_cuda_replay\n' > "$out/state.txt"
/usr/local/cuda/bin/nvcc -std=c++17 -O3 -arch=sm_90 -Xcompiler=-pthread \
 "$out/tools/drt_frontier_replay.cu" -o "$out/frontier_replay" > "$out/build.log" 2>&1
printf 'running_cuda_replay\n' > "$out/state.txt"
timeout 480 "$out/frontier_replay" "$prior/queue/initial.queue" "$prior/queue/repair.queue" > "$out/replay.log" 2>&1
printf 'finished\n' > "$out/state.txt"
