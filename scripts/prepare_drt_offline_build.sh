#!/usr/bin/env bash
# Restore the measured router's source and verify the offline BCR snapshot.
set -euo pipefail
cd "$(dirname "$0")/.."
project=$PWD
out=$(realpath -m "${1:?new evidence directory}")
mkdir "$out"
trap 'echo $? > "$out/run.exit"' EXIT
echo queued > "$out/state"
exec 9>results/course-rerun.lock
flock -x 9
tree=$(mktemp -d /tmp/hw2-offline-drt.XXXXXX)
echo "$tree" > "$out/tree"
echo restoring > "$out/state"
tar -xzf setup/openroad-source.tar.gz -C "$tree"
src=$tree/openroad
for archive in recovered-build-files.tar.gz recovered-matched-build-files.tgz; do
    tar -xzf "setup/$archive" -C "$src"
done
mkdir -p "$src/src/sta" "$src/third-party/slang-elab" "$tree/slang" "$tree/registry"
tar -xzf setup/opensta.tar.gz --strip-components=1 -C "$src/src/sta"
tar -xzf setup/yosys-slang.tar.gz --strip-components=1 -C "$src/third-party/slang-elab"
tar -xzf setup/slang-verified-source.tar.gz -C "$tree/slang"
cp -R setup/bazel-registry/modules/sv-lang/*/overlay/. "$tree/slang/"
tar -xzf setup/hw2-bcr-meta-verified-v1.tgz -C "$tree/registry"
python3 - "$src" "$tree/registry" > "$out/verification.log" <<'PY'
import base64
import hashlib
import json
from pathlib import Path
import shutil
import sys
src, registry = map(Path, sys.argv[1:])
for name in json.loads(Path('setup/upstream-executable-paths.json').read_text()):
    path = src / name
    if path.is_file() and not path.is_symlink():
        path.chmod(path.stat().st_mode | 0o111)
records = json.loads((src/'MODULE.bazel.lock').read_text())['registryFileHashes']
shutil.copyfile(src/'MODULE.bazel.lock',src.parent/'course-original.lock')
overlays = 0
for url, digest in records.items():
    prefix = 'https://bcr.bazel.build/'
    if not url.startswith(prefix):
        raise ValueError(url)
    path = registry / url[len(prefix):]
    if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        raise ValueError(f'registry checksum mismatch: {path}')
    if path.name == 'source.json':
        meta = json.loads(path.read_text())
        for section in ('overlay', 'patches'):
            for name, integrity in meta.get(section, {}).items():
                blob = (path.parent/section/name).read_bytes()
                algorithm, encoded = integrity.split('-', 1)
                value = hashlib.new(algorithm, blob).digest()
                if value != base64.b64decode(encoded, validate=True):
                    raise ValueError(f'overlay checksum mismatch: {name}')
                dest = src.parent/'repocache/content_addressable'/algorithm/value.hex()/'file'
                dest.parent.mkdir(parents=True, exist_ok=True)
                if not dest.exists():
                    dest.write_bytes(blob)
                overlays += 1
formal = Path('results/drt-formal-source-v1')
files = sorted(p for p in formal.rglob('*') if p.suffix in ('.cpp','.h') and not p.name.startswith('.'))
if len(files) != 7:
    raise ValueError('incomplete formal DRT snapshot')
for p in files:
    shutil.copyfile(p, src/p.relative_to(formal))
    print(hashlib.sha256(p.read_bytes()).hexdigest(),p.relative_to(formal))
print('verified registry records',len(records))
print('verified overlays and patches for selected modules',overlays)
PY
cd "$src"
echo probing > "$out/state"
"$project/setup/bazel" --batch help build --long > "$out/build-options" 2> "$out/help.log"
echo prepared > "$out/state"
