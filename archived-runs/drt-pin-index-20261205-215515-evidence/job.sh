set -euo pipefail
out="$1"
full="$2"
prior="$3"
latest="$4"
trap 'status=$?; printf "%s\n" "$status" > "$out/run.exit"' EXIT
printf 'waiting_for_other_measured_runs\n' > "$out/state.txt"
deadline=$((SECONDS + 9800))
while [[ ! -f "$prior/run.exit" ]]; do
  if (( SECONDS >= deadline )) || ! kill -0 "$(cat "$prior/job.pid")"; then
    exit 125
  fi
  sleep 30
done
test "$(cat "$full/run.exit")" = 0
read -r checksum odb < <(sed -n '2p' "$full/paired/input.sha256")
printf '%s  %s\n' "$checksum" "$odb" | sha256sum -c -
printf 'running_independent_pin_access\n' > "$out/state.txt"
bash scripts/run_drt_pin_index_pair.sh "$latest/openroad-drt-layout" "$odb" "$out/paired"
printf 'finished\n' > "$out/state.txt"
