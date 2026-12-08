
set -euo pipefail
out="$1"
previous="$2"
trap 'ret=$?; printf "%s\n" "$ret" > "$out/run.exit"' EXIT
printf 'waiting_for_expansion_ablation\n' > "$out/state.txt"
deadline=$((SECONDS + 1900))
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
tar -xzf /tmp/hw2-drt-compact-memo.tgz -C "$out"
cp "$previous/selection.json" "$out/prior-selection.json"
HW2_DRT_LAYOUT_FLAGS="$(python3 - "$previous/selection.json" <<'PY'
import json,sys
options=set(json.load(open(sys.argv[1]))["flags"])
names=("COMPACT_WAVEFRONT", "SHARED_PARENT_COMMIT", "REUSE_EDGE_VIEW", "DIRECT_FRONTIER")
print(" ".join(str(int(f"HW2_DRT_{n}=1" in options)) for n in names))
PY
)"
export HW2_DRT_LAYOUT_FLAGS
cp "$out/scripts/run_drt_memo_ablation.sh" scripts/run_drt_layout_ablation.sh
exec 9>results/course-rerun.lock
flock -x 9
printf 'incremental_build\n' > "$out/state.txt"
printf '%s\n' "63dd279d13d6bb1a5b40f47f0d5625015d57e1575853a1b93d65e2fb6f658646  $src/src/drt/src/dr/FlexGridGraph_maze.cpp" | sha256sum -c -
patch_file="$out/patches/drt-compact-memo.patch"
patch --dry-run --batch --forward -d "$src" -p1 < "$patch_file"
patch --batch --forward -d "$src" -p1 < "$patch_file"
HW2_OPENROAD_SOURCE="$src" bash scripts/build_openroad.sh --features=-thin_lto \
  --remote_cache=https://bazel.precisioninno.com --remote_proxy=unix:/tmp/hw2-bazel-cache.sock \
  --remote_upload_local_results=false --remote_verify_downloads=true --remote_max_connections=8 \
  --remote_timeout=15s --remote_retries=1 9>&- > "$out/build.log" 2>&1
cp -L "$src/bazel-bin/openroad" "$out/openroad-drt-layout"
flock -u 9
exec 9>&-
export HW2_DRT_LAYOUT_ABLATION=1
printf 'running_initial_worker\n' > "$out/state.txt"
bash scripts/run_drt_layout_ablation.sh "$out/openroad-drt-layout" "$first" "$out/initial"
printf 'running_repair_worker\n' > "$out/state.txt"
bash scripts/run_drt_layout_ablation.sh "$out/openroad-drt-layout" "$repair" "$out/repair"
for workload in initial repair; do
  python3 "$out/scripts/summarize_drt_worker.py" "$out/$workload" > "$out/$workload.json"
done
python3 "$out/scripts/select_drt_fusion.py" "$out/initial" "$out/repair" > "$out/selection.json"
printf 'finished\n' > "$out/state.txt"
