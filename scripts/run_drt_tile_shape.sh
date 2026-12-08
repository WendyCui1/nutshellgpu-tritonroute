#!/usr/bin/env bash
# Evaluate equal-thread tile shapes on the same two captured maze graphs.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(realpath -m "${1:?new result directory}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
src=results/drt-static-potential-v1
fixture=results/drt-tile-field-v1/asymmetric.graph
test "$(cat "$src/run.exit")" = 0
test "$(cat results/drt-tile-field-v1/run.exit)" = 0
sha256sum "$src"/{fixture,initial,repair}.graph "$fixture" > "$out/inputs.sha256"
mkdir "$out/tools"
cp tools/{drt_tile_field.cuh,drt_static_potential.cu} "$out/tools/"
shapes=(8x8 16x4 4x16)
for shape in "${shapes[@]}"; do
    echo "building $shape" > "$out/state"
    "${HW2_NVCC:-/usr/local/cuda/bin/nvcc}" -arch=sm_90 -O3 -std=c++17 \
      -DHW2_TILE_X="${shape%x*}" -DHW2_TILE_Y="${shape#*x}" \
      "$out/tools/drt_static_potential.cu" -o "$out/field-$shape" > "$out/$shape.build.log" 2>&1
    for graph in "$src/fixture.graph" "$fixture"; do
        timeout 60 "$out/field-$shape" "$graph" block >> "$out/$shape.fixtures.log"
    done
done
for stage in initial repair; do
    for rotation in 0 1 2; do
        for pos in 0 1 2; do
            shape=${shapes[$(((pos + rotation) % 3))]}
            echo "$stage $rotation $shape" > "$out/state"
            timeout 90 "$out/field-$shape" "$src/$stage.graph" block >> "$out/$stage-$shape.log"
        done
    done
done
echo passed > "$out/state"
