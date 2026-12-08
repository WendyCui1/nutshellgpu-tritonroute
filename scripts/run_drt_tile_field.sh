#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
source_run=$(realpath "${1:?validated captured graphs}")
out=$(realpath -m "${2:?new output directory}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
test "$(cat "$source_run/run.exit")" = 0
echo building > "$out/state"
"${HW2_NVCC:-/usr/local/cuda/bin/nvcc}" -std=c++17 -O3 -arch=sm_90 tools/drt_static_potential.cu -o "$out/potential" > "$out/build.log" 2>&1
python3 - "$out/asymmetric.graph" <<'PY'
from pathlib import Path
import struct,sys,random
rng=random.Random(34)
x,y,z=19,11,6
n=x*y*z
words=[0x47525431,x,y,z,1,0,0]
for u in range(n):
    a,b,c=u%x,u//x%y,u//(x*y)
    words.append(int(u in (12,394,n-1)))
    valid=[a+1<x,a>0,b+1<y,b>0,c+1<z,c>0]
    words.extend(rng.randrange(100) if ok and rng.randrange(5)!=0 else 2**32-1 for ok in valid)
Path(sys.argv[1]).write_bytes(struct.pack('<%dI'%len(words),*words))
PY
for file in "$source_run/fixture.graph" "$out/asymmetric.graph"; do
  timeout 60 "$out/potential" "$file" block >> "$out/fixtures.log"
done
for stage in initial repair; do
  echo "$stage" > "$out/state"
  for rep in 1 2 3; do timeout 90 "$out/potential" "$source_run/$stage.graph" block; done > "$out/$stage.log"
done
echo passed > "$out/state"
