#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
run=$(realpath -m "${1:?new results directory}")
mkdir "$run"
trap 'echo $? > "$run/run.exit"' EXIT
pair="$PWD/results/drt-axis-native-formal-v1"
test "$(cat "$pair/run.exit")" = 0
cmp "$pair/fused.env" results/drt-full-fused-three-new-20261206-221305/optimized.env
test "$(cat results/drt-axis-native-round0-v1/state)" = passed
export HW2_PGO_MAZE_SOURCE="$pair/maze.axis.cpp"
export HW2_PGO_RUNTIME_RECORD="$PWD/results/drt-profile-guided-link-20261205-223433/holdout/profile-runtime.sha256"
realroot=$(readlink -f "$HW2_OPENROAD_SOURCE/bazel-openroad")
profdata="$realroot/external/llvm++llvm_toolchain_minimal+llvm-toolchain-minimal-linux-amd64/bin/llvm-profdata"
python3 - "$pair/fused.env" "$run/selection.json" <<'PY'
import json,sys
from pathlib import Path
flags=Path(sys.argv[1]).read_text().splitlines()
Path(sys.argv[2]).write_text(json.dumps({'flags':flags})+'\n')
PY
bash scripts/run_drt_pgo_ablation.sh "$pair/axis_native" \
 results/drt-worker-ablation-20261205-100326/snapshot \
 results/drt-first-repair-capture-20261205-120354/snapshot \
 "$run/selection.json" "$profdata" "$run/holdout" --features=-thin_lto \
 '--per_file_copt=.*src/drt/src/dr/FlexGridGraph_maze\.cpp@-march=native' \
 --remote_proxy=unix:/tmp/hw2-bazel-cache.sock --remote_verify_downloads=true \
 --remote_max_connections=8 --remote_timeout=15s --remote_retries=1 \
 --override_module=sv-lang=/opt/hw2-slang-verified --remote_cache=https://bazel.precisioninno.com \
 --remote_upload_local_results=false
