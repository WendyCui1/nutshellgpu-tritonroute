#!/usr/bin/env bash
# Isolate the fixed polygon corner index in pin access.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
binary="$(realpath "${1:?experiment OpenROAD binary}")"
odb="$(realpath "${2:?global-routing ODB before pin access}")"
out="$(realpath -m "${3:?new evidence directory}")"
test -s "$odb"
test -x "$binary"
mkdir "$out"
trap 'status=$?; printf "%s\n" "$status" > "$out/run.exit"' EXIT
exec 9>"$root/results/course-rerun.lock"
flock -x 9
sha256sum "$binary" "$odb" > "$out/input.sha256"
export HW2_DRT_INPUT="$odb" ENABLE_GPU=0 OMP_DYNAMIC=FALSE
cat > "$out/pin.tcl" <<'TCL'
read_db $::env(HW2_DRT_INPUT)
set_thread_count 2
set start [clock microseconds]
pin_access -verbose 1
puts "HW2_PIN_ACCESS_US=[expr {[clock microseconds] - $start}]"
write_db $::env(HW2_DRT_PIN_OUTPUT)
TCL

run_case() {
    local name="$1" index="$2"
    printf '%s\n' "$name" > "$out/state.txt"
    python3 scripts/time_command.py "$out/$name.kv" "$out/$name.log" -- \
        env -u LD_PRELOAD -u MALLOC_CONF \
        HW2_DRT_FIXED_CORNER_INDEX="$index" HW2_DRT_PIN_OUTPUT="$out/$name.odb" \
        "$binary" -exit -no_init "$out/pin.tcl"
    grep -E '^#(stdCell|macro|instTerm|scanned|unique)' "$out/$name.log" > "$out/$name.counts"
    grep -E '^HW2_PIN_ACCESS_US=[1-9][0-9]+$' "$out/$name.log" > "$out/$name.pin.kv"
    cmp "$out/baseline_a.counts" "$out/$name.counts"
    cmp "$out/baseline_a.odb" "$out/$name.odb"
}

run_case baseline_a 0
run_case corner_a 1
run_case corner_b 1
run_case baseline_b 0
python3 - "$out" <<'PY'
import json
import statistics
import sys
from pathlib import Path

out = Path(sys.argv[1])
times = {}
for label in ('baseline', 'corner'):
    times[label] = [int((out / f'{label}_{suffix}.pin.kv').read_text().split('=')[1]) / 1e6
                    for suffix in ('a', 'b')]
report = {'scope': 'pin_access only', 'times_s': times,
          'speedup': statistics.mean(times['baseline']) / statistics.mean(times['corner']),
          'same_pin_counts': True, 'identical_pin_access_odb': True}
(out / 'comparison.json').write_text(json.dumps(report, indent=2) + '\n')
PY
printf 'finished\n' > "$out/state.txt"
