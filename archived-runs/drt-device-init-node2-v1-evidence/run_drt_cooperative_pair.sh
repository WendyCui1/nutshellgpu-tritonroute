#!/usr/bin/env bash
# Pair two controllers of the same 8x8x4 tile solver on the captured grids.
set -euo pipefail
cd "$(dirname "$0")/.."
binary=$(realpath "${1:?compiled field executable}")
out=$(realpath -m "${2:?new results directory}")
base=block
candidate=cooperative
case ${3:-controller} in
  controller) ;;
  initialization) base=cooperative; candidate=device-init ;;
  *) echo "expected controller or initialization" >&2; exit 2 ;;
esac
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
graphs=results/drt-static-potential-v1
asymmetric=results/drt-tile-field-v1/asymmetric.graph
sha256sum "$binary" "$asymmetric" "$graphs"/{fixture,initial,repair}.graph > "$out/inputs.sha256"
for control in "$base" "$candidate"; do
  for fixture in "$graphs/fixture.graph" "$asymmetric"; do
    timeout 60 "$binary" "$fixture" "$control" >> "$out/check-$control.log"
  done
done
for stage in initial repair; do
  graph="$graphs/$stage.graph"
  for control in "$base" "$candidate"; do
    timeout 90 "$binary" "$graph" "$control" > "$out/$stage-warmup-$control.log"
  done
  trial=0
  for control in "$base" "$candidate" "$candidate" "$base" "$candidate" "$base" "$base" "$candidate"; do
    trial=$((trial+1))
    echo "$stage $trial $control" > "$out/state"
    timeout 90 "$binary" "$graph" "$control" > "$out/$stage-$trial-$control.log"
  done
done
python3 - "$out" "$base" "$candidate" <<'PY'
import json
import re
import statistics
import sys
from pathlib import Path

out = Path(sys.argv[1])
result = {}
for stage, expected in [('initial', 1436544), ('repair', 1971840)]:
    result[stage] = {}
    for control in sys.argv[2:]:
        rows = []
        for path in sorted(out.glob(f'{stage}-[1-8]-{control}.log')):
            row = dict(re.findall(r'(\w+)=([\d.]+)', path.read_text()))
            if int(row['equal_nodes']) != expected:
                raise ValueError(f'Incomplete CPU Dijkstra comparison in {path}')
            rows.append(row)
        if len(rows) != 4:
            raise ValueError(f'Expected four observations for {stage}, {control}')
        metrics = ('upload_ms', 'solve_ms', 'download_ms', 'field_with_copies_ms')
        result[stage][control] = {k: statistics.median(float(r[k]) for r in rows) for k in metrics}
(out/'median-ms.json').write_text(json.dumps(result, indent=2)+'\n')
PY
echo passed > "$out/state"
