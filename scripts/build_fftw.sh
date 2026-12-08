#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
: "${HW2_DEP_SOURCE:?directory containing extracted fftw source}"
# CMake avoids the slow Autotools per-directory depfile initialization on this
# container. Build on temporary storage; install only the small result tree.
cmake -S "$HW2_DEP_SOURCE/fftw" -B "$HW2_DEP_SOURCE/fftw-cmake-make" \
  -G "Unix Makefiles" -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$root/setup/fftw" -DBUILD_TESTS=OFF -DBUILD_SHARED_LIBS=ON
cmake --build "$HW2_DEP_SOURCE/fftw-cmake-make" --parallel 2
cmake --install "$HW2_DEP_SOURCE/fftw-cmake-make"
