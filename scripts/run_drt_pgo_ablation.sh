#!/usr/bin/env bash
# Train the maze translation unit on one worker and validate it on another.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
reference="$(realpath "${1:?unprofiled experiment binary}")"
training="$(realpath "${2:?saved training worker}")"
holdout="$(realpath "${3:?different saved validation worker}")"
settings="$(realpath "${4:?validated selection JSON}")"
# The unified LLVM executable selects its subcommand by the symlink name.
profdata="$(realpath -s "${5:?llvm-profdata from the build toolchain}")"
out="$(realpath -m "${6:?new results directory}")"
shift 6
: "${HW2_OPENROAD_SOURCE:?isolated OpenROAD source path}"
test -x "$reference"
test -x "$profdata"
test -s "$training/snapshot.json"
test -s "$holdout/snapshot.json"
test "$training" != "$holdout"
mkdir "$out"
trap 'status=$?; printf "%s\n" "$status" > "$out/run.exit"' EXIT
mkdir "$out/raw"
printf 'waiting_for_h20\n' > "$out/state.txt"
exec 9>"$root/results/course-rerun.lock"
flock -x 9

if [[ -n ${HW2_PGO_MAZE_SOURCE:-} ]]; then
    pinned=$(realpath "$HW2_PGO_MAZE_SOURCE")
    target="$HW2_OPENROAD_SOURCE/src/drt/src/dr/FlexGridGraph_maze.cpp"
    cp -p "$target" "$out/maze.before.cpp"
    restore_source() {
        local status=$?
        if cmp -s "$pinned" "$target"; then cp -p "$out/maze.before.cpp" "$target" || status=1
        elif ! cmp -s "$out/maze.before.cpp" "$target"; then status=1; fi
        echo "$status" > "$out/run.exit"
        exit "$status"
    }
    trap restore_source EXIT
    cp "$pinned" "$target"
    sha256sum "$target" > "$out/maze.sha256"
fi

python3 - "$settings" > "$out/route.env" <<'PY'
import json
import re
import sys

flags = json.load(open(sys.argv[1]))['flags']
if not flags or not all(re.fullmatch(r'HW2_DRT_[A-Z_]+=[0-9]+', flag) for flag in flags):
    raise SystemExit('invalid experiment flags')
print('\n'.join(flags))
PY
mapfile -t flags < "$out/route.env"
export ENABLE_GPU=0 OMP_DYNAMIC=FALSE
file_filter='.*src/drt/src/dr/FlexGridGraph_maze\.cpp'
sha256sum "$reference" "$training/snapshot.json" "$holdout/snapshot.json" > "$out/input.sha256"
"$profdata" --version > "$out/toolchain.txt"

printf 'instrumented_build\n' > "$out/state.txt"
# The minimal Clang distribution builds its runtime on demand. Build just
# the runtime target and preserve the default options on all other files.
bash scripts/build_openroad.sh "$@" '@llvm//runtimes/compiler-rt:clang_rt.profile.static' \
    9>&- > "$out/build-runtime.log" 2>&1
build_outputs="$(realpath "$HW2_OPENROAD_SOURCE/bazel-out")"
mapfile -t runtime_archives < <(find "$build_outputs" \
    -type f -name 'libclang_rt.profile.static.a' -print)
if [[ -n ${HW2_PGO_RUNTIME_RECORD:-} ]]; then
    read -r expected_digest _ < "$HW2_PGO_RUNTIME_RECORD"
    runtime_archive=
    for archive in "${runtime_archives[@]}"; do
        read -r digest _ < <(sha256sum "$archive")
        if [[ $digest == "$expected_digest" ]]; then runtime_archive="$archive"; break; fi
    done
    if [[ -z $runtime_archive ]]; then echo "Matching LLVM profile runtime missing" >&2; exit 1; fi
else
    test "${#runtime_archives[@]}" = 1
    runtime_archive="${runtime_archives[0]}"
fi
sha256sum "$runtime_archive" > "$out/profile-runtime.sha256"
bash scripts/build_openroad.sh "$@" \
    "--per_file_copt=$file_filter@-fprofile-generate,-fprofile-update=atomic" \
    --linkopt=-Wl,-u,__llvm_profile_runtime --linkopt="-Wl,$runtime_archive" \
    9>&- > "$out/build-gen.log" 2>&1
cp -L "$HW2_OPENROAD_SOURCE/bazel-bin/openroad" "$out/openroad-profgen"

run_case() {
    local name="$1" binary="$2" snapshot="$3" timing="$4" trace="$5"
    local worker
    worker="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["worker"])' "$snapshot/snapshot.json")"
    printf '%s\n' "$name" > "$out/state.txt"
    python3 scripts/time_command.py "$out/$name.kv" "$out/$name.log" -- \
        env -u LD_PRELOAD -u MALLOC_CONF \
        "${flags[@]}" HW2_DRT_HEURISTIC_NUMERATOR=2 HW2_DRT_FRONTIER_SLACK=0 \
        HW2_DRT_PROFILE="$timing" HW2_DRT_TRACE_PATHS="$trace" \
        HW2_WORKER_DUMP="$snapshot/dump" HW2_WORKER_NAME="$worker" \
        HW2_WORKER_DRC="$out/$name.drc.rpt" \
        "$binary" -exit -no_init "$snapshot/replay.tcl"
    grep -F 'End number of markers ' "$out/$name.log" > "$out/$name.markers"
    if [[ "$timing" == 1 ]]; then
        grep '^HW2_DRT_WORKER ' "$out/$name.log" > "$out/$name.profile"
    fi
    if [[ "$trace" == 1 ]]; then
        grep '^HW2_MAZE_TRACE ' "$out/$name.log" > "$out/$name.paths"
    fi
}

LLVM_PROFILE_FILE="$out/raw/maze-%p.profraw" \
    run_case training "$out/openroad-profgen" "$training" 0 0
profiles=("$out"/raw/*.profraw)
test -s "${profiles[0]}"
"$profdata" merge -o "$out/maze.profdata" "${profiles[@]}"
"$profdata" show "$out/maze.profdata" > "$out/profile-description.txt"
grep -Eq '^Total functions: [1-9][0-9]*$' "$out/profile-description.txt"

printf 'profile_use_build\n' > "$out/state.txt"
# The profile path is private to this run. Disable shared cache results for
# the action because it reads a local profile through a compiler argument.
bash scripts/build_openroad.sh "$@" \
    "--per_file_copt=$file_filter@-fprofile-use=$out/maze.profdata" \
    --noremote_accept_cached --remote_upload_local_results=false \
    9>&- > "$out/build-pgo.log" 2>&1
cp -L "$HW2_OPENROAD_SOURCE/bazel-bin/openroad" "$out/openroad-pgo"

run_case reference_trace "$reference" "$holdout" 1 1
run_case pgo_trace "$out/openroad-pgo" "$holdout" 1 1
cmp "$out/reference_trace.paths" "$out/pgo_trace.paths"
cmp "$out/reference_trace.markers" "$out/pgo_trace.markers"
cmp "$out/reference_trace.drc.rpt" "$out/pgo_trace.drc.rpt"
run_case reference_a "$reference" "$holdout" 1 0
run_case pgo_a "$out/openroad-pgo" "$holdout" 1 0
run_case pgo_b "$out/openroad-pgo" "$holdout" 1 0
run_case reference_b "$reference" "$holdout" 1 0
python3 scripts/summarize_drt_worker.py "$out" > "$out/compare.json"
printf 'finished\n' > "$out/state.txt"
