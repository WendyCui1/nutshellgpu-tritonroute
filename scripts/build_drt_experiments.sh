#!/usr/bin/env bash
# Build one isolated binary with baseline and experimental maze modes.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
out="$(realpath -m "${1:?new build evidence directory}")"
patch_file="$(realpath "${2:?maze patch}")"
shift 2
mkdir "$out"
trap 'rc=$?; printf "%s\n" "$rc" > "$out/run.exit"' EXIT
printf 'waiting_for_profiles\n' > "$out/state.txt"
exec 9>"$root/results/course-rerun.lock"
flock -x 9

printf 'restoring_isolated_source\n' > "$out/state.txt"
tree="$(mktemp -d /opt/hw2-drt.XXXXXX)"
export HW2_OPENROAD_SOURCE="$tree/openroad"
printf '%s\n' "$HW2_OPENROAD_SOURCE" > "$out/source.path"
tar -xzf setup/openroad-source.tar.gz -C "$tree"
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
patch --dry-run --batch --forward -d "$HW2_OPENROAD_SOURCE" -p1 < "$patch_file"
patch --batch --forward -d "$HW2_OPENROAD_SOURCE" -p1 < "$patch_file"

printf 'building_openroad\n' > "$out/state.txt"
# Disable ThinLTO to shorten this experiment build. Both timed variants use it.
# Do not give the long-lived Bazel server a copy of the experiment lock.
bash scripts/build_openroad.sh --features=-thin_lto "$@" > "$out/build.log" 2>&1 9>&-
cp -L "$HW2_OPENROAD_SOURCE/bazel-bin/openroad" "$out/openroad-drt"
"$out/openroad-drt" -version > "$out/version.txt"
sha256sum "$patch_file" "$out/openroad-drt" > "$out/binary.sha256"
printf 'finished\n' > "$out/state.txt"
