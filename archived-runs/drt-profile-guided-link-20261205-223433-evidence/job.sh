
set -euo pipefail
out="$1"
prior="$2"
pin="$3"
trap 'status=$?; printf "%s\n" "$status" > "$out/run.exit"' EXIT
printf 'waiting_for_pin_ablation\n' > "$out/state.txt"
deadline=$((SECONDS + 950))
while [[ ! -f "$pin/run.exit" ]]; do
  if (( SECONDS >= deadline )) || ! kill -0 "$(cat "$pin/job.pid")"; then exit 125; fi
  sleep 5
done
export HW2_OPENROAD_SOURCE
HW2_OPENROAD_SOURCE="$(cat "results/$(cat results/drt-maze-build-current.txt)/source.path")"
realroot="$(readlink -f "$HW2_OPENROAD_SOURCE/bazel-openroad")"
profdata="$realroot/external/llvm++llvm_toolchain_minimal+llvm-toolchain-minimal-linux-amd64/bin/llvm-profdata"
first="results/$(cat results/drt-worker-ablation-current.txt)/snapshot"
repair="results/$(cat results/drt-first-repair-capture-current.txt)/snapshot"
printf 'running_holdout_pgo\n' > "$out/state.txt"
bash scripts/run_drt_pgo_ablation.sh "$prior/openroad-drt-strides" "$first" "$repair" \
    "$prior/selection.json" "$profdata" "$out/holdout" --features=-thin_lto \
    --remote_cache=https://bazel.precisioninno.com --remote_proxy=unix:/tmp/hw2-bazel-cache.sock \
    --remote_upload_local_results=false --remote_verify_downloads=true --remote_max_connections=8 \
    --remote_timeout=15s --remote_retries=1
printf 'finished\n' > "$out/state.txt"
