#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
: "${HW2_OPENROAD_SOURCE:?set the isolated OpenROAD source directory}"
cd "$HW2_OPENROAD_SOURCE"
test -f src/sta/BUILD.bazel
# SSH reverse SOCKS forwarding is loopback-only. No credentials in this script.
proxy="${HW2_BUILD_PROXY:-socks5h://127.0.0.1:18808}"
export ALL_PROXY="$proxy"
"$root/setup/bazel" \
  --host_jvm_args=-DsocksProxyHost=127.0.0.1 \
  --host_jvm_args=-DsocksProxyPort=18808 \
  build --config=opt --jobs=32 --local_resources=cpu=2 --local_resources=memory=6500 \
  --remote_cache= --remote_upload_local_results=false --disk_cache= \
  --registry="file://$root/setup/bazel-registry" --registry=https://bcr.bazel.build \
  --repo_env="ALL_PROXY=$proxy" \
  --repo_env=GIT_CONFIG_COUNT=1 --repo_env=GIT_CONFIG_KEY_0=http.proxy \
  --repo_env="GIT_CONFIG_VALUE_0=$proxy" "$@" :openroad
