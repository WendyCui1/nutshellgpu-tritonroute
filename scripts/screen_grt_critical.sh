#!/usr/bin/env bash
# Compare guide geometry and estimated timing from identical post-CTS cells.
set -euo pipefail
cd "$(dirname "$0")/.."
base=$(realpath "${1:?fresh RTL result}")
out=$(realpath -m "${2:?new output directory}")
test "$(cat "$base/run.exit")" = 0
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
source results/drt-signoff-env-node2-v1/course-env.sh
set -a
source /work/flow/env.config
set +a
export ENABLE_GPU=0 OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE CORE_UTIL=30 KEEP_HIER=1
bin="$PWD/build/openroad-gpu"
sha256sum "$base/work/4_cts.odb" "$bin" /work/flow/constraints.sdc > "$out/inputs.sha256"
python3 - "$out/global.tcl" <<'PY'
from pathlib import Path
import sys
s=Path('/work/flow/05_global_route.tcl').read_text()
key='global_route -congestion_report_file'
if s.count(key)!=1 or s.count('estimate_parasitics -global_routing')!=1:
    raise ValueError('unexpected global-routing template')
s=s.replace(key,'global_route -critical_nets_percentage $::env(HW2_CRITICAL_PERCENT) -congestion_report_file')
s=s.replace('estimate_parasitics -global_routing','estimate_parasitics -global_routing\nreport_wns\nreport_tns')
Path(sys.argv[1]).write_text(s)
PY
ulimit -v 9437184
for percent in 10 1 30; do
    export BASELINE_DIR="$out/percent-$percent" WORK_DIR="$out/percent-$percent/work" HW2_CRITICAL_PERCENT="$percent"
    mkdir -p "$WORK_DIR"
    ln -s "$base/work/4_cts.odb" "$WORK_DIR/4_cts.odb"
    "$bin" -exit -no_init "$out/global.tcl" > "$BASELINE_DIR/global.log" 2>&1
    grep -E '^(wns|tns) max ' "$BASELINE_DIR/global.log" > "$BASELINE_DIR/estimated-slack.txt"
    test -s "$WORK_DIR/5_grt.odb" && test -s "$BASELINE_DIR/guide/route.guide"
done
python3 - "$out" "$base" <<'PY'
from pathlib import Path
import hashlib,json,re,sys
out,base=map(Path,sys.argv[1:])
def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()
rows={}
for n in (10,1,30):
    d=out/f'percent-{n}'
    s=(d/'global.log').read_text()
    rows[n]={k:float(re.search(rf'^{k} max (-?[\d.]+)$',s,re.M)[1]) for k in ('wns','tns')}
    rows[n]['wirelength_um']=int(re.search(r'Total wirelength: (\d+) um',s)[1])
    rows[n]['guides_sha256']=digest(d/'guide/route.guide')
(out/'comparison.json').write_text(json.dumps(dict(percent=rows,original_guides_sha256=digest(base/'guide/route.guide')),indent=2)+'\n')
PY
