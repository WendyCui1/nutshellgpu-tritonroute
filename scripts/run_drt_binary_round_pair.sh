#!/usr/bin/env bash
# Use one post-pin-access design and the measured formal settings for both binaries.
set -euo pipefail
cd "$(dirname "$0")/.."
worker=$(realpath "${1:?completed paired worker directory}")
variant=${2:?candidate binary name}
out=$(realpath -m "${3:?new evidence directory}")
base="$worker/generic"
candidate="$worker/$variant"
odb="$PWD/results/drt-pin-index-20261205-215515/paired/baseline_a.odb"
test -x "$candidate"
test -x "$base"
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
test "$(cat "$worker/run.exit")" = 0
test "$(cat "$worker/state")" = passed
# Advance only candidates that also reduced whole-worker internal time on both inputs.
python3 - "$worker" "$variant" <<'PY'
from pathlib import Path
import sys
folder=Path(sys.argv[1])
for stage in ('initial','repair'):
    def total(binary,group):
        profiles=[(folder/f'{stage}-{binary}-{group}{i}.profile').read_text() for i in (1,2)]
        return sum(int(dict(field.split('=') for field in p.split()[1:])['total_ns']) for p in profiles)
    if total(sys.argv[2],'B')>=total('generic','A'):
        sys.exit(f'{stage} worker did not improve')
PY
printf '%s  %s\n' 2b3c44ba43d80907c2b8653ce2d02111f0228730e1836bb9e8b0796a3e18d371 "$odb" | sha256sum -c -
sha256sum "$base" "$candidate" "$odb" > "$out/inputs.sha256"
cp "$worker/fused.env" "$out/test.env"
set -a
source "$out/test.env"
set +a
export ENABLE_GPU=0 OMP_DYNAMIC=FALSE HW2_DRT_TRACE_PATHS=0 HW2_DRT_PROFILE=0
export HW2_DRT_HEURISTIC_NUMERATOR=2 HW2_DRT_FRONTIER_SLACK=0 HW2_DRT_VERIFY_TARGET_GEOMETRY=0
export HW2_DRT_ODB="$odb"
cp results/drt-first-round-pair-20261205-232706/route.tcl "$out/route.tcl"
for mode in reference candidate; do
    echo "$mode" > "$out/state"
    export HW2_DRT_OUTPUT="$out/$mode"
    mkdir "$HW2_DRT_OUTPUT"
    binary="$base"
    if [[ $mode == candidate ]]; then binary="$candidate"; fi
    env -u LD_PRELOAD -u MALLOC_CONF python3 scripts/time_command.py "$HW2_DRT_OUTPUT/time.kv" "$HW2_DRT_OUTPUT/stage.log" -- "$binary" -exit -no_init "$out/route.tcl"
    grep -E '^HW2_ROUND0_(US|DRVS)=' "$HW2_DRT_OUTPUT/stage.log" > "$HW2_DRT_OUTPUT/route.kv"
done
for file in route.def route.drc.rpt; do
    test -s "$out/reference/$file"
    cmp "$out/reference/$file" "$out/candidate/$file"
done
python3 - "$out" <<'PY'
import json,sys
from pathlib import Path
p=Path(sys.argv[1])
def metrics(mode):
    result=dict(row.split('=') for row in (p/mode/'route.kv').read_text().splitlines())
    return {'elapsed_s':int(result['HW2_ROUND0_US'])/1e6,'drv':int(result['HW2_ROUND0_DRVS'])}
a,b=metrics('reference'),metrics('candidate')
assert min(a['elapsed_s'],b['elapsed_s'])>0 and a['drv']==b['drv']
(p/'comparison.json').write_text(json.dumps({'scope':'first iteration after pin access',
    'reference':a,'candidate':b,'speedup':a['elapsed_s']/b['elapsed_s'],
    'identical_def':True,'identical_drc':True},indent=2)+'\n')
PY
echo passed > "$out/state"
