#!/usr/bin/env bash
# Independently measure geometric screening, L-pattern routing, and HPWL.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
out="$(realpath -m "${1:?new evidence directory}")"
bundle="$(realpath "${2:?source bundle}")"
rects="$(realpath "${3:?extracted rectangle directory}")"
hpwl="$(realpath "${4:?exported HPWL snapshot}")"
patterns="$(realpath "${5:?exported L-pattern fixture directory}")"
mkdir "$out"
trap 'rc=$?; printf "%s\n" "$rc" > "$out/run.exit"' EXIT
printf 'waiting_for_host\n' > "$out/state.txt"
exec 9>"$root/results/course-rerun.lock"
flock -x 9
export OMP_NUM_THREADS=2 OMP_DYNAMIC=FALSE
tar -xzf "$bundle" -C "$out"
sha256sum "$bundle" "$rects"/met{68,69,70}.txt "$hpwl" \
    "$patterns"/{endpoints,grid-active,lonly}.txt > "$out/input.sha256"

printf 'choosing_spacing_axis\n' > "$out/state.txt"
g++ -std=c++17 -O3 -fopenmp -Wall -Wextra -Werror \
    "$out/src/bench_spacing_axis.cpp" -o "$out/bench_spacing_axis"
for spec in '68 8192' '69 1024' '69 8192' '69 32768' '70 8192'; do
    read -r layer limit <<< "$spec"
    "$out/bench_spacing_axis" "$rects/met$layer.txt" 140 "$limit" \
        > "$out/axis-met$layer-$limit.log"
done

printf 'testing_cuda_spacing_row_scheduling\n' > "$out/state.txt"
for limit in 8192 32768; do
    build/bench_route_spacing "$rects/met69.txt" 140 "$limit" x \
        > "$out/scheduling-met69-$limit-x.log"
done

nvcc="${CUDA_HOME:-/usr/local/cuda}/bin/nvcc"
printf 'testing_lpattern_layer_parallelism\n' > "$out/state.txt"
"$nvcc" -std=c++17 -O3 -arch=sm_90 -Xcompiler=-pthread \
    "$out/src/bench_lpattern.cu" -o "$out/bench_lpattern"
"$out/bench_lpattern" --self-test > "$out/lpattern-self-test.log"
for subset in endpoints lonly; do
    "$out/bench_lpattern" "$patterns/$subset.txt" 2 11 "$patterns/grid-active.txt" \
        > "$out/lpattern-$subset.log"
done

printf 'testing_hpwl_fusion\n' > "$out/state.txt"
"$nvcc" -std=c++17 -O3 -arch=sm_90 -Xcompiler=-fopenmp -I "$root/src" \
    "$out/src/bench_hpwl_device.cu" "$out/src/hpwl_device.cu" -o "$out/bench_hpwl_device"
cat > "$out/hpwl-edge.txt" <<'DATA'
HW2_HPWL_V1
3
0
1 7 -3
2 -2147483648 2147483647 2147483647 -2147483648
DATA
"$out/bench_hpwl_device" "$out/hpwl-edge.txt" > "$out/hpwl-edge.json"
for trial in 1 2 3; do
    "$out/bench_hpwl_device" "$hpwl" > "$out/hpwl-$trial.json"
done
printf 'finished\n' > "$out/state.txt"
