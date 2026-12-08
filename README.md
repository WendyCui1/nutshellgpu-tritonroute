# Where to Spend Routing Effort

Cui Wenjun · College of Computer Sciences, UCAS

This repository contains the NutShellGPU experiment on exact maze search, violation-driven repair and per-net retry budgets in TritonRoute. The H20 executes a fused CUDA wirelength reduction during placement. Detailed routing runs on two CPU threads on the same server.

[Paper (PDF)](paper/TritonRoute-Cui-Wenjun.pdf) · [LaTeX](paper/main.tex) · [中文摘要](paper/abstract-zh.md) · [Course backend](https://gitee.com/gpuap/NutShellGPUbackend)

| Historical H20 result | Course CPU reference | Modified flow | Speedup |
|---|---:|---:|---:|
| Detailed routing, course stage | 3,200.88 s | 473.17 s | 6.76× |
| RTL through annotated GDS | 3,392.13 s | 679.54 s | 4.99× |

These were independent fresh runs. The second row sums the course stages through GDS annotation. Post-export Magic/KLayout DRC and LVS are outside that boundary. The final run had zero internal routing violations and unchanged synthesized cell count (24,275). Worst negative slack changed from −259.68 to −266.48 ns. The archived final-run record stops at the start of external verification. [Reference stage times](recorded/course-cpu/stage_time_summary.txt) · [Modified stage times](results/formal-dec07-through-gds-summary.txt)

## 1. Clone and run the portable checks

Run all commands from the repository root unless a command changes directories.

```sh
git clone https://github.com/WendyCui1/nutshellgpu-tritonroute.git
cd nutshellgpu-tritonroute
python3 -m unittest discover -s tests -v
tclsh tests/test_drt_stall_policy.tcl
python3 scripts/make_drt_course_stage.py course/flow/06_detail_route.tcl \
    reproduce/pilot/route.tcl /tmp/nutshell-stage-06.tcl \
    --min-access 2 --first-clip 5 --repair-clip 5 --reconnect-pg
```

The stage generator requires a new output filename. The tests cover command timing, course-stage generation, routing policy, backend selection and result parsing. The five CUDA tests require an H20 build. To run them on the server:

```sh
bash scripts/build_cuda.sh
HW2_TEST_CUDA=1 python3 -m unittest discover -s tests -v
build/test_hpwl_device
```

## 2. Prepare a Linux H20 environment

Use an x86-64 Linux H20 allocation with two available CPU cores, the course 9 GiB memory budget, CUDA and the course OpenLane tools and Sky130A PDK. The course image is pinned in [env.config](course/flow/env.config). The runtime needs GNU time, GNU coreutils, Bash, Python 3, Yosys, OpenROAD's runtime libraries, Magic, KLayout and the PDK at `/opt/pdk`. Building also needs Git, GNU patch, Bazel **9.1.1** (or Bazelisk), CUDA development headers, and network access to upstream source and the Bazel registries or an equivalent populated dependency cache. Build storage is separate from the timed run.

In a fresh course container mount this repository's **course/** directory at **/work**, or, in a dedicated development allocation where /work is unused, create the link below. Existing /work mounts should point to the same course tree. The wrappers and course Tcl scripts use this location.

```sh
test -e /work || ln -s "$PWD/course" /work
test "$PWD/course" -ef /work
nvidia-smi --query-gpu=name,driver_version --format=csv
command -v magic klayout yosys
test -d /opt/pdk/sky130A
mkdir -p runs
```

The run scripts source `setup/course-env.sh`. In an already activated course development shell the file can contain only a shell no-op: `test -f setup/course-env.sh || printf ':\n' > setup/course-env.sh`. Otherwise supply an environment file that activates the actual course tools, libraries and PDK. The original offline image installer is in [scripts/install_course_image.py](scripts/install_course_image.py).

## 3. Build placement and the measured router

The public build entry point creates a separate tree under `build/`. It pins OpenROAD at `9e1c33ea9244067b3b901b6d5e8bb653c08886fc` with its submodules. It restores the recorded course differences and applies the CUDA placement patch. The course flow itself derives from `gpuap/NutShellGPUbackend` at `d832f3b098ce9b6c016bac0ff02836f5a28f78eb`. [Source comparison](docs/build-provenance/matched-build-files.json)

```sh
bash reproduce/build.sh prepare
bash reproduce/prepare_slang.sh
export HW2_SLANG_TREE="$PWD/build/slang"
bash reproduce/build.sh cpu
```

For GPU placement, use Kokkos and KokkosFFT compiled against OpenROAD's Bazel LLVM/libc++ toolchain. A standard libstdc++ installation is ABI-incompatible. The pinned checkout contains the installation recipe in `build/openroad-source/docs/user/Bazel.md` under “GPU build”. If those libraries are already installed, set the following to their actual prefixes (example values shown):

```sh
export KOKKOS_ROOT=/usr/local/kokkos-libcxx
export KOKKOS_FFT_ROOT=/usr/local/kokkos-fft-libcxx
export OPENROAD_CUDA_PATH=/usr/local/cuda
export OPENROAD_CUDA_ARCH=sm_90
bash reproduce/build.sh gpu
bash reproduce/build.sh router
sha256sum -c build/router.sha256
```

The original course-container dependency builders are [build_fftw.sh](scripts/build_fftw.sh) and [build_kokkos.sh](scripts/build_kokkos.sh). They consume unpacked sources named `fftw`, `kokkos`, and `kokkos-fft` under `HW2_DEP_SOURCE`. Set `HW2_OPENROAD_SOURCE="$PWD/build/openroad-source"` after the CPU build. Run the FFTW and Kokkos scripts in that order, then source their generated `setup/gpu-env.sh` before building the GPU binary. The Kokkos helper expects the course image's single-precision FFTW installation. For other hosts use the pinned upstream Bazel recipe.

Build GPU placement before the router. The router step installs [seven recorded DRT source files](reproduce/router/src/drt/src), applies the [target-axis distance patch](patches/drt-target-axis-distances.patch), disables ThinLTO and enables `-march=native` only for `FlexGridGraph_maze.cpp`. Compile on the intended host. Runtime options are in [settings.env](reproduce/pilot/settings.env). The build records a checksum of the binary it actually produced. The measured run used a historical Bazel/toolchain cache, so different hosts need not produce identical binary bytes or wall times.

## 4. Run the course reference and the optimized design

Run each experiment alone under the same scheduler quota. For the reference use:

```sh
bash scripts/run_course_rerun.sh "$PWD/runs/reference"
cat runs/reference/cpu/timed/stage_time_summary.txt
```

This original script runs the course CPU path and a placement-only CUDA comparison with the standard router. It then runs their external checks. The reference for the paper is the **cpu/timed** stage summary.

For the optimized design:

```sh
bash reproduce/run.sh "$PWD/setup/course-env.sh" "$PWD/runs/optimized"
```

Use a new output directory for every invocation. This entry point starts from RTL with resume off. It selects two threads, four lanes, SIMT stack depth eight and 30% core utilization. Placement runs the fused CUDA HPWL kernel with one warp per net. The first three routing windows have widths 5, 5 and 7, with retry caps 1, 3 and 8. The first two repairs select nets by violation. Pin access uses a minimum of two, and power connections are reapplied after filler insertion.

The small pilot directory contains the original schedule, both flag files and two lines from its successful route log. The course wrapper checks those lines before launching. **The timed design is routed again**: this entry point does not read a previously routed ODB, DEF or GDS. The runner also checks the placement backend, router binary checksum, connectivity, internal violations and output files. It enables post-GDS validation.

## 5. Read the results

```sh
cat runs/optimized/metrics/time_detail_route.kv
grep -E 'HW2_DESIGN_IS_ROUTED|HW2_ROUTE_MARKERS' runs/optimized/logs/06_detail_route.log
cat runs/optimized/baseline_result.csv
ls -lh runs/optimized/gds/
python3 reproduce/through_gds.py runs/optimized
```

The last command adds exactly the 13 measured timer entries ending at annotation. It fails if a timer is missing. This preserves the paper's boundary even when a completed course summary also includes post-GDS verification. Inspect the actual DRC and LVS reports and slack in the **same** run directory. Whole-process `flow_wall.kv` also includes later verification. The ratio 6.76× compares the two fresh routing stages; the 2.04× result in the paper compares two router calls from the same global-routing checkpoint.

## Source and experiment map

| Directory | Contents |
|---|---|
| [src](src), [tools](tools), [tests](tests) | CUDA/C++ kernels, benchmarks, replay tools and regression checks |
| [reproduce](reproduce) | Public build/run entry points, recorded router source, exact policy and timer reader |
| [course](course) | Course Tcl flow, RTL, Sky130 reference inputs and backend integration |
| [patches](patches), [scripts](scripts), [workbench](workbench) | Source patches, generators, worker capture, profiling, ablations and historical build scripts |
| [archived-runs](archived-runs) | Run-specific scripts and paired summaries recovered from experiment archives |
| [setup](setup), [notices](notices) | Recovered build definitions, source provenance and upstream notices |
| [paper](paper) | Named PDF, LaTeX, Chinese abstract, three vector figures and their drawing script |

Start with the public entry points above. Historical experiment drivers preserve their original server directory names and may need the worker snapshots or implementation databases named in their scripts. To generate new snapshots, see [capture_drt_worker.py](scripts/capture_drt_worker.py). The repository distributes project source and configuration. External toolchains, full implementation databases and the original server filesystem are separate inputs.

To typeset the paper run `cd paper && latexmk -pdf main.tex` with the ACM `acmart` class installed (or use `tectonic main.tex`). The included PDF figures can be used directly. `python3 draw_figures.py` regenerates them with ReportLab.
