#!/usr/bin/env bash
# Use the verified local registry, toolchains and input archives on the H20.
set -euo pipefail
project=$(cd "$(dirname "$0")/.." && pwd)
tree=${1:?path to the prepared offline tree}
shift
cd "$tree/openroad"
exec "$project/setup/bazel" build --config=opt --jobs=2 --local_resources=cpu=2 \
  --local_resources=memory=6500 --remote_cache= --noremote_upload_local_results \
  --repository_disable_download --registry="file://$tree/registry" \
  --repository_cache="$tree/repocache" --distdir="$tree/distdir" \
  --repo_env=BAZEL_HTTP_RULES_URLS_AS_DEFAULT_CANONICAL_ID=0 \
  --override_module="sv-lang=$tree/slang" --override_module="qt-bazel=$tree/qt" \
  --override_module="bazel-orfs=$tree/bazel-orfs" \
  --override_module="bazel-orfs-verilog=$tree/bazel-orfs/verilog" \
  --features=-thin_lto "$@" :openroad
