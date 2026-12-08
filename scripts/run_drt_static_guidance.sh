#!/usr/bin/env bash
# Diagnostic only: measure how much work an exact static field could remove.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(realpath -m "${1:?new results directory}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
src="$HW2_OPENROAD_SOURCE/src/drt/src/dr/FlexGridGraph_maze.cpp"
formal="$PWD/results/drt-formal-source-v1/src/drt/src/dr/FlexGridGraph_maze.cpp"
printf '%s  %s\n' 424ccf87f6979c775874d6c63680f772174ef5b54dc46aeb26b1cb269d37be01 "$formal" | sha256sum -c -
patch --fuzz=0 --output="$out/guided.cpp" "$formal" < patches/drt-static-potential-guidance.patch
cp -p "$src" "$out/before.cpp"
finish(){
    local rc=$?
    if cmp -s "$src" "$out/guided.cpp"; then cp -p "$out/before.cpp" "$src" || rc=1
    elif ! cmp -s "$src" "$out/before.cpp"; then rc=1; fi
    echo "$rc" > "$out/run.exit"
    exit "$rc"
}
trap finish EXIT
cp "$out/guided.cpp" "$src"
echo build > "$out/state"
bash scripts/build_openroad.sh --features=-thin_lto --remote_proxy=unix:/tmp/hw2-bazel-cache.sock --remote_verify_downloads=true --remote_max_connections=8 --remote_timeout=15s --remote_retries=1 --override_module=sv-lang=/opt/hw2-slang-verified --remote_cache=https://bazel.precisioninno.com --remote_upload_local_results=false 9>&- > "$out/build.log" 2>&1
cp -L "$HW2_OPENROAD_SOURCE/bazel-bin/openroad" "$out/router"
set -a
source results/drt-full-fused-three-new-20261206-221305/optimized.env
set +a
export ENABLE_GPU=0 OMP_DYNAMIC=FALSE HW2_DRT_TRACE_PATHS=1 HW2_DRT_PROFILE=1
for stage in initial repair; do
  snap=results/drt-worker-ablation-20261205-100326/snapshot
  export HW2_DRT_POTENTIAL_CALL=15
  if [[ $stage == repair ]]; then
    snap=results/drt-first-repair-capture-20261205-120354/snapshot
    export HW2_DRT_POTENTIAL_CALL=349
  fi
  export HW2_WORKER_DUMP="$PWD/$snap/dump"
  HW2_WORKER_NAME=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["worker"])' "$snap/snapshot.json")
  export HW2_WORKER_NAME
  for mode in reference guided; do
    echo "$stage $mode" > "$out/state"
    base="$out/$stage-$mode"
    unset HW2_DRT_USE_POTENTIAL
    if [[ $mode == guided ]]; then export HW2_DRT_USE_POTENTIAL=1; fi
    export HW2_WORKER_DRC="$base.drc"
    "$out/router" -exit -no_init "$snap/replay.tcl" > "$base.log" 2>&1
    grep '^HW2_GUIDANCE_' "$base.log" > "$base.probe"
    grep '^HW2_MAZE_TRACE ' "$base.log" > "$base.paths"
    sed -E 's/ expanded=[0-9]+//' "$base.paths" > "$base.routes"
    grep -F 'End number of markers ' "$base.log" > "$base.markers"
  done
  original="results/drt-static-potential-v1/$stage-reference"
  for ext in paths drc markers; do cmp "$original.$ext" "$out/$stage-reference.$ext"; done
done
python3 - "$out" <<'PY'
import json,re,sys
from pathlib import Path
out=Path(sys.argv[1])
report={}
for stage,i in [('initial',15),('repair',349)]:
    def read(mode,suffix):
        return (out/f'{stage}-{mode}.{suffix}').read_text()
    def values(row):
        return dict(s.split('=',1) for s in row.split()[1:])
    p=read('guided','probe').splitlines()
    field=values(next(row for row in p if row.startswith('HW2_GUIDANCE_FIELD')))
    known=dict(item.split('=') for item in Path(f'results/drt-static-potential-v1/{stage}-potential.log').read_text().splitlines()[0].split())
    assert field['best']==known['min_static_cost'] and field['nodes']==known['nodes']
    searches={mode:values(next(row for row in read(mode,'probe').splitlines() if row.startswith('HW2_GUIDANCE_SEARCH'))) for mode in ('reference','guided')}
    assert searches['reference']['path_cost']==known['route_cost']
    quality={ext:read('reference',ext)==read('guided',ext) for ext in ('routes','drc','markers')}
    routes=[read(mode,'routes').splitlines() for mode in ('reference','guided')]
    assert routes[0][:i-1]==routes[1][:i-1]
    report[stage]=dict(field=field,searches=searches,quality=quality,selected_routes=[r[i-1] for r in routes])
(out/'comparison.json').write_text(json.dumps(report,indent=2)+'\n')
PY
echo measured > "$out/state"
