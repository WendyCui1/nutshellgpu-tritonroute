
set -euo pipefail
out="$1"
full="$2"
pgo="$3"
prior="$4"
trap 'status=$?; printf "%s\n" "$status" > "$out/run.exit"' EXIT
printf 'waiting_for_h20\n' > "$out/state.txt"
deadline=$((SECONDS + 11200))
while [[ ! -f "$pgo/run.exit" ]]; do
  if (( SECONDS >= deadline )) || ! kill -0 "$(cat "$pgo/job.pid")"; then
    exit 125
  fi
  sleep 30
done
test "$(cat "$full/run.exit")" = 0
test "$(cat "$prior/run.exit")" = 0
if python3 - "$full/paired/comparison.json" <<'PY'
import json,sys
raise SystemExit(not json.load(open(sys.argv[1]))["target_met"])
PY
then
  printf 'full_pair_already_met_target\n' > "$out/state.txt"
  exit
fi
src="$(cat "results/$(cat results/drt-maze-build-current.txt)/source.path")"
first="results/$(cat results/drt-worker-ablation-current.txt)/snapshot"
repair="results/$(cat results/drt-first-repair-capture-current.txt)/snapshot"
tar -xzf /tmp/hw2-drt-planar-strides.tgz -C "$out"
HW2_DRT_STRIDE_FLAGS="$(python3 - "$prior/selection.json" <<'PY'
import json,sys
options=set(json.load(open(sys.argv[1]))["flags"])
names=("COMPACT_WAVEFRONT","SHARED_PARENT_COMMIT","REUSE_EDGE_VIEW","DIRECT_FRONTIER","COMPACT_MEMO")
if "HW2_DRT_REUSE_EDGE_VIEW=1" not in options:
    raise SystemExit("the measured prior must use edge views")
print(" ".join(str(int(f"HW2_DRT_{n}=1" in options)) for n in names))
PY
)"
export HW2_DRT_STRIDE_FLAGS
cp "$out/scripts/run_drt_memo_ablation.sh" scripts/run_drt_stride_ablation.sh
exec 9>results/course-rerun.lock
flock -x 9
printf 'incremental_build\n' > "$out/state.txt"
printf '%s\n' "06edbfb1ed26f203153ac7f95f30d59cdd553bdacf3a7ea445f7c8f6da79434a  $src/src/drt/src/dr/FlexGridGraph_maze.cpp" | sha256sum -c -
patch_file="$out/patches/drt-planar-strides.patch"
patch --dry-run --batch --forward -d "$src" -p1 < "$patch_file"
patch --batch --forward -d "$src" -p1 < "$patch_file"
HW2_OPENROAD_SOURCE="$src" bash scripts/build_openroad.sh --features=-thin_lto \
  --remote_cache=https://bazel.precisioninno.com --remote_proxy=unix:/tmp/hw2-bazel-cache.sock \
  --remote_upload_local_results=false --remote_verify_downloads=true --remote_max_connections=8 \
  --remote_timeout=15s --remote_retries=1 9>&- > "$out/build.log" 2>&1
cp -L "$src/bazel-bin/openroad" "$out/openroad-drt-strides"
flock -u 9
exec 9>&-
export HW2_DRT_STRIDE_ABLATION=1
printf 'running_initial_worker\n' > "$out/state.txt"
bash scripts/run_drt_stride_ablation.sh "$out/openroad-drt-strides" "$first" "$out/initial"
printf 'running_repair_worker\n' > "$out/state.txt"
bash scripts/run_drt_stride_ablation.sh "$out/openroad-drt-strides" "$repair" "$out/repair"
for workload in initial repair; do
  python3 "$out/scripts/summarize_drt_worker.py" "$out/$workload" > "$out/$workload.json"
done
python3 "$out/scripts/select_drt_fusion.py" "$out/initial" "$out/repair" > "$out/selection.json"
printf 'finished\n' > "$out/state.txt"
