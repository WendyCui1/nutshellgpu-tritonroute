#!/usr/bin/env bash
# Build an exact maze-search variant and test one initial and one repair worker.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$(pwd)"
out="$(realpath -m "${1:?new experiment output directory}")"
initial="$(realpath "${2:?initial worker snapshot}")"
repair="$(realpath "${3:?repair worker snapshot}")"
flags_file="$(realpath "${4:?validated route flags}")"
shift 4
: "${HW2_OPENROAD_SOURCE:?isolated OpenROAD source path}"

mkdir "$out"
trap 'status=$?; printf "%s\n" "$status" > "$out/run.exit"' EXIT
printf 'waiting_for_h20\n' > "$out/state.txt"
exec 9>"$root/results/course-rerun.lock"
flock -x 9

flags=()
while IFS= read -r flag; do
    [[ "$flag" =~ ^HW2_DRT_[A-Z_]+=[0-9]+$ ]]
    flags+=("$flag")
done < "$flags_file"
test "${#flags[@]}" -gt 0
cp "$flags_file" "$out/route.env"
export ENABLE_GPU=0 OMP_DYNAMIC=FALSE

maze=src/drt/src/dr/FlexGridGraph_maze.cpp
experiment="${HW2_DRT_LOCAL_ABLATION:-target-geometry}"
case "$experiment" in
    target-geometry) variants=(hoist memo) ;;
    compact-child) variants=(direct) ;;
    edge-cost-table) variants=(multipliers) ;;
    exact-cost-page) variants=(exact_bins) ;;
    *) exit 2 ;;
esac
patch="$root/patches/drt-$experiment.patch"
git -C "$HW2_OPENROAD_SOURCE" apply --check "$patch"
sha256sum "$HW2_OPENROAD_SOURCE/$maze" "$patch" > "$out/source-before.sha256"
git -C "$HW2_OPENROAD_SOURCE" apply "$patch"
sha256sum "$HW2_OPENROAD_SOURCE/$maze" > "$out/source-after.sha256"
printf 'build\n' > "$out/state.txt"
bash scripts/build_openroad.sh "$@" 9>&- > "$out/build.log" 2>&1
binary="$out/openroad-$experiment"
cp -L "$HW2_OPENROAD_SOURCE/bazel-bin/openroad" "$binary"
sha256sum "$binary" > "$out/binary.sha256"

run_case() {
    local variant="$1" repetition="$2" trace="$3"
    local case="${variant}_$repetition"
    local geometry=0 verify_geometry=0 compact_child=0 edge_cost_table=0 exact_page=0
    if [[ "$experiment" == compact-child ]]; then
        geometry=2
    fi
    if [[ "$experiment" == edge-cost-table || "$experiment" == exact-cost-page ]]; then
        geometry=1
        compact_child=1
    fi
    case "$variant" in
        hoist) geometry=1; verify_geometry="$trace" ;;
        memo) geometry=2; verify_geometry="$trace" ;;
        direct) compact_child="$((1 + trace))" ;;
        multipliers) edge_cost_table="$((1 + trace))" ;;
        exact_bins) exact_page=1 ;;
    esac
    local base="$folder/$case"
    printf '%s/%s\n' "$(basename "$folder")" "$case" > "$out/state.txt"
    python3 scripts/time_command.py "$base.kv" "$base.log" -- \
        env -u LD_PRELOAD -u MALLOC_CONF "${flags[@]}" \
        HW2_DRT_HEURISTIC_NUMERATOR=2 HW2_DRT_FRONTIER_SLACK=0 \
        HW2_DRT_PROFILE=1 HW2_DRT_TRACE_PATHS="$trace" \
        HW2_DRT_TARGET_GEOMETRY="$geometry" HW2_DRT_VERIFY_TARGET_GEOMETRY="$verify_geometry" \
        HW2_DRT_COMPACT_CHILD="$compact_child" HW2_DRT_EDGE_COST_TABLE="$edge_cost_table" \
        HW2_DRT_EXACT_COST_PAGE="$exact_page" \
        HW2_WORKER_DUMP="$snapshot/dump" HW2_WORKER_NAME="$worker" \
        HW2_WORKER_DRC="$base.drc.rpt" "$binary" -exit -no_init "$snapshot/replay.tcl"
    grep -F 'End number of markers ' "$base.log" > "$base.markers"
    grep '^HW2_DRT_WORKER ' "$base.log" > "$base.profile"
    if [[ "$trace" == 1 ]]; then
        grep '^HW2_MAZE_TRACE ' "$base.log" > "$base.paths"
    fi
    if [[ "$verify_geometry" == 1 ]]; then
        grep -Eq '^HW2_DRT_TARGET_GEOMETRY checked=[1-9][0-9]*$' "$base.log"
    fi
    if [[ "$compact_child" == 2 ]]; then
        grep -q '^HW2_DRT_COMPACT_CHILD active=1 verified=1$' "$base.log"
    fi
    if [[ "$edge_cost_table" == 2 ]]; then
        grep -q '^HW2_DRT_EDGE_COST_TABLE active=1 verified=1$' "$base.log"
    fi
    if [[ "$exact_page" == 1 && "$trace" == 1 ]]; then
        grep -q '^HW2_DRT_EXACT_COST_PAGE width=4096$' "$base.log"
    fi
}

for phase in initial repair; do
    folder="$out/$phase"
    mkdir "$folder"
    snapshot="${!phase}"
    worker="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["worker"])' "$snapshot/snapshot.json")"
    sha256sum "$snapshot/dump/design.odb" "$snapshot/dump/$worker/worker.bin" > "$folder/input.sha256"
    run_case reference trace 1
    for variant in "${variants[@]}"; do
        run_case "$variant" trace 1
        for suffix in paths markers drc.rpt; do
            cmp "$folder/reference_trace.$suffix" "$folder/${variant}_trace.$suffix"
        done
    done
    run_case reference a 0
    for variant in "${variants[@]}"; do
        run_case "$variant" a 0
    done
    for (( index=${#variants[@]}-1; index>=0; --index )); do
        run_case "${variants[index]}" b 0
    done
    run_case reference b 0
    for variant in reference "${variants[@]}"; do
        for repetition in a b; do
            cmp "$folder/reference_trace.markers" "$folder/${variant}_$repetition.markers"
            cmp "$folder/reference_trace.drc.rpt" "$folder/${variant}_$repetition.drc.rpt"
        done
    done
    python3 scripts/summarize_drt_worker.py "$folder" > "$folder/compare.json"
done
printf 'finished\n' > "$out/state.txt"
