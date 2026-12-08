#!/usr/bin/env bash
# Continue only this task's source build, then run integration checks serially.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
: "${HW2_OPENROAD_SOURCE:?set the isolated source directory}"
state="$root/results/integration-state.txt"
finish() {
  code=$?
  printf '%s\n' "$code" > results/integration.exit
  if (( code != 0 )); then printf 'failed (exit %s); see integration.log\n' "$code" > "$state"; fi
}
trap finish EXIT
printf 'waiting for CPU source build\n' > "$state"
while [[ ! -f results/build-cpu.exit ]]; do
  pid="$(cat results/build-cpu.pid)"
  kill -0 "$pid" || { echo 'CPU build exited without a completion record' >&2; exit 1; }
  sleep 20
done
[[ "$(cat results/build-cpu.exit)" == 0 ]]
printf 'building CUDA-enabled OpenROAD\n' > "$state"
bash scripts/build_gpu_openroad.sh \
  --remote_cache=https://bazel.precisioninno.com \
  --remote_proxy=unix:/tmp/hw2-bazel-cache.sock \
  --remote_upload_local_results=false --remote_verify_downloads=true \
  --remote_max_connections=8 --remote_timeout=15s --remote_retries=1
printf 'checking CUDA implementation\n' > "$state"
bash scripts/build_cuda.sh
HW2_TEST_CUDA=1 python3 -m unittest discover -s tests -v
build/test_hpwl_device
printf 'running paired placement stages\n' > "$state"
python3 scripts/run_placement_pairs.py \
  --course "$root/course" --tool-env "$root/setup/course-env.sh" \
  --openroad "$root/build/openroad-gpu" \
  --floorplan "$root/course/nutshell_profile/work/2_floorplan.odb" \
  --out "$root/results/placement-pairs" --repetitions 3
for design in smoke nutshell; do
  extra=()
  if [[ "$design" == smoke ]]; then extra+=(--smoke); fi
  for mode in cpu custom_gpu; do
    printf 'running %s %s full flow\n' "$design" "$mode" > "$state"
    python3 scripts/run_full_flow.py \
      --course "$root/course" --tool-env "$root/setup/course-env.sh" \
      --openroad "$root/build/openroad-gpu" \
      --out "$root/results/full-$design-$mode" --mode "$mode" "${extra[@]}"
  done
  # Exit 1 may mean a completed comparison rejected quality. Keep its original
  # statuses and require valid JSON, rather than hiding a parsing/program error.
  set +e
  python3 scripts/course_results.py \
    "results/full-$design-cpu/case" "results/full-$design-cpu/full.kv" \
    "results/full-$design-custom_gpu/case" "results/full-$design-custom_gpu/full.kv" \
    > "results/full-$design-comparison.json"
  comparison_status=$?
  set -e
  (( comparison_status <= 1 ))
  python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); assert isinstance(r["comparison"]["quality_pass"], bool)' \
    "results/full-$design-comparison.json"
done
printf 'measurements finished; inspect quality reports before claiming acceleration\n' > "$state"
