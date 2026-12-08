set -euo pipefail
out="$1"
prior="$2"
first="$3"
trap 'ret=$?; printf "%s\n" "$ret" > "$out/run.exit"' EXIT
printf 'waiting_for_first_ablation\n' > "$out/state.txt"
deadline=$((SECONDS + 15000))
while [[ ! -f "$first/run.exit" ]]; do
    if (( SECONDS >= deadline )) || ! kill -0 "$(cat "$first/job.pid")"; then
        exit 125
    fi
    sleep 15
done
test "$(cat "$prior/run.exit")" = 0
test -s "$first/snapshot/snapshot.json"
exec 9>results/course-rerun.lock
flock -x 9
printf 'applying_incremental_patches\n' > "$out/state.txt"
export HW2_OPENROAD_SOURCE
HW2_OPENROAD_SOURCE="$(cat "$prior/source.path")"
for patch_name in edge-loads gc-corner-index prev-storage worker-profile; do
    path="setup/drt-next/drt-$patch_name.patch"
    patch --dry-run --batch --forward -d "$HW2_OPENROAD_SOURCE" -p1 < "$path"
    patch --batch --forward -d "$HW2_OPENROAD_SOURCE" -p1 < "$path"
    sha256sum "$path" >> "$out/patches.sha256"
done
printf 'incremental_build\n' > "$out/state.txt"
bash scripts/build_openroad.sh --features=-thin_lto \
    --remote_cache=https://bazel.precisioninno.com \
    --remote_proxy=unix:/tmp/hw2-bazel-cache.sock \
    --remote_upload_local_results=false --remote_verify_downloads=true \
    --remote_max_connections=8 --remote_timeout=15s --remote_retries=1 \
    :openroad 9>&- > "$out/build.log" 2>&1
cp -L "$HW2_OPENROAD_SOURCE/bazel-bin/openroad" "$out/openroad-drt-exact"
flock -u 9
exec 9>&-
printf 'running_worker_ablations\n' > "$out/state.txt"
bash scripts/run_drt_extended_ablation.sh "$out/openroad-drt-exact" "$first/snapshot" "$out/ablation"
printf 'finished\n' > "$out/state.txt"
