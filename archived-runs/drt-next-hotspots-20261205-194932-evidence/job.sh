
set -euo pipefail
out="$1"
trap 'ret=$?; printf "%s\n" "$ret" > "$out/run.exit"' EXIT
src="$(cat "results/$(cat results/drt-maze-build-current.txt)/source.path")"
first="results/$(cat results/drt-worker-ablation-current.txt)/snapshot"
repair="results/$(cat results/drt-first-repair-capture-current.txt)/snapshot"
test -s "$first/snapshot.json"
test -s "$repair/snapshot.json"
tar -xzf /tmp/hw2-drt-next-hotspots.tgz -C "$out"
cp "$out/scripts/run_drt_memo_ablation.sh" scripts/run_drt_next_hotspots.sh
exec 9>results/course-rerun.lock
flock -x 9
printf 'incremental_build\n' > "$out/state.txt"
printf '%s\n' "03a72c5e73efe755ada4ca8b916e5ccfdb70cfcc591eaa1d8be05793dc8d19b4  $src/src/drt/src/dr/FlexGridGraph_maze.cpp" | sha256sum -c -
patch_file="$out/patches/drt-next-hotspots.patch"
patch --dry-run --batch --forward -d "$src" -p1 < "$patch_file"
patch --batch --forward -d "$src" -p1 < "$patch_file"
printf '%s\n' "87893016431486605fddce33b0000ff96018bd5cb87fddbe60a90171eb464480  $src/src/drt/src/dr/FlexGridGraph_maze.cpp" | sha256sum -c -
HW2_OPENROAD_SOURCE="$src" bash scripts/build_openroad.sh --features=-thin_lto \
  --remote_cache=https://bazel.precisioninno.com --remote_proxy=unix:/tmp/hw2-bazel-cache.sock \
  --remote_upload_local_results=false --remote_verify_downloads=true --remote_max_connections=8 \
  --remote_timeout=15s --remote_retries=1 9>&- > "$out/build.log" 2>&1
cp -L "$src/bazel-bin/openroad" "$out/openroad-drt-next"
flock -u 9
exec 9>&-
export HW2_DRT_DOMINANCE_ABLATION=1
printf 'running_initial_worker\n' > "$out/state.txt"
bash scripts/run_drt_next_hotspots.sh "$out/openroad-drt-next" "$first" "$out/initial"
printf 'running_repair_worker\n' > "$out/state.txt"
bash scripts/run_drt_next_hotspots.sh "$out/openroad-drt-next" "$repair" "$out/repair"
for workload in initial repair; do
  python3 "$out/scripts/summarize_drt_worker.py" "$out/$workload" > "$out/$workload.json"
done
printf 'finished\n' > "$out/state.txt"
