#!/usr/bin/env bash
# Compare the first three routing passes against a completed course run.
set -euo pipefail
cd "$(dirname "$0")/.."
base=$(realpath "${1:?course result}")
out=$(realpath -m "${2:?new trial directory}")
pilot=$(realpath "${3:?routing settings directory}")
previous=${4:-}
test -s "$base/baseline_result.csv"
test "$(cat "$base/run.exit")" = 0
router="$PWD/results/drt-axis-native-formal-v1/axis_native"
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
source results/drt-signoff-env-node2-v1/course-env.sh
set -a
source /work/flow/env.config
source "$pilot/settings.env"
source "$pilot/initial-policy.env"
set +a
export BASELINE_DIR="$out" WORK_DIR="$out/work" ENABLE_GPU=0 OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE
export HW2_DRT_HEURISTIC_NUMERATOR=2 HW2_DRT_FRONTIER_SLACK=0 HW2_DRT_TRACE_PATHS=0 HW2_DRT_PROFILE=0
unset DRT_END_ITER
mkdir "$WORK_DIR"
ln -s "$base/work/5_grt.odb" "$WORK_DIR/5_grt.odb"
sha256sum "$router" "$WORK_DIR/5_grt.odb" "$base/06_policy.tcl" > "$out/inputs.sha256"
options=()
ref_log="$base/logs/06_detail_route.log"
if [[ -n "$previous" ]]; then
    test "$(cat "$previous/run.exit")" = 0
    cmp <(awk '{print $1}' "$out/inputs.sha256") <(awk '{print $1}' "$previous/inputs.sha256")
    options=(--initial-limit 2)
    ref_log="$previous/partial.log"
fi
python3 scripts/make_drt_repair_screen.py "$base/06_policy.tcl" 2 "$out/partial.tcl" "${options[@]}"
ulimit -v 9437184
timeout 20m "$router" -exit -no_init "$out/partial.tcl" > "$out/partial.log" 2>&1
python3 - "$ref_log" "$out" "$previous" <<'PY'
import json, re, sys
from pathlib import Path
ref, out = map(Path, sys.argv[1:3])
change_initial=bool(sys.argv[3])
def measurements(path):
    matches = re.findall(r"^HW2_PASS=(\d+) MARKERS=(\d+) US=(\d+)$", path.read_text(), re.M)
    if [r[0] for r in matches[:3]] != ["0", "1", "2"]:
        raise ValueError(f"incomplete three-pass screen: {path}")
    return [dict(pass_index=int(i), markers=int(m), seconds=int(t)/1e6) for i, m, t in matches[:3]]
a, b = measurements(ref), measurements(out / "partial.log")
if not change_initial and a[0]["markers"] != b[0]["markers"]:
    raise ValueError("first pass diverged before the experimental change")
def controls(p):
    return [l.split() for l in p.read_text().splitlines() if l.startswith("HW2_ARGS=")][:3]
old,new=controls(ref),controls(out/"partial.log")
which=0 if change_initial else 1
if len(old)!=3 or len(new)!=3 or old[which][3]==new[which][3]:
    raise ValueError("expected a single retry-limit change")
old[which][3]=new[which][3]
if old!=new:
    raise ValueError("additional routing arguments changed")
if not re.search(r"^HW2_PARTIAL_END pass=2 markers=\d+$", (out / "partial.log").read_text(), re.M):
    raise ValueError("missing end of screen")
saved = sum(x["seconds"] - y["seconds"] for x, y in zip(a, b))
labels=("initial_cap1","initial_cap2") if change_initial else ("cap3","cap2")
(out / "comparison.json").write_text(json.dumps({labels[0]:a,labels[1]:b,"three_pass_seconds_saved":saved}, indent=2)+"\n")
PY
