#!/usr/bin/env bash
# Repeat the measured unguided initial pass with only the per-net reroute cap changed.
set -euo pipefail
cd "$(dirname "$0")/.."
pair=$(realpath "${1:?completed paired initial-pass experiment}")
out=$(realpath -m "${2:?new directory}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
test "$(cat "$pair/run.exit")" = 0
sha256sum -c "$pair/inputs.sha256" > "$out/inputs.log"
router=results/drt-axis-native-formal-v1/axis_native
export HW2_DRT_ODB="$PWD/results/drt-pin-index-20261205-215515/paired/baseline_a.odb"
export HW2_DRT_OUTPUT="$out" HW2_PHASE=initial HW2_POLICY=candidate ENABLE_GPU=0 OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE HW2_DRT_TRACE_PATHS=0 HW2_DRT_PROFILE=0
set -a
source results/drt-full-fused-three-new-20261206-221305/optimized.env
set +a
python3 - "$pair/round.tcl" "$out/round.tcl" <<'PY'
from pathlib import Path
import sys
src,out=map(Path,sys.argv[1:])
text=src.read_text()
old='drt::step_dr 7 0 3 8 0 8 0.95 1 $guide'
assert text.count(old)==1
out.write_text(text.replace(old,old.replace('7 0 3','7 0 1')))
PY
echo routing > "$out/state"
ulimit -v 9437184
python3 scripts/time_command.py "$out/time.kv" "$out/stage.log" -- "$router" -exit -no_init "$out/round.tcl"
grep -E '^(INITIAL|PHASE)_' "$out/stage.log" > "$out/metrics"
python3 - "$pair/candidate/metrics" "$out" <<'PY'
import json,sys
from pathlib import Path
def load(p):
    return dict(l.split('=',1) for l in p.read_text().splitlines())
base,out=map(Path,sys.argv[1:])
a,b=load(base),load(out/'metrics')
ta,tb=(int(x['INITIAL_US'])/1e6 for x in (a,b))
va,vb=(int(x['INITIAL_END_DRV']) for x in (a,b))
if min(ta,tb)<=0 or min(va,vb)<0: raise ValueError('invalid measurement')
(out/'comparison.json').write_text(json.dumps(dict(reference_s=ta,cap1_s=tb,saved_s=ta-tb,
    reference_drv=va,cap1_drv=vb,change_drv=vb-va,routed=b['PHASE_ROUTED'] in ('1','true')),indent=2)+'\n')
PY
echo measured > "$out/state"
