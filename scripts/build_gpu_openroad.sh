#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
: "${HW2_OPENROAD_SOURCE:?set the isolated OpenROAD source directory}"
test -x "$HW2_OPENROAD_SOURCE/bazel-bin/openroad"
test -f "$root/setup/gpu-env.sh"
mkdir -p "$root/build" "$root/results"

# Preserve the source-built CPU executable before introducing the opt-in patch.
if [[ ! -e "$root/build/openroad-cpu" ]]; then
  if grep -q 'hw2SubgroupWidth' "$HW2_OPENROAD_SOURCE/src/gpl/src/gpu/gpuHpwlBackend.cpp"; then
    echo "CPU baseline was not saved before patching; rebuild/save it explicitly." >&2
    exit 1
  fi
  cp -L "$HW2_OPENROAD_SOURCE/bazel-bin/openroad" "$root/build/openroad-cpu"
fi
if ! grep -q 'hw2SubgroupWidth' "$HW2_OPENROAD_SOURCE/src/gpl/src/gpu/gpuHpwlBackend.cpp"; then
  patch --dry-run -d "$HW2_OPENROAD_SOURCE" -p1 < "$root/patches/custom-hpwl.patch"
  patch -d "$HW2_OPENROAD_SOURCE" -p1 < "$root/patches/custom-hpwl.patch"
fi
source "$root/setup/gpu-env.sh"
bash "$root/scripts/build_openroad.sh" --config=gpu "$@"
cp -L "$HW2_OPENROAD_SOURCE/bazel-bin/openroad" "$root/build/openroad-gpu"
"$root/build/openroad-cpu" -version > "$root/results/openroad-cpu-version.txt"
"$root/build/openroad-gpu" -version > "$root/results/openroad-gpu-version.txt"
