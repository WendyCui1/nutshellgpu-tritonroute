
set -euo pipefail
out="$1"
previous="$2"
trap 'ret=$?; printf "%s\n" "$ret" > "$out/run.exit"' EXIT
printf 'waiting_for_compact_ablation\n' > "$out/state.txt"
deadline=$((SECONDS + 1500))
while [[ ! -f "$previous/run.exit" ]]; do
  if (( SECONDS >= deadline )) || ! kill -0 "$(cat "$previous/job.pid")"; then
    exit 125
  fi
  sleep 5
done
test "$(cat "$previous/run.exit")" = 0
src="$(cat "results/$(cat results/drt-maze-build-current.txt)/source.path")"
first="results/$(cat results/drt-worker-ablation-current.txt)/snapshot"
repair="results/$(cat results/drt-first-repair-capture-current.txt)/snapshot"
test -s "$first/snapshot.json"
test -s "$repair/snapshot.json"
tar -xzf /tmp/hw2-drt-fuse-expansion.tgz -C "$out"
python3 "$out/scripts/select_drt_fusion.py" "$previous/initial" "$previous/repair" > "$out/prior_selection.json"
HW2_DRT_EXPANSION_COMPACT=0
if grep -q '"selected": "fused_compact_integer"' "$out/prior_selection.json"; then
  HW2_DRT_EXPANSION_COMPACT=1
fi
export HW2_DRT_EXPANSION_COMPACT
cp "$out/scripts/run_drt_memo_ablation.sh" scripts/run_drt_expansion_ablation.sh
exec 9>results/course-rerun.lock
flock -x 9
printf 'incremental_build\n' > "$out/state.txt"
printf '%s\n' "7d3d05ec41e895bece153b0b8c3000c8b3a99c4f58ab447a18e4b800371c88f5  $src/src/drt/src/dr/FlexGridGraph_maze.cpp" \
  "e68217125008c77e68ff5dd4fc730252ee7e88fe069d4959048afa634252303d  $src/src/drt/src/dr/FlexGridGraph.h" | sha256sum -c -
patch_file="$out/patches/drt-fuse-expansion.patch"
patch --dry-run --batch --forward -d "$src" -p1 < "$patch_file"
patch --batch --forward -d "$src" -p1 < "$patch_file"
HW2_OPENROAD_SOURCE="$src" bash scripts/build_openroad.sh --features=-thin_lto \
  --remote_cache=https://bazel.precisioninno.com --remote_proxy=unix:/tmp/hw2-bazel-cache.sock \
  --remote_upload_local_results=false --remote_verify_downloads=true --remote_max_connections=8 \
  --remote_timeout=15s --remote_retries=1 9>&- > "$out/build.log" 2>&1
cp -L "$src/bazel-bin/openroad" "$out/openroad-drt-expansion"
flock -u 9
exec 9>&-
export HW2_DRT_EXPANSION_ABLATION=1
printf 'running_initial_worker\n' > "$out/state.txt"
bash scripts/run_drt_expansion_ablation.sh "$out/openroad-drt-expansion" "$first" "$out/initial"
printf 'running_repair_worker\n' > "$out/state.txt"
bash scripts/run_drt_expansion_ablation.sh "$out/openroad-drt-expansion" "$repair" "$out/repair"
for workload in initial repair; do
  python3 "$out/scripts/summarize_drt_worker.py" "$out/$workload" > "$out/$workload.json"
done
python3 "$out/scripts/select_drt_fusion.py" "$out/initial" "$out/repair" > "$out/selection.json"
printf 'finished\n' > "$out/state.txt"
