#!/usr/bin/env bash
# One detailed_route run from the original pre-pin-access database. Validate the
# result against the archived full reference; cross-host times are not a pair.
set -euo pipefail
cd "$(dirname "$0")/.."
round=${2:-results/drt-axis-native-round0-v1}
worker=${3:-results/drt-axis-native-formal-v1}
variant=${4:-axis_native}
ref=results/drt-full-fused-three-new-20261206-221305
out=$(realpath -m "${1:?new output directory}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
test "$(cat "$round/state")" = passed
test "$(cat "$worker/state")" = passed
sha256sum -c "$ref/input.sha256" > "$out/reference-inputs.log"
cmp "$worker/fused.env" "$ref/optimized.env"
cp "$ref/optimized.env" "$out/settings.env"
cp "$ref/route.tcl" "$out/route.tcl"
binary=$(realpath "$worker/$variant")
sha256sum "$binary" > "$out/binary.sha256"
sha256sum -c "$round/inputs.sha256" >> "$out/reference-inputs.log"
python3 - "$round" "$out/binary.sha256" <<'PY'
import json, sys
from pathlib import Path
round_dir = Path(sys.argv[1])
report = json.loads((round_dir/'comparison.json').read_text())
digest = Path(sys.argv[2]).read_text().split()[0]
inputs = (round_dir/'inputs.sha256').read_text().splitlines()
# run_drt_binary_round_pair.sh records the baseline, candidate, then ODB.
if len(inputs) != 3 or inputs[1].split()[0] != digest:
    raise SystemExit('candidate differs from the binary used for the round comparison')
if not (report['identical_def'] and report['identical_drc'] and report['speedup'] > 1):
    raise SystemExit('no validated improvement on first round')
PY
export HW2_DRT_ODB="$PWD/results/course-rerun-20261204-114145/cpu/work/5_grt.odb"
export HW2_DRT_OUTPUT="$out" ENABLE_GPU=0 OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE
export HW2_DRT_HEURISTIC_NUMERATOR=2 HW2_DRT_FRONTIER_SLACK=0 HW2_DRT_TRACE_PATHS=0 HW2_DRT_PROFILE=0
set -a
source "$out/settings.env"
set +a
hostname > "$out/host"
lscpu > "$out/cpu.txt"
cat /sys/fs/cgroup/{cpu.max,memory.max} > "$out/quota"
echo routing > "$out/state"
ulimit -v 9437184
env -u LD_PRELOAD -u MALLOC_CONF python3 scripts/time_command.py "$out/time.kv" "$out/stage.log" -- "$binary" -exit -no_init "$out/route.tcl"
cmp "$ref/optimized/route.def" "$out/route.def"
cmp "$ref/optimized/route.drc.rpt" "$out/route.drc.rpt"
python3 - "$out" <<'PY'
import json, re, sys
from pathlib import Path
out = Path(sys.argv[1])
rows = dict(re.findall(r'^HW2_(DETAILED_ROUTE_US|DESIGN_IS_ROUTED|ROUTE_MARKERS)=(\w+)$',
                       (out/'stage.log').read_text(), re.M))
if int(rows['ROUTE_MARKERS']) != 0 or rows['DESIGN_IS_ROUTED'] not in ('true', '1'):
    raise SystemExit('Incomplete routing or nonzero violations')
us = int(rows['DETAILED_ROUTE_US'])
if us <= 0:
    raise ValueError('invalid time')
result = {'detailed_route_s': us/1e6, 'identical_def': True, 'identical_drc': True,
          'routed': True, 'drv': 0, 'within_600s': us <= 600000000}
(out/'comparison.json').write_text(json.dumps(result, indent=2)+'\n')
PY
echo passed > "$out/state"
