#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
dest="$root/build/slang"
mkdir -p "$root/build"
mkdir "$dest"
git -C "$dest" init
git -C "$dest" remote add origin https://github.com/MikePopoloski/slang.git
git -C "$dest" fetch --depth=1 origin f04e81565793c768b747a8fd058f3e7aeceee1b5
git -C "$dest" checkout --detach FETCH_HEAD
cp -R "$root/setup/bazel-registry/modules/sv-lang/10.0.1-20260316-f04e8156/overlay/." "$dest/"
