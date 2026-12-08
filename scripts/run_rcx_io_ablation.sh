#!/usr/bin/env bash
# Measure the unchanged OpenRCX stage on workspace storage and container storage.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
out="$(realpath -m "${1:?new evidence directory}")"
input="$(realpath "${2:?baseline 6_route.odb}")"
test -s "$input"
test "$(readlink -f /work)" = "$root/course"
mkdir "$out"
temp="$(mktemp -d /tmp/hw2-rcx.XXXXXX)"
trap 'rc=$?; printf "%s\n" "$rc" > "$out/run.exit"' EXIT
printf 'waiting_for_host\n' > "$out/state.txt"
exec 9>"$root/results/course-rerun.lock"
flock -x 9

source setup/course-env.sh
set -a
source /work/flow/env.config
set +a
export ENABLE_GPU=0 CORE_UTIL=30 FLOW_THREADS=2
sha256sum "$input" build/openroad-gpu /work/flow/07_rcx_parasitics.tcl > "$out/input.sha256"
df -T "$out" "$temp" > "$out/filesystems.txt"

run_case() {
    local name="$1" storage="$2"
    export BASELINE_DIR="$storage/$name" WORK_DIR="$storage/$name/work"
    mkdir -p "$WORK_DIR" "$out/$name"
    cp "$input" "$WORK_DIR/6_route.odb"
    printf '%s\n' "$name" > "$out/state.txt"
    python3 scripts/time_command.py "$out/$name/time.kv" "$out/$name/rcx.log" -- \
        build/openroad-gpu -exit -no_init /work/flow/07_rcx_parasitics.tcl
    local spef=("$BASELINE_DIR"/spef/*.spef)
    test "${#spef[@]}" = 1
    test -s "${spef[0]}"
    # The SPEF date can differ between otherwise identical extraction runs.
    sed '/^\*DATE[[:space:]]/d' "${spef[0]}" > "$out/$name/extracted.spef"
}

run_case rcx-workspace-a "$out"
run_case rcx-container-a "$temp"
run_case rcx-container-b "$temp"
run_case rcx-workspace-b "$out"

for name in rcx-workspace-a rcx-container-a rcx-container-b rcx-workspace-b; do
    cmp "$out/rcx-workspace-a/extracted.spef" "$out/$name/extracted.spef"
    sha256sum "$out/$name/extracted.spef"
done
printf 'finished\n' > "$out/state.txt"
