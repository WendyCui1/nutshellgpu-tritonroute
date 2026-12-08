#!/usr/bin/env bash
# Run against the exact helper inserted in the OpenROAD translation unit.
set -euo pipefail
cd "$(dirname "$0")/.."
source_file=${1:?path to reference FlexGC_main.cpp}
shift
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
patch -s -o "$work/FlexGC_main.cpp" "$source_file" < patches/drt-short-area-events.patch
sed -n '/^static bool hasRoutedArea(/,/^}/p' "$work/FlexGC_main.cpp" > "$work/short_area_from_router.inc"
test -s "$work/short_area_from_router.inc"
"${CXX:-c++}" -std=c++17 -O2 "$@" -I"$work" tests/drt_short_area.cpp -o "$work/check"
"$work/check"
if [[ -n ${HW2_SHORT_FIXTURE:-} ]]; then "$work/check" "$HW2_SHORT_FIXTURE"; fi
