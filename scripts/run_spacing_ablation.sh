#!/usr/bin/env bash
# Wait for other project workloads, then benchmark only geometry prefiltering.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
fixture="$(realpath "${1:?rectangle fixture directory}")"
result="$(realpath -m "${2:?new evidence directory}")"
mkdir "$result"
trap 'rc=$?; printf "%s\n" "$rc" > "$result/run.exit"' EXIT
printf 'waiting_for_exclusive_host_resources\n' > "$result/state.txt"
exec 9>"$root/results/course-rerun.lock"
flock -x 9
printf 'testing_geometry_only\n' > "$result/state.txt"
export OMP_NUM_THREADS=2
sha256sum build/bench_route_spacing "$fixture"/met{68,69,70}.txt > "$result/input.sha256"
for spec in '68 8192' '69 1024' '69 8192' '69 32768' '70 8192'; do
    read -r layer limit <<< "$spec"
    for axis in x y; do
        build/bench_route_spacing "$fixture/met$layer.txt" 140 "$limit" "$axis" \
            > "$result/met$layer-$limit-$axis.log"
    done
    # The interval index may produce different work sizes, but the exact
    # geometry relation is symmetric under swapping the axes.
    x_count="$(awk -F'close_pairs=' '/^rectangles=/{print $2+0}' "$result/met$layer-$limit-x.log")"
    y_count="$(awk -F'close_pairs=' '/^rectangles=/{print $2+0}' "$result/met$layer-$limit-y.log")"
    test -n "$x_count"
    test "$x_count" = "$y_count"
done
printf 'finished\n' > "$result/state.txt"
