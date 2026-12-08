# NutShellGPU backend competition: H20 CUDA experiments

This project implements and evaluates CUDA acceleration for the OpenROAD
physical-design flow. It does not run CNN inference or FuncSim.

## Current status

The 24,275-cell NutShellGPU design ran from RTL to GDS in **681.83 s**
on the H20 server. The course timers sum to 679.54 s, including 473.15 s
for detailed routing. Placement used the CUDA HPWL backend and TritonRoute
ran on two CPU cores. Full-flow measurements (`results/drt-fresh-cuda-flow-evidence.tgz`)

Independent KLayout checks reported zero DRC items and matching LVS netlists.
WNS was −266.70 ns against the reference of −259.68 ns. The joint timing and
physical-quality check remains open, along with the 600 s wall-time target.
Quality records (`results/drt-fresh-cuda-quality-evidence.tgz`) ·
TritonRoute experiments (`results/HW2-TritonRoute-profile-20261205.md`)

## New implementation

`src/hpwl_cuda.cu` provides a transfer-inclusive module interface and six
experimental modes: one thread per net, one warp per net, hybrid high-fanout
scheduling, and the same three modes with pinned staging buffers. It retains
allocation across calls but includes each call's input copy and output copy.

`src/hpwl_device.cu` implements an indexed CSR kernel that consumes resident
coordinates and leaves bounding boxes on the device. Four subgroup sizes are
available (4, 8, 16, 32 threads per net). It fuses bounding-box generation with
64-bit HPWL accumulation, using one atomic addition per block. Only the scalar
total is copied back on each call, and the producer's CUDA stream is synchronized.

All variants preserve empty-net sentinels and promote coordinate subtraction
to 64 bits. Tests cover nonidentity pin indexing, extreme coordinates, high
fanout, incomplete blocks, and changing coordinates on a nondefault stream.

The teacher source already includes Kokkos GPU placement and resident device
buffers. Those are upstream features. The custom extension reuses them; it does
not claim to introduce GPU placement or residency to OpenROAD.

## Preliminary observations

On a previously generated real placement snapshot with 24,426 nets / 99,426 pins:

| Standalone scope | CPU CSR reference | CUDA | Observation |
|---|---:|---:|---|
| Coordinates uploaded and all boxes returned each call | 0.102271 ms | 0.168637 ms | Transfer overhead outweighs kernel benefit |
| Pinned staging, including host staging copies | 0.102271 ms | 0.190206 ms | Additional copies increase time |
| Resident inputs/boxes, scalar output each call | 0.099055 ms | 0.035291 ms | Candidate for integration |

These are medians from separate preliminary runs, not a matched full-flow
ablation. The CPU column uses a two-thread contiguous-CSR reference, not the
unmodified OpenROAD object-oriented implementation. The resident measurement
excludes a separately recorded cold setup and excludes validation-only bbox
mirrors. Original samples and exact scopes are in `results/*.json`.

## Local tests

```sh
python3 -m unittest discover -s tests -v
```

GPU-only tests are skipped on a machine without the CUDA build. The timing and
comparison tests require only the Python standard library.

## H20 module build and checks

```sh
bash scripts/build_cuda.sh
HW2_TEST_CUDA=1 python3 -m unittest discover -s tests -v
build/test_hpwl_device
```

Generate real geometry from a placed OpenDB file:

```sh
export HW2_ODB=/path/to/3_place.odb
export HW2_HPWL_DATA=/path/to/hpwl.txt
openroad -exit -no_init scripts/export_hpwl.tcl
build/bench_hpwl "$HW2_HPWL_DATA" build/libhw2_hpwl.so
build/bench_hpwl_device "$HW2_HPWL_DATA"
```

This exporter uses OpenDB ITerm average geometry and BTerm locations. It is a
module-scale test, not a trace of every internal placer iteration.

## OpenROAD integration

The local patch generator needs the complete teacher source, including files
named `BUILD` and the recorded submodules:

```sh
python3 scripts/make_hpwl_patch.py /path/to/openroad
cd /path/to/openroad
patch --dry-run -p1 < /path/to/this/project/patches/custom-hpwl.patch
patch -p1 < /path/to/this/project/patches/custom-hpwl.patch
```

The patch is opt-in. With a CUDA-enabled OpenROAD build:

```sh
# Matching CPU backend
ENABLE_GPU=0 openroad -exit placement.tcl

# Original teacher Kokkos GPU backend
env -u HW2_HPWL_SUBGROUP ENABLE_GPU=1 openroad -exit placement.tcl

# Custom fused HPWL backend; all other GPU operations remain upstream
ENABLE_GPU=1 HW2_HPWL_SUBGROUP=32 openroad -exit placement.tcl
```

At this stage these integration commands are prepared but not yet validated
end to end. Kokkos/CUDA and KokkosFFT dependencies are installed, and the custom
kernel also compiles with the same Clang toolchain used by OpenROAD. Build
scripts limit local compilation to two CPU resources and target H20 sm_90.
The fixed upstream cache relay is optional, owner-only, and TLS-transparent;
Bazel must retain `--remote_upload_local_results=false` and download validation.

## Measurement rules

`scripts/time_command.py` measures child completion with a monotonic clock and
records the actual exit status and peak RSS. It avoids the original shell
wrapper's five-second polling floor. Apply the same timing wrapper to both
matched paths; removing polling is not counted as a CUDA algorithm improvement.

`scripts/compare_results.py` rejects missing metrics, invalid times and mixed
timing scopes. Quality regressions or failed validation do not yield an accepted
speedup. Preserve original DRC/LVS results, including known failures. Final
placement and full-flow measurements must run without concurrent compilation.

The new H20 placement snapshot also passes exact bbox/HPWL comparison. Its
51-call resident microbenchmark has substantial outliers (the width-32 median
is 0.035590 ms, but its mean is 8.154500 ms). The preliminary median therefore
does not establish sustained throughput or an end-to-end benefit. All samples,
including outliers, must remain in the final analysis.

CUDA Compute Sanitizer cannot initialize in this container. A minimal program
that only calls `cudaGetDeviceCount` reproduces the same initialization error.
Native correctness tests pass, but this is **not** a sanitizer pass; the platform
GPU hooks have not been disabled or bypassed.

## Sequential H20 integration job

`scripts/continue_build.sh` waits for the recorded CPU build to finish, preserves
the pristine CPU executable, builds the opt-in CUDA extension, reruns tests,
and measures three placement modes in rotating order. It then runs fresh CPU
and custom-GPU full flows for gcd and NutShellGPU, serially, with validation
enabled and unchanged routing effort. It stops on a build or execution error.
This pipeline has been launched but has not completed.

Read its progress on H20:

```sh
cd /gemini/code/HW2-competition-h20-20261203
cat results/integration-state.txt
tail -n 20 results/build-cpu.log
tail -n 20 results/integration.log
```

To run a fresh full-flow case after the build:

```sh
python3 scripts/run_full_flow.py --course "$PWD/course" \
  --tool-env "$PWD/setup/course-env.sh" --openroad "$PWD/build/openroad-gpu" \
  --out "$PWD/results/manual-cpu" --mode cpu
python3 scripts/run_full_flow.py --course "$PWD/course" \
  --tool-env "$PWD/setup/course-env.sh" --openroad "$PWD/build/openroad-gpu" \
  --out "$PWD/results/manual-gpu" --mode custom_gpu
python3 scripts/course_results.py \
  results/manual-cpu/case results/manual-cpu/full.kv \
  results/manual-gpu/case results/manual-gpu/full.kv
```

The runner refuses to reuse an existing output directory. Its outer timer
measures complete command wall time, not the sum of selected stage durations.
The comparison exits with status 1 on rejected quality, preserving DRC/LVS
statuses and withholding an accepted speedup. An exit-zero pipeline execution
alone is not evidence of passing physical verification.

Reference: [course backend repository](https://gitee.com/gpuap/NutShellGPUbackend).
