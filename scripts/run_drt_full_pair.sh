#!/usr/bin/env bash
# Compare only TritonRoute, starting from the same original global-route ODB.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
binary="$(realpath "${1:?experiment OpenROAD binary}")"
odb="$(realpath "${2:?global-route ODB before pin access}")"
out="$(realpath -m "${3:?new evidence directory}")"
shift 3
test -x "$binary"
test -s "$odb"
(( $# > 0 )) || { echo 'Specify at least one experimental flag' >&2; exit 2; }
for option in "$@"; do
    case "$option" in
        HW2_DRT_EARLY_TAIL_REJECTION=1|HW2_DRT_GROUP_EDGE_LOADS=1|\
        HW2_DRT_FIXED_CORNER_INDEX=1|HW2_DRT_PREDECESSOR_STORAGE=[12]|\
        HW2_DRT_FRONTIER_SLACK=[1234]|HW2_DRT_WAVEFRONT_MEMO=[12345]|\
        HW2_DRT_BUCKET_QUEUE=[123]|HW2_DRT_EDGE_MEMO=[12]|\
        HW2_DRT_BUCKET_STALE=1|HW2_DRT_INDEXED_NEIGHBORS=1|\
        HW2_DRT_STATE_DOMINANCE=[12]|HW2_DRT_INTEGER_TRACEBACK=1|\
        HW2_DRT_COMPACT_WAVEFRONT=1|HW2_DRT_SHARED_PARENT_COMMIT=1|HW2_DRT_REUSE_EDGE_VIEW=1|\
        HW2_DRT_DIRECT_FRONTIER=1|HW2_DRT_COMPACT_MEMO=1|HW2_DRT_PLANAR_STRIDES=1|\
        HW2_DRT_TARGET_GEOMETRY=1|HW2_DRT_COMPACT_CHILD=1|HW2_DRT_EXACT_COST_PAGE=1) ;;
        *) echo "Unsupported option for an exact-routing comparison: $option" >&2; exit 2 ;;
    esac
done

mkdir "$out"
trap 'rc=$?; printf "%s\n" "$rc" > "$out/run.exit"' EXIT
printf 'waiting_for_h20\n' > "$out/state.txt"
exec 9>"$root/results/course-rerun.lock"
flock -x 9
sha256sum "$binary" "$odb" > "$out/input.sha256"
printf '%s\n' "$@" > "$out/optimized.env"
common_flags=()
optimized_flags=()
for option in "$@"; do
    case "$option" in
        HW2_DRT_TARGET_GEOMETRY=1|HW2_DRT_COMPACT_CHILD=1|HW2_DRT_EXACT_COST_PAGE=1)
            optimized_flags+=("$option")
            ;;
        *)
            common_flags+=("$option")
            optimized_flags+=("$option")
            ;;
    esac
done
export HW2_DRT_ODB="$odb"
cat > "$out/route.tcl" <<'TCL'
read_db $::env(HW2_DRT_ODB)
set_thread_count 2
set result $::env(HW2_DRT_OUTPUT)
set start [clock microseconds]
detailed_route -output_drc $result/route.drc.rpt -verbose 1
puts "HW2_DETAILED_ROUTE_US=[expr {[clock microseconds] - $start}]"
puts "HW2_ROUTE_MARKERS=[detailed_route_num_drvs]"
puts "HW2_DESIGN_IS_ROUTED=[design_is_routed -verbose]"
write_db $result/6_route.odb
write_def $result/route.def
TCL

run_case() {
    local variant="$1"
    shift
    local result="$out/$variant"
    mkdir "$result"
    printf '%s\n' "$variant" > "$out/state.txt"
    python3 scripts/time_command.py "$result/time.kv" "$result/stage.log" -- \
       env -u LD_PRELOAD -u MALLOC_CONF ENABLE_GPU=0 OMP_DYNAMIC=FALSE \
       HW2_DRT_HEURISTIC_NUMERATOR=2 HW2_DRT_FRONTIER_SLACK=0 \
       HW2_DRT_TRACE_PATHS=0 HW2_DRT_PROFILE=0 \
       HW2_DRT_WAVEFRONT_MEMO=0 HW2_DRT_BUCKET_QUEUE=0 HW2_DRT_EDGE_MEMO=0 \
       HW2_DRT_BUCKET_STALE=0 HW2_DRT_INDEXED_NEIGHBORS=0 \
       HW2_DRT_STATE_DOMINANCE=0 HW2_DRT_INTEGER_TRACEBACK=0 HW2_DRT_COMPACT_WAVEFRONT=0 \
       HW2_DRT_SHARED_PARENT_COMMIT=0 HW2_DRT_REUSE_EDGE_VIEW=0 \
       HW2_DRT_DIRECT_FRONTIER=0 HW2_DRT_COMPACT_MEMO=0 HW2_DRT_PLANAR_STRIDES=0 \
       HW2_DRT_EARLY_TAIL_REJECTION=0 HW2_DRT_GROUP_EDGE_LOADS=0 \
       HW2_DRT_FIXED_CORNER_INDEX=0 HW2_DRT_PREDECESSOR_STORAGE=0 \
       HW2_DRT_TARGET_GEOMETRY=0 HW2_DRT_COMPACT_CHILD=0 HW2_DRT_EXACT_COST_PAGE=0 \
       HW2_DRT_OUTPUT="$result" "$@" "$binary" -exit -no_init "$out/route.tcl"
    grep -E '^HW2_(DETAILED_ROUTE_US|ROUTE_MARKERS|DESIGN_IS_ROUTED)=' \
        "$result/stage.log" > "$result/route.kv"
    test -s "$result/route.def"
}

run_case baseline "${common_flags[@]}"
run_case optimized "${optimized_flags[@]}"
python3 - "$out" <<'PY'
import filecmp
import json
import sys
from pathlib import Path

out = Path(sys.argv[1])
cases = {}
for name in ('baseline', 'optimized'):
    entries = dict(line.split('=', 1) for line in (out / name / 'route.kv').read_text().splitlines())
    wall = dict(line.split('=', 1) for line in (out / name / 'time.kv').read_text().splitlines())
    cases[name] = {
        'detailed_route_s': int(entries['HW2_DETAILED_ROUTE_US']) / 1e6,
        'process_s': float(wall['elapsed_s']),
        'peak_rss_kb': int(wall['rss_kb']),
        'drv': int(entries['HW2_ROUTE_MARKERS']),
        'routed': entries['HW2_DESIGN_IS_ROUTED'] in ('1', 'true'),
    }

comparison = {key: filecmp.cmp(out / 'baseline' / key, out / 'optimized' / key, shallow=False)
              for key in ('route.def', 'route.drc.rpt')}
quality = all(comparison.values()) and all(c['routed'] and c['drv'] == 0 for c in cases.values())
speedup = cases['baseline']['detailed_route_s'] / cases['optimized']['detailed_route_s']
report = {'cases': cases, 'identical': comparison, 'quality_gate_passed': quality,
          'speedup': speedup, 'target_met': quality and speedup > 3.0}
(out / 'comparison.json').write_text(json.dumps(report, indent=2) + '\n')
if not quality:
    raise SystemExit('TritonRoute output does not pass the exact-routing quality gate')
PY
printf 'finished\n' > "$out/state.txt"
