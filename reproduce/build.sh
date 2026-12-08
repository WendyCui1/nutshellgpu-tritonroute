#!/usr/bin/env bash
# Run in a dedicated Linux build workspace with a compatible H20 CUDA SDK.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
mkdir -p build results
scratch="$root/build/openroad-source"
pin=9e1c33ea9244067b3b901b6d5e8bb653c08886fc
phase=${1:?choose prepare, cpu, gpu or router}
if [[ "$phase" == prepare ]]; then
    mkdir "$scratch"
    git -C "$scratch" init
    git -C "$scratch" remote add origin https://github.com/The-OpenROAD-Project/OpenROAD.git
    git -C "$scratch" fetch --depth=1 origin "$pin"
    git -C "$scratch" checkout --detach FETCH_HEAD
    git -C "$scratch" submodule update --init --recursive
    cp -R "$root/reproduce/course-openroad-overrides/." "$scratch/"
    git -C "$scratch" apply --check "$root/patches/custom-hpwl.patch"
    git -C "$scratch" apply "$root/patches/custom-hpwl.patch"
    exit
fi
test "$(git -C "$scratch" rev-parse HEAD)" = "$pin"
cd "$scratch"
opts=(--config=opt --jobs=2 --local_resources=cpu=2 --local_resources=memory=6500 --remote_cache= --noremote_upload_local_results)
if [[ -n ${HW2_SLANG_TREE:-} ]]; then opts+=("--override_module=sv-lang=$HW2_SLANG_TREE"); fi
case "$phase" in
    cpu|gpu)
        # Build placement before installing the detailed-router overlay.
        if grep -q HW2_DRT_TARGET_GEOMETRY src/drt/src/dr/FlexGridGraph_maze.cpp; then
            echo 'Use the existing placement binary, or prepare a clean source tree.' >&2; exit 1
        fi
        if [[ "$phase" == gpu ]]; then opts+=(--config=gpu); fi
        "${BAZEL:-bazel}" build "${opts[@]}" :openroad
        cp -L bazel-bin/openroad "$root/build/openroad-$phase"
        ;;
    router)
        cp -R "$root/reproduce/router/src/." src/
        patch --fuzz=0 -p1 < "$root/patches/drt-target-axis-distances.patch"
        "${BAZEL:-bazel}" build "${opts[@]}" --features=-thin_lto \
            '--per_file_copt=.*src/drt/src/dr/FlexGridGraph_maze\.cpp@-march=native' :openroad
        cp -L bazel-bin/openroad "$root/build/openroad-router"
        cd "$root"
        sha256sum build/openroad-router > build/router.sha256
        ;;
    *) echo "Unknown phase: $phase" >&2; exit 2;;
esac
