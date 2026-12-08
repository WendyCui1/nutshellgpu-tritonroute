#!/usr/bin/env bash
# Run the same two KLayout decks as stage 10, on a completed candidate GDS.
# Independent outputs let the original course flow still run all of stage 10.
set -euo pipefail
cd "$(dirname "$0")/.."
run=$(realpath "${1:?completed course result}")
envfile=$(realpath "${2:?course tool environment}")
out="$run/independent-klayout"
test "$(cat "$run/run.exit")" = 0
test -s "$run/metrics/time_detail_route.kv"
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
source "$envfile"
set -a
source /work/flow/env.config
set +a
gds="$run/gds/$RTL_TOP.gds"
netlist="$run/netlist/final_concat.cdl"
test -s "$gds" && test -s "$netlist"
sha256sum "$gds" "$netlist" "$FLOW_DIR/drc/$PDK.lydrc" "$FLOW_DIR/lvs/sky130hd.lylvs" > "$out/input.sha256"
export OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE
ulimit -v 9437184
echo drc > "$out/state"
klayout -b -rd input="$gds" -rd report="$out/drc.lyrdb" -r "$FLOW_DIR/drc/$PDK.lydrc" > "$out/drc.log" 2>&1
echo lvs > "$out/state"
lvs_exit=0
klayout -b -rd in_gds="$gds" -rd cdl_file="$netlist" -rd top_cell="$RTL_TOP" \
    -rd report_file="$out/lvs.lyrdb" -rd target_netlist="$out/extracted.cir" \
    -r "$FLOW_DIR/lvs/sky130hd.lylvs" > "$out/lvs.log" 2>&1 || lvs_exit=$?
python3 - "$out" "$lvs_exit" <<'PY'
import csv,json,math,sys
import xml.etree.ElementTree as ET
from pathlib import Path
out=Path(sys.argv[1]); run=out.parent
root=ET.parse(out/'drc.lyrdb').getroot()
if root.tag!='report-database' or root.find('items') is None:
    raise ValueError('incomplete DRC report')
errors=len(root.findall('./items/item'))
log=(out/'lvs.log').read_text()
if "don't match" in log: lvs='Fail'
elif int(sys.argv[2])==0 and 'Congratulations' in log: lvs='Pass'
else: lvs='Incomplete'
def row(path):
    with path.open() as f:
        record,=csv.DictReader(f)
        return record
baseline=row(Path('results/course-rerun-20261204-114145/cpu/baseline_result.csv'))
candidate=row(run/'baseline_result.csv')
timing={k:float(candidate[k]) for k in ('WNS','TNS','DRV_count','total_cells','chip_area_um2','time_detail_route')}
assert all(map(math.isfinite,timing.values())) and timing['time_detail_route']>0
ok=(errors==0 and lvs=='Pass' and timing['DRV_count']==0 and
    timing['WNS']>=float(baseline['WNS']) and timing['TNS']>=float(baseline['TNS']) and
    timing['total_cells']==float(baseline['total_cells']) and
    abs(timing['chip_area_um2']-float(baseline['chip_area_um2']))<=0.01)
(out/'result.json').write_text(json.dumps(dict(**timing,klayout_items=errors,lvs=lvs,lvs_exit=int(sys.argv[2]),quality_pass=ok),indent=2)+'\n')
if not ok: sys.exit(3)
PY
echo passed > "$out/state"
