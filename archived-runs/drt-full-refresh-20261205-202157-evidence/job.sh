
set -euo pipefail
out="$1"
latest="$2"
fallback="$3"
compact="$4"
gold="results/$(cat results/drt-full-pair-current.txt)"
trap 'ret=$?; printf "%s\n" "$ret" > "$out/run.exit"' EXIT
printf 'waiting_for_worker_selection\n' > "$out/state.txt"
deadline=$((SECONDS + 2600))
while [[ ! -f "$latest/run.exit" ]]; do
  if (( SECONDS >= deadline )) || ! kill -0 "$(cat "$latest/job.pid")"; then
    exit 125
  fi
  sleep 10
done
test -s "$latest/scripts/run_drt_full_pair.sh" || {
  mkdir -p "$out/runner"
  tar -xzf /tmp/hw2-drt-compact-memo.tgz -C "$out/runner" scripts/run_drt_full_pair.sh scripts/select_drt_fusion.py scripts/summarize_drt_worker.py
}
runner="$latest/scripts/run_drt_full_pair.sh"
if [[ ! -f "$runner" ]]; then runner="$out/runner/scripts/run_drt_full_pair.sh"; fi
cp "$runner" scripts/run_drt_full_refresh.sh
if [[ "$(cat "$latest/run.exit")" == 0 ]]; then
  binary="$latest/openroad-drt-layout"
  cp "$latest/selection.json" "$out/selection.json"
elif [[ "$(cat "$fallback/run.exit")" == 0 ]]; then
  binary="$fallback/openroad-drt-expansion"
  cp "$fallback/selection.json" "$out/selection.json"
else
  test "$(cat "$compact/run.exit")" = 0
  binary="$compact/openroad-drt-compact"
  python3 "$out/runner/scripts/select_drt_fusion.py" "$compact/initial" "$compact/repair" > "$out/selection.json"
fi
test -x "$binary"
read -r odb_digest odb < <(sed -n '2p' "$gold/paired/input.sha256")
printf '%s  %s\n' "$odb_digest" "$odb" | sha256sum -c -
python3 -c 'import json,sys; print("\n".join(json.load(open(sys.argv[1]))["flags"]))' "$out/selection.json" > "$out/selected-flags.txt"
mapfile -t flags < "$out/selected-flags.txt"
printf 'running_paired_detailed_route\n' > "$out/state.txt"
bash scripts/run_drt_full_refresh.sh "$binary" "$odb" "$out/paired" "${flags[@]}"
sha256sum "$out"/paired/{baseline,optimized}/route.{def,drc.rpt} > "$out/output.sha256"
printf 'finished\n' > "$out/state.txt"
