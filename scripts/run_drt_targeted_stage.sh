#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
pair=${1:?finished first-pass pair}
out=$(realpath -m "${2:?new stage result path}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo checking > "$out/state"
test "$(cat "$pair/run.exit")" = 0
ref=results/drt-full-axis-native-node2-v1
router=results/drt-axis-native-formal-v1/axis_native
export HW2_DRT_ODB="$PWD/results/course-rerun-20261204-114145/cpu/work/5_grt.odb"
sha256sum -c "$ref/binary.sha256" > "$out/inputs.log"
printf '%s  %s\n' 4489aa67a4d2d6376e60c40c85a9c58243d7bc471c79ef079bbc4c6b4d0e0df2 "$HW2_DRT_ODB" | sha256sum -c - >> "$out/inputs.log"
cmp "$ref/settings.env" results/drt-full-fused-three-new-20261206-221305/optimized.env
cp "$ref/settings.env" "$out/settings.env"
cp "${HW2_ROUTE_SCRIPT:-scripts/drt_targeted_route.tcl}" "$out/route.tcl"
python3 - "$pair" > "$out/initial-policy.env" <<'PY'
from pathlib import Path
import sys
root=Path(sys.argv[1])
def metrics(name):
    return dict(l.split('=', 1) for l in (root/name/'metrics').read_text().splitlines())
a,b=metrics('reference'),metrics('candidate')
assert int(a['INITIAL_END_DRV'])==47083
for row in (a,b):
    if int(row['INITIAL_US'])<=0 or int(row['INITIAL_END_DRV'])<0:
        raise ValueError('invalid first-pass result')
improved=int(b['INITIAL_US'])<int(a['INITIAL_US']) and int(b['INITIAL_END_DRV'])<=int(a['INITIAL_END_DRV'])
print('HW2_INITIAL_GUIDE='+('false' if improved else 'true'))
PY
set -a
source "$out/settings.env"
source "$out/initial-policy.env"
set +a
export ENABLE_GPU=0 OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE HW2_DRT_HEURISTIC_NUMERATOR=2 HW2_DRT_FRONTIER_SLACK=0 HW2_DRT_TRACE_PATHS=0 HW2_DRT_PROFILE=0 HW2_DRT_OUTPUT="$out"
cat /sys/fs/cgroup/{cpu.max,memory.max} > "$out/quota"
echo routing > "$out/state"
ulimit -v 9437184
env -u LD_PRELOAD -u MALLOC_CONF python3 scripts/time_command.py "$out/time.kv" "$out/stage.log" -- "$router" -exit -no_init "$out/route.tcl"
python3 - "$out" "$ref" <<'PY'
import json,re,sys
from pathlib import Path
out,ref=map(Path,sys.argv[1:])
log=(out/'stage.log').read_text()
def metric(name):
    (s,)=re.findall(r'^HW2_'+name+r'=(\w+)$',log,re.M)
    return s
s=int(metric('DETAILED_ROUTE_US'))/1e6
if s<=0 or metric('DESIGN_IS_ROUTED') not in ('1','true') or int(metric('ROUTE_MARKERS'))!=0:
    raise ValueError('incomplete routing')
for f in ('6_route.odb','route.def'):
    assert (out/f).stat().st_size>0
assert (out/'route.drc.rpt').is_file()
base=json.loads((ref/'comparison.json').read_text())['detailed_route_s']
(out/'comparison.json').write_text(json.dumps(dict(detailed_route_s=s,routed=True,drv=0,
    reference_s=base,speedup=base/s,within_600s=s<=600,external_signoff='pending'),indent=2)+'\n')
PY
echo measured > "$out/state"
