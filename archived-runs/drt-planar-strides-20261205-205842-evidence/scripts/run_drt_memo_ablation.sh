#!/usr/bin/env bash
# Compare duplicate-state filtering using the same saved worker and executable.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
binary="$(realpath "${1:?experiment binary}")"
snapshot="$(realpath "${2:?saved worker}")"
out="$(realpath -m "${3:?new evidence directory}")"
test -x "$binary"
test -f "$snapshot/snapshot.json"
mkdir "$out"
trap 'rc=$?; printf "%s\n" "$rc" > "$out/run.exit"' EXIT
exec 9>"$root/results/course-rerun.lock"
flock -x 9
export ENABLE_GPU=0 OMP_DYNAMIC=FALSE HW2_WORKER_DUMP="$snapshot/dump"
HW2_WORKER_NAME="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["worker"])' "$snapshot/snapshot.json")"
export HW2_WORKER_NAME
sha256sum "$binary" "$snapshot/dump/design.odb" \
    "$snapshot/dump/$HW2_WORKER_NAME/worker.bin" > "$out/input.sha256"

run_case() {
    local name="$1" mode="$2" trace="$3"
    local bucket="${4:-0}" edge_memo="${5:-0}"
    local stale="${6:-0}" indexed="${7:-0}"
    local dominance="${8:-0}"
    local integer_traceback="${9:-0}"
    local compact="${10:-0}"
    local parent_commit="${11:-0}" edge_view="${12:-0}"
    local direct_frontier="${13:-0}"
    local compact_memo="${14:-0}"
    local planar_strides="${15:-0}"
    local group_edge=0 corner_index=0 predecessor=0
    if [[ "$name" == fused_* ]]; then
        group_edge=1
        corner_index=1
        predecessor=2
    fi
    if [[ "$trace" == 1 ]]; then
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "${name%_trace}" \
            "HW2_DRT_GROUP_EDGE_LOADS=$group_edge" "HW2_DRT_FIXED_CORNER_INDEX=$corner_index" \
            "HW2_DRT_PREDECESSOR_STORAGE=$predecessor" "HW2_DRT_WAVEFRONT_MEMO=$mode" \
            "HW2_DRT_BUCKET_QUEUE=$bucket" "HW2_DRT_EDGE_MEMO=$edge_memo" \
            "HW2_DRT_BUCKET_STALE=$stale" "HW2_DRT_INDEXED_NEIGHBORS=$indexed" \
            "HW2_DRT_STATE_DOMINANCE=$dominance" "HW2_DRT_INTEGER_TRACEBACK=$integer_traceback" \
            "HW2_DRT_COMPACT_WAVEFRONT=$compact" \
            "HW2_DRT_SHARED_PARENT_COMMIT=$parent_commit" "HW2_DRT_REUSE_EDGE_VIEW=$edge_view" \
            "HW2_DRT_DIRECT_FRONTIER=$direct_frontier" "HW2_DRT_COMPACT_MEMO=$compact_memo" \
            "HW2_DRT_PLANAR_STRIDES=$planar_strides" \
            >> "$out/variant_config.tsv"
    fi
    printf '%s\n' "$name" > "$out/state.txt"
    python3 scripts/time_command.py "$out/$name.kv" "$out/$name.log" -- \
        env -u LD_PRELOAD -u MALLOC_CONF \
        HW2_DRT_EARLY_TAIL_REJECTION=0 HW2_DRT_GROUP_EDGE_LOADS="$group_edge" \
        HW2_DRT_FIXED_CORNER_INDEX="$corner_index" HW2_DRT_PREDECESSOR_STORAGE="$predecessor" \
        HW2_DRT_HEURISTIC_NUMERATOR=2 HW2_DRT_FRONTIER_SLACK=0 \
        HW2_DRT_PROFILE=1 HW2_DRT_TRACE_PATHS="$trace" HW2_DRT_WAVEFRONT_MEMO="$mode" \
        HW2_DRT_BUCKET_QUEUE="$bucket" HW2_DRT_EDGE_MEMO="$edge_memo" \
        HW2_DRT_BUCKET_STALE="$stale" HW2_DRT_INDEXED_NEIGHBORS="$indexed" \
        HW2_DRT_STATE_DOMINANCE="$dominance" HW2_DRT_INTEGER_TRACEBACK="$integer_traceback" \
        HW2_DRT_COMPACT_WAVEFRONT="$compact" \
        HW2_DRT_SHARED_PARENT_COMMIT="$parent_commit" HW2_DRT_REUSE_EDGE_VIEW="$edge_view" \
        HW2_DRT_DIRECT_FRONTIER="$direct_frontier" HW2_DRT_COMPACT_MEMO="$compact_memo" \
        HW2_DRT_PLANAR_STRIDES="$planar_strides" \
        HW2_WORKER_DRC="$out/$name.drc.rpt" "$binary" -exit -no_init "$snapshot/replay.tcl"
    grep -F 'End number of markers ' "$out/$name.log" > "$out/$name.markers"
    grep '^HW2_DRT_WORKER ' "$out/$name.log" > "$out/$name.profile"
    if [[ "$trace" == 1 ]]; then
        grep '^HW2_MAZE_TRACE ' "$out/$name.log" > "$out/$name.paths"
        sed -E 's/ expanded=[0-9]+//' "$out/$name.paths" > "$out/$name.route-paths"
        if [[ "$direct_frontier" == 1 ]]; then
            grep -Eq '^HW2_DRT_DIRECT_FRONTIER popped=[1-9][0-9]*$' "$out/$name.log"
        fi
        if [[ "$compact_memo" == 1 ]]; then
            grep -q '^HW2_DRT_COMPACT_MEMO entry_bytes=32$' "$out/$name.log"
        fi
        if [[ "$planar_strides" == 1 ]]; then
            grep -q '^HW2_DRT_PLANAR_STRIDES active=1$' "$out/$name.log"
        fi
    fi
}

compare_case() {
    local name="$1" trace_suffix="$2" reference="${3:-reference_trace}"
    cmp "$out/$reference.$trace_suffix" "$out/$name.$trace_suffix"
    cmp "$out/$reference.markers" "$out/$name.markers"
    if [[ -f "$out/$reference.drc.rpt" || -f "$out/$name.drc.rpt" ]]; then
        cmp "$out/$reference.drc.rpt" "$out/$name.drc.rpt"
    fi
}

# name, memo mode, bucket width, edge memo mode, stale filter, indexed neighbors,
# optional state dominance mode, integer traceback, packed heap entries,
# shared predecessor commit, edge view, direct frontier, compact memo, planar strides
if [[ "${HW2_DRT_STRIDE_ABLATION:-0}" == 1 ]]; then
    settings="${HW2_DRT_STRIDE_FLAGS:?expected five binary choices: compact queue, parent commit, edge view, direct frontier, compact memo}"
    [[ "$settings" =~ ^[01]\ [01]\ 1\ [01]\ [01]$ ]] || exit 2
    variants=("fused_release 1 2 0 1 1 0 1 $settings 0" "fused_planar_strides 1 2 0 1 1 0 1 $settings 1")
elif [[ "${HW2_DRT_LAYOUT_ABLATION:-0}" == 1 ]]; then
    settings="${HW2_DRT_LAYOUT_FLAGS:?expected four binary choices: compact queue, parent commit, edge view, direct frontier}"
    [[ "$settings" =~ ^[01]\ [01]\ [01]\ [01]$ ]] || exit 2
    variants=("fused_release 1 2 0 1 1 0 1 $settings 0" "fused_compact_memo 1 2 0 1 1 0 1 $settings 1")
elif [[ "${HW2_DRT_EXPANSION_ABLATION:-0}" == 1 ]]; then
    compact="${HW2_DRT_EXPANSION_COMPACT:-0}"
    [[ "$compact" == 0 || "$compact" == 1 ]] || exit 2
    settings="1 2 0 1 1 0 1 $compact"
    variants=("fused_release $settings 0 0" "fused_parent_commit $settings 1 0"
              "fused_edge_view $settings 0 1" "fused_shared_expansion $settings 1 1"
              "fused_direct_frontier $settings 0 0 1" "fused_direct_expansion $settings 1 1 1")
elif [[ "${HW2_DRT_COMPACT_ABLATION:-0}" == 1 ]]; then
    variants=("fused_release 1 2 0 1 1 0 0 0" "fused_compact 1 2 0 1 1 0 0 1"
              "fused_integer_traceback 1 2 0 1 1 0 1 0" "fused_compact_integer 1 2 0 1 1 0 1 1")
elif [[ "${HW2_DRT_DOMINANCE_ABLATION:-0}" == 1 ]]; then
    variants=("fused_release 1 2 0 1 1 0 0" "fused_dominance_1 1 2 0 1 1 1 0"
              "fused_dominance_2 1 2 0 1 1 2 0" "fused_integer_traceback 1 2 0 1 1 0 1"
              "fused_dominance_integer 1 2 0 1 1 1 1")
elif [[ "${HW2_DRT_FOCUSED_ABLATION:-0}" == 1 ]]; then
    variants=("fused 0 0 0 0 0" "fused_memo 1 0 0 0 0" "fused_memo_256 4 0 0 0 0"
              "fused_memo_1024 5 0 0 0 0" "fused_bucket 1 2 0 0 0" "fused_bucket_stale 1 2 0 1 0"
              "indexed 0 0 0 0 1" "fused_memo_indexed 1 0 0 0 1"
              "fused_indexed_bucket_stale 1 2 0 1 1")
else
    variants=("memo_1 1 0 0 0 0" "memo_2 2 0 0 0 0" "memo_3 3 0 0 0 0" "bucket_2 0 2 0 0 0"
              "bucket_3 0 3 0 0 0" "edge_memo_1 0 0 1 0 0" "edge_memo_2 0 0 2 0 0" "fused 0 0 0 0 0")
fi

measure_variant() {
    local descriptor="$1" suffix="$2" trace="$3"
    local name mode bucket edge_memo stale indexed dominance integer_traceback compact parent_commit edge_view direct_frontier compact_memo planar_strides
    read -r name mode bucket edge_memo stale indexed dominance integer_traceback compact parent_commit edge_view direct_frontier compact_memo planar_strides <<< "$descriptor"
    name="${name}_$suffix"
    run_case "$name" "$mode" "$trace" "$bucket" "$edge_memo" "$stale" "$indexed" \
        "${dominance:-0}" "${integer_traceback:-0}" "${compact:-0}" "${parent_commit:-0}" "${edge_view:-0}" \
        "${direct_frontier:-0}" "${compact_memo:-0}" "${planar_strides:-0}"
    if [[ "$trace" == 1 ]]; then
        if [[ "$mode" == 0 ]]; then compare_case "$name" paths; else compare_case "$name" route-paths; fi
        if [[ ( "${HW2_DRT_DOMINANCE_ABLATION:-0}" == 1 || "${HW2_DRT_COMPACT_ABLATION:-0}" == 1
                || "${HW2_DRT_EXPANSION_ABLATION:-0}" == 1 || "${HW2_DRT_LAYOUT_ABLATION:-0}" == 1
                || "${HW2_DRT_STRIDE_ABLATION:-0}" == 1 )
              && "$name" != fused_release_trace ]]; then
            if [[ "$dominance" == 0 ]]; then
                compare_case "$name" paths fused_release_trace
            else
                compare_case "$name" route-paths fused_release_trace
            fi
        fi
    fi
}

run_case reference_trace 0 1
for variant in "${variants[@]}"; do measure_variant "$variant" trace 1; done
run_case reference_a 0 0
for variant in "${variants[@]}"; do measure_variant "$variant" a 0; done
for (( i=${#variants[@]}-1; i>=0; --i )); do measure_variant "${variants[$i]}" b 0; done
run_case reference_b 0 0
printf 'finished\n' > "$out/state.txt"
