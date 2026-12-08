#!/usr/bin/env bash
# Screen maze improvements on the whole first routing round after pin access.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$(pwd)"
binary="$(realpath "${1:?OpenROAD executable}")"
odb="$(realpath "${2:?post-pin-access ODB}")"
flags_file="$(realpath "${3:?existing fusion flags}")"
out="$(realpath -m "${4:?new output directory}")"
test -x "$binary"
test -s "$odb"
flags=()
while IFS= read -r flag; do
    [[ "$flag" =~ ^HW2_DRT_[A-Z_]+=[0-9]+$ ]]
    flags+=("$flag")
done < "$flags_file"
test "${#flags[@]}" -gt 0

mkdir "$out"
trap 'status=$?; printf "%s\n" "$status" > "$out/run.exit"' EXIT
printf 'waiting_for_h20\n' > "$out/state.txt"
exec 9>"$root/results/course-rerun.lock"
flock -x 9
sha256sum "$binary" "$odb" "$flags_file" > "$out/input.sha256"
cp "$flags_file" "$out/reference.env"
printf '%s\n' HW2_DRT_TARGET_GEOMETRY=1 HW2_DRT_COMPACT_CHILD=1 > "$out/optimized.delta"

cat > "$out/route.tcl" <<'TCL'
read_db $::env(HW2_DRT_ODB)
set_thread_count 2
set output $::env(HW2_DRT_OUTPUT)
set start [clock microseconds]
detailed_route -no_pin_access -droute_end_iter 0 -output_drc $output/route.drc.rpt -verbose 1
puts "HW2_ROUND0_US=[expr {[clock microseconds] - $start}]"
puts "HW2_ROUND0_DRVS=[detailed_route_num_drvs]"
write_def $output/route.def
TCL

run_case() {
    local variant="$1" geometry="$2" compact_child="$3"
    local result="$out/$variant"
    mkdir "$result"
    printf '%s\n' "$variant" > "$out/state.txt"
    python3 scripts/time_command.py "$result/time.kv" "$result/stage.log" -- \
        env -u LD_PRELOAD -u MALLOC_CONF ENABLE_GPU=0 OMP_DYNAMIC=FALSE \
        HW2_DRT_ODB="$odb" HW2_DRT_OUTPUT="$result" \
        HW2_DRT_HEURISTIC_NUMERATOR=2 HW2_DRT_FRONTIER_SLACK=0 \
        HW2_DRT_TRACE_PATHS=0 HW2_DRT_PROFILE=0 HW2_DRT_VERIFY_TARGET_GEOMETRY=0 \
        "${flags[@]}" HW2_DRT_TARGET_GEOMETRY="$geometry" \
        HW2_DRT_COMPACT_CHILD="$compact_child" "$binary" -exit -no_init "$out/route.tcl"
    grep -E '^HW2_ROUND0_(US|DRVS)=' "$result/stage.log" > "$result/route.kv"
    test -s "$result/route.def"
    test -f "$result/route.drc.rpt"
}

run_case reference 0 0
run_case optimized 1 1
for output in route.def route.drc.rpt; do
    cmp "$out/reference/$output" "$out/optimized/$output"
done
python3 - "$out" <<'PY'
import json
from pathlib import Path
import sys

out = Path(sys.argv[1])
cases = {}
for variant in ('reference', 'optimized'):
    path = out / variant / 'route.kv'
    values = dict(line.split('=', 1) for line in path.read_text().splitlines())
    cases[variant] = {'elapsed_s': int(values['HW2_ROUND0_US']) / 1e6,
                      'drv': int(values['HW2_ROUND0_DRVS'])}
base, new = cases['reference'], cases['optimized']
assert min(base['elapsed_s'], new['elapsed_s']) > 0 and base['drv'] == new['drv']
report = {'scope': 'whole first routing iteration, pin access excluded',
          'cases': cases, 'speedup': base['elapsed_s'] / new['elapsed_s'],
          'identical_def': True, 'identical_drc': True}
(out / 'comparison.json').write_text(json.dumps(report, indent=2) + '\n')
PY
printf 'finished\n' > "$out/state.txt"
