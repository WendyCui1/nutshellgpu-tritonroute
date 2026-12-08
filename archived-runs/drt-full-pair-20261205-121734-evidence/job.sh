set -euo pipefail
out="$1"
tuning="$2"
grt="$3"
trap 'ret=$?; printf "%s\n" "$ret" > "$out/run.exit"' EXIT
printf 'waiting_for_worker_fusion_results\n' > "$out/state.txt"
deadline=$((SECONDS + 8100))
while [[ ! -f "$tuning/run.exit" ]]; do
    if (( SECONDS >= deadline )) || ! kill -0 "$(cat "$tuning/job.pid")"; then
        exit 125
    fi
    sleep 20
done
test "$(cat "$tuning/run.exit")" = 0
groups=("$tuning/initial")
if [[ -s "$tuning/repair/run.exit" && "$(cat "$tuning/repair/run.exit")" == 0 ]]; then
    groups+=("$tuning/repair")
fi
python3 scripts/select_drt_fusion.py "${groups[@]}" > "$out/selection.json"
python3 - "$out/selection.json" <<'PY' > "$out/selected-flags.txt"
import json,sys
document=json.load(open(sys.argv[1]))
selected=document['comparisons'][document['selected']]
if selected['mean_ratio'] <= 1:
    raise SystemExit('All measured worker routing-loop variants were slower')
print('\n'.join(document['flags']))
PY
mapfile -t options < "$out/selected-flags.txt"
printf 'running_only_detailed_route\n' > "$out/state.txt"
bash scripts/run_drt_full_pair.sh "$tuning/openroad-drt-tuned" "$grt" "$out/paired" "${options[@]}"
printf 'finished\n' > "$out/state.txt"
