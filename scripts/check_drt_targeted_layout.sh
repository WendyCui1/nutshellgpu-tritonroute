#!/usr/bin/env bash
# Independently check geometry and timing on the routed database. Only stages
# after detailed routing are run here. Their totals are not a full-flow score.
set -euo pipefail
cd "$(dirname "$0")/.."
stage=$(realpath "${1:?completed candidate stage}")
envfile=$(realpath "${2:?course tool environment}")
out="$stage/physical-check"
ref="$PWD/results/course-rerun-20261204-114145/cpu"
test "$(cat "$stage/run.exit")" = 0
grep -qx 'HW2_ROUTE_MARKERS=0' "$stage/stage.log"
grep -Eq '^HW2_DESIGN_IS_ROUTED=(1|true)$' "$stage/stage.log"
test -s "$stage/6_route.odb"
test -f "$stage/route.drc.rpt"
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
exec 9>results/course-rerun.lock
echo queued > "$out/state"
flock -x 9
source "$envfile"
set -a
source /work/flow/env.config
set +a
export BASELINE_DIR="$out" BASELINE_DIR_EXT="$out" WORK_DIR="$out/work"
export RESUME=1 SMOKE=0 CORE_UTIL_EXT=30 RTL_NUM_LANES_EXT=4 RTL_SIMT_STACK_DEPTH_EXT=8 KEEP_HIER_EXT=1 SKIP_VALIDATE_EXT=0
unset ONLY WORK_DIR_EXT DRT_END_ITER DRT_END_ITER_EXT FENCE FENCE_EXT
export ENABLE_GPU=0 OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE
mkdir -p "$out"/{bin,def,logs,rpt,work,netlist,metrics}
test -x "$PWD/build/openroad-gpu"
ln -s "$PWD/build/openroad-gpu" "$out/bin/openroad"
export PATH="$out/bin:$PATH"
cp "$ref"/work/{2_floorplan,3_place,4_cts,5_grt}.odb "$out/work/"
cp "$ref/netlist/synth.v" "$out/netlist/"
cp "$ref/logs/01_synth.log" "$out/logs/"
cp "$ref/metrics/02_floorplan.kv" "$out/metrics/"
cp "$stage/route.drc.rpt" "$out/rpt/route_drc.rpt"
cp "$stage/stage.log" "$out/logs/06_detail_route.log"
export HW2_ROUTED_ODB="$stage/6_route.odb"
cat > "$out/fill.tcl" <<'TCL'
set ::env(STAGE) 06_detail_route
source $::env(FLOW_DIR)/config.tcl
or_load_db $::env(HW2_ROUTED_ODB)
if {![design_is_routed -verbose]} {error "candidate ODB not routed"}
filler_placement $FILL_CELLS
check_placement -verbose
report_design_area
write_db $D_WORK/6_route.odb
write_def $D_DEF/route.def
TCL
echo fill > "$out/state"
openroad -exit -no_init "$out/fill.tcl" > "$out/fill.log" 2>&1
echo checking > "$out/state"
bash /work/flow/run_all.sh > "$out/validation.log" 2>&1
test -s "$out/rpt/drc_klayout.lyrdb"
test -s "$out/logs/10_lvs.log"
python3 - "$ref" "$out" <<'PY'
import csv,json,sys
from pathlib import Path
ref,out=map(Path,sys.argv[1:])
def read(p):
    with (p/'baseline_result.csv').open() as f:
        row,=csv.DictReader(f)
        return {k:row[k] for k in ('total_cells','chip_area_um2','DRV_count','WNS','TNS','DRC_result','LVS_result')}
a,b=read(ref),read(out)
num=lambda k: float(b[k])
import math
for k in ('WNS','TNS','total_cells','chip_area_um2','DRV_count'):
    if not math.isfinite(num(k)): raise ValueError(k)
ok=(b['DRC_result']==b['LVS_result']=='Pass' and num('DRV_count')==0 and
    num('WNS')>=float(a['WNS']) and num('TNS')>=float(a['TNS']) and
    num('total_cells')==float(a['total_cells']) and abs(num('chip_area_um2')-float(a['chip_area_um2']))<=0.01)
(out/'layout-check.json').write_text(json.dumps({'reference':a,'candidate':b,'candidate_pass':ok},indent=2)+'\n')
sys.exit(0 if ok else 3)
PY
echo passed > "$out/state"
