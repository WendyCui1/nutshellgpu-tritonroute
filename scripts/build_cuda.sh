#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$root/build"
nvcc -std=c++17 -O3 -arch=sm_90 -Xcompiler=-fPIC -shared \
  "$root/src/hpwl_cuda.cu" "$root/src/hpwl_device.cu" -o "$root/build/libhw2_hpwl.so"
g++ -std=c++17 -O3 -fopenmp "$root/src/bench_hpwl.cpp" -ldl -o "$root/build/bench_hpwl"
nvcc -std=c++17 -O3 -arch=sm_90 "$root/tests/test_hpwl_device.cu" \
  -L"$root/build" -lhw2_hpwl -Xlinker -rpath -Xlinker "$root/build" \
  -o "$root/build/test_hpwl_device"
nvcc -std=c++17 -O3 -arch=sm_90 -Xcompiler=-fopenmp "$root/src/bench_hpwl_device.cu" \
  -L"$root/build" -lhw2_hpwl -Xlinker -rpath -Xlinker "$root/build" \
  -o "$root/build/bench_hpwl_device"
