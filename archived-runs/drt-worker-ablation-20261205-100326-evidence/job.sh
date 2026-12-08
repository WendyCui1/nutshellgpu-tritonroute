set -euo pipefail
d="$HW2_DRT_TEST"
trap 'echo $? > "$d/run.exit"' EXIT
echo waiting_for_new_binary > "$d/state.txt"
deadline=$((SECONDS+14400))
while [[ ! -f "$HW2_DRT_BUILD/run.exit" ]]; do
    (( SECONDS < deadline )) || exit 124
    kill -0 "$(cat "$HW2_DRT_BUILD.pid")" || exit 125
    sleep 10
done
test "$(cat "$HW2_DRT_BUILD/run.exit")" = 0
echo capturing_real_worker > "$d/state.txt"
flock -x results/course-rerun.lock \
    python3 setup/drt-next/capture_drt_worker.py build/openroad-gpu "$HW2_DRT_PIN" "$d/snapshot" 300001 300001
echo running_same_worker_ablation > "$d/state.txt"
bash setup/run_drt_worker_ablation.sh "$HW2_DRT_BUILD/openroad-drt" "$d/snapshot" "$d/ablation"
echo finished > "$d/state.txt"
