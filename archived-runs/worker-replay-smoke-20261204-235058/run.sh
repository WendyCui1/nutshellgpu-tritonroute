set -euo pipefail
cd "$HW2_WORKER_CASE"
trap 'echo $? > run.exit' EXIT
"$HW2_OPENROAD_EXE" -exit -no_init dump.tcl > dump.log 2>&1
set -- dump/worker*/worker.bin
test -s "$1"
export HW2_WORKER_DIR="$(basename "$(dirname "$1")")"
printf '%s\n' "$HW2_WORKER_DIR" > worker.txt
env -u LD_PRELOAD -u MALLOC_CONF HW2_ALLOCATOR_MODE=glibc "$HW2_OPENROAD_EXE" -exit -no_init replay.tcl > glibc.log 2>&1
env -u LD_PRELOAD -u MALLOC_CONF HW2_ALLOCATOR_MODE=jemalloc LD_PRELOAD="$HW2_WORKER_LIB" "$HW2_OPENROAD_EXE" -exit -no_init replay.tcl > jemalloc.log 2>&1
if [[ -e glibc.drc.rpt || -e jemalloc.drc.rpt ]]; then
    cmp glibc.drc.rpt jemalloc.drc.rpt
fi
sed -n '/End number of markers /p' glibc.log > glibc.worker
sed -n '/End number of markers /p' jemalloc.log > jemalloc.worker
test -s glibc.worker
cmp glibc.worker jemalloc.worker
