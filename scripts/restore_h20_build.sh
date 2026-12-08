#!/usr/bin/env bash
# Rehydrate a fresh H20 container using the archives kept on its project disk.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
export HW2_OPENROAD_SOURCE=/opt/hw2-cuda-build/openroad
record=results/recovery-state.txt
trap 'code=$?; printf "%s\n" "$code" > results/recovery-preflight.exit' EXIT

printf 'restoring course tools and Sky130 PDK\n' > "$record"
python3 setup/install_course_image.py setup/openlane_2024.09.22.tar \
  /opt/hw2-course-root-20261203 setup/course-env.sh
if [[ ! -e /work && ! -L /work ]]; then
  ln -s "$root/course" /work
fi
test "$(readlink -f /work)" = "$root/course"

printf 'restoring OpenROAD source and recorded submodules\n' > "$record"
mkdir -p "$(dirname "$HW2_OPENROAD_SOURCE")"
tar -xzf setup/openroad-source.tar.gz -C "$(dirname "$HW2_OPENROAD_SOURCE")"
tar -xzf setup/recovered-build-files.tar.gz -C "$HW2_OPENROAD_SOURCE"
tar -xzf setup/recovered-matched-build-files.tgz -C "$HW2_OPENROAD_SOURCE"
mkdir -p "$HW2_OPENROAD_SOURCE/src/sta" "$HW2_OPENROAD_SOURCE/third-party/slang-elab"
tar -xzf setup/opensta.tar.gz --strip-components=1 -C "$HW2_OPENROAD_SOURCE/src/sta"
tar -xzf setup/yosys-slang.tar.gz --strip-components=1 -C "$HW2_OPENROAD_SOURCE/third-party/slang-elab"
python3 - "$HW2_OPENROAD_SOURCE" <<'PY'
import json
from pathlib import Path
import sys

source = Path(sys.argv[1])
for name in json.loads(Path('setup/upstream-executable-paths.json').read_text()):
    path = source / name
    if path.is_file() and not path.is_symlink():
        path.chmod(path.stat().st_mode | 0o111)
PY
for path in core.h descriptor_registry.h heatMap.h; do
  test -s "$HW2_OPENROAD_SOURCE/src/web/include/web/$path"
done
test -s "$HW2_OPENROAD_SOURCE/src/pdn/src/polygon.h"
bash -c 'grep -qF "\"src/polygon.h\"" "$HW2_OPENROAD_SOURCE/src/pdn/BUILD"'
bash -c 'source setup/course-env.sh; openroad -version'
patch --dry-run -d "$HW2_OPENROAD_SOURCE" -p1 < patches/custom-hpwl.patch

printf 'starting source build and queued comparisons\n' > "$record"
python3 - <<'PY'
import os
from pathlib import Path
import subprocess

root = Path.cwd()
results = root / 'results'
for name in ('build-cpu.log', 'build-cpu.exit', 'build-cpu.pid', 'integration.log',
             'integration.exit', 'integration.pid', 'integration-state.txt'):
    path = results / name
    if path.exists():
        path.rename(results / ('previous-container-' + name))

def launch(command, tag):
    with (results / f'{tag}.log').open('wb') as log:
        process = subprocess.Popen(command, cwd=root, stdin=subprocess.DEVNULL,
                                   stdout=log, stderr=subprocess.STDOUT,
                                   start_new_session=True)
    (results / f'{tag}.pid').write_text(f'{process.pid}\n')
    return process

relay = launch(['python3', 'scripts/cache_socket_relay.py', '/tmp/hw2-bazel-cache.sock'],
               'cache-relay')
import time
for _ in range(40):
    if Path('/tmp/hw2-bazel-cache.sock').is_socket():
        break
    if relay.poll() is not None:
        raise RuntimeError('Cache relay failed to start')
    time.sleep(0.25)
else:
    raise RuntimeError('Cache relay did not create its socket')

options = [
    '--remote_cache=https://bazel.precisioninno.com',
    '--remote_proxy=unix:/tmp/hw2-bazel-cache.sock',
    '--remote_upload_local_results=false',
    '--remote_verify_downloads=true',
    '--remote_max_connections=8', '--remote_timeout=15s', '--remote_retries=1',
]
launch(['bash', '-c',
        'bash scripts/build_openroad.sh "$@"; code=$?; echo "$code" > results/build-cpu.exit; exit "$code"',
        'cpu-build', *options], 'build-cpu')
launch(['bash', 'scripts/continue_build.sh'], 'integration')
PY
printf 'OpenROAD build launched\n' > "$record"
