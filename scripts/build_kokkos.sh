#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
: "${HW2_OPENROAD_SOURCE:?set the isolated OpenROAD source directory}"
: "${HW2_DEP_SOURCE:?directory containing kokkos and kokkos-fft sources}"
ex="$(dirname "$(readlink -f "$HW2_OPENROAD_SOURCE/bazel-out")")"
ob="$(dirname "$(dirname "$ex")")"
clangxx=("$ob"/external/*llvm-toolchain-minimal-linux-amd64/bin/clang++)
glibc_h=("$ob"/external/llvm++glibc+glibc_headers_*/include)
kernel_h=("$ob"/external/llvm++kernel_headers+*/include)
libcxx_h="$ex/bazel-out/k8-opt/bin/external/llvm++llvm+llvm-project/libcxx/libcxx_headers_include_search_directory"
libcxxabi_h="$ex/bazel-out/k8-opt/bin/external/llvm++llvm+llvm-project/libcxxabi/libcxxabi_headers_include_search_directory"
for path in "${clangxx[0]}" "${glibc_h[0]}" "${kernel_h[0]}" "$libcxx_h" "$libcxxabi_h"; do
  test -e "$path" || { echo "Missing toolchain path: $path" >&2; exit 1; }
done
cuda="${OPENROAD_CUDA_PATH:-/usr/local/cuda-12.4}"
prefix="$root/setup/gpu-installed"
flags="--sysroot=/dev/null -isystem $libcxx_h -isystem $libcxxabi_h -isystem ${kernel_h[0]} -isystem ${glibc_h[0]} --cuda-path=$cuda -Wno-unknown-cuda-version -D_ALLOW_UNSUPPORTED_LIBCPP -stdlib=libc++"
common=(-DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_COMPILER="${clangxx[0]}"
  -DCMAKE_CXX_STANDARD=20 -DCMAKE_CXX_FLAGS="$flags"
  -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
  '-DCMAKE_CXX_ARCHIVE_CREATE=<CMAKE_AR> qc <TARGET> <OBJECTS>'
  '-DCMAKE_CXX_ARCHIVE_APPEND=<CMAKE_AR> q <TARGET> <OBJECTS>'
  '-DCMAKE_CXX_ARCHIVE_FINISH=<CMAKE_RANLIB> <TARGET>')
cmake -S "$HW2_DEP_SOURCE/kokkos" -B "$root/build/kokkos" "${common[@]}" \
  -DCMAKE_INSTALL_PREFIX="$prefix/kokkos" -DCUDAToolkit_ROOT="$cuda" \
  -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DKokkos_ENABLE_SERIAL=ON -DKokkos_ENABLE_CUDA=ON \
  -DKokkos_ENABLE_CUDA_CONSTEXPR=ON -DKokkos_ENABLE_DEPRECATED_CODE_4=ON \
  -DKokkos_ARCH_HOPPER90=ON -DKokkos_ENABLE_TESTS=OFF -DKokkos_ENABLE_EXAMPLES=OFF
if [[ "${1:-}" == --configure-only ]]; then exit 0; fi
cmake --build "$root/build/kokkos" --parallel 2
cmake --install "$root/build/kokkos"
# Only needed to configure the header-only FFT wrapper. The OpenROAD Bazel
# link uses its own pinned FFTW build; these paths are not linked into OpenROAD.
float_lib=(/nix/store/*-fftw-single-*/lib/libfftw3f.so)
test -f "${float_lib[0]}"
test -f "$root/setup/fftw/lib/libfftw3.so"
cmake -S "$HW2_DEP_SOURCE/kokkos-fft" -B "$root/build/kokkos-fft" "${common[@]}" \
  -DCMAKE_INSTALL_PREFIX="$prefix/kokkos-fft" -DKokkos_ROOT="$prefix/kokkos" \
  -DFFTW_INCLUDE_DIRS="$root/setup/fftw/include" \
  -DFFTW_FLOAT_LIB="${float_lib[0]}" -DFFTW_DOUBLE_LIB="$root/setup/fftw/lib/libfftw3.so" \
  -DKokkosFFT_ENABLE_FFTW=ON -DKokkosFFT_ENABLE_TESTS=OFF \
  -DKokkosFFT_ENABLE_EXAMPLES=OFF -DKokkosFFT_ENABLE_BENCHMARK=OFF
cmake --install "$root/build/kokkos-fft"
cat > "$root/setup/gpu-env.sh" <<EOF
export KOKKOS_ROOT='$prefix/kokkos'
export KOKKOS_FFT_ROOT='$prefix/kokkos-fft'
export OPENROAD_CUDA_PATH='$cuda'
export OPENROAD_CUDA_ARCH=sm_90
EOF
