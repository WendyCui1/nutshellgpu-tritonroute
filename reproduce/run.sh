#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
test "$root/course" -ef /work || { echo "Mount or link $root/course at /work before running." >&2; exit 1; }
export HW2_ROUTER="$root/build/openroad-router"
export HW2_ROUTER_MANIFEST="$root/build/router.sha256"
export HW2_PLACEMENT_PROBE_FILE="$root/reproduce/placement-probe.tcl"
export HW2_REPAIR_CLIP=5 HW2_MIRROR_CTS=0 HW2_FULL_VALIDATION=1
exec bash scripts/run_drt_course_policy.sh "$root/reproduce/pilot" \
    "${1:?course environment file}" "${2:?new output directory}" 2 5 fresh_gpu
