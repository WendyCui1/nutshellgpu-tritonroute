#!/usr/bin/env bash
# Keep sampling out of wall-clock comparisons.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(realpath -m "${1:?new evidence directory}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
binary="$PWD/results/drt-exact-cost-page-20261205-234301/openroad-exact-cost-page"
export HW2_HOTSPOT_ODB="$PWD/results/drt-pin-index-20261205-215515/paired/baseline_a.odb"
sha256sum "$binary" "$HW2_HOTSPOT_ODB" > "$out/inputs.sha256"
cp results/drt-fused-hotspots-20261205-193541/route.tcl "$out/route.tcl"
cp results/drt-full-fused-three-new-20261206-221305/optimized.env "$out/settings.env"
set -a
source "$out/settings.env"
set +a
export ENABLE_GPU=0 OMP_DYNAMIC=FALSE HW2_DRT_PROFILE=0 HW2_DRT_TRACE_PATHS=0
export HW2_DRT_HEURISTIC_NUMERATOR=2 HW2_DRT_FRONTIER_SLACK=0
echo sampling > "$out/state"
python3 scripts/profile_drt_stacks.py "$binary" "$out/route.tcl" "$out/route.log" "$out" \
 --window initial 'Start 0th optimization iteration' 35 \
 --window middle 'Completing 30%' 45 \
 --window repair 'Start 1st optimization iteration' 45 > "$out/samples.log"
python3 - "$out" <<'PY'
from collections import Counter
from pathlib import Path
import sys,json
out=Path(sys.argv[1])
summary={}
for seg in ('initial','middle','repair'):
    raw=json.loads((out/f'{seg}.json').read_text())
    leaves=Counter()
    for n,stack in raw['stacks']:
        leaves[stack[0]]+=n
    summary[seg]={'samples':raw['samples'],'component':raw['by_component'],'top_leaf':leaves.most_common(20)}
(out/'summary.json').write_text(json.dumps(summary,indent=2)+'\n')
PY
echo passed > "$out/state"
