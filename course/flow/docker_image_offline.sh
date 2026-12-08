#!/usr/bin/env bash
# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# docker_image_offline.sh —— 离线镜像搬运（H20 服务器不能上网时使用）
#
# 第 1 步（能上网的机器，如本地工作站）：
#   bash flow/docker_image_offline.sh save
#   → 拉取 efabless/openlane 并导出为 openlane_<tag>.tar.gz
# 第 2 步：用 U盘/内网 scp 把 tar.gz 拷到 H20 服务器
# 第 3 步（H20 服务器）：
#   bash flow/docker_image_offline.sh load openlane_<tag>.tar.gz
# 之后 bash flow/docker_run.sh 即可离线运行。
# =============================================================================
set -euo pipefail

FLOW_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$FLOW_DIR/env.config"

IMG="$DOCKER_IMAGE"
TAG="${IMG##*:}"
TAG="${TAG:-latest}"
TAR="openlane_${TAG}.tar.gz"

case "${1:-}" in
  save)
    echo "[save] 拉取 $IMG ..."
    docker pull "$IMG"
    echo "[save] 导出到 $TAR （镜像较大，耐心等待）..."
    docker save "$IMG" | gzip > "$TAR"
    echo "[save] 完成：$TAR  ($(du -h "$TAR" | cut -f1))"
    echo "下一步：把 $TAR 拷到服务器后执行  bash flow/docker_image_offline.sh load $TAR"
    ;;
  load)
    F="${2:-$TAR}"
    [ -f "$F" ] || { echo "ERROR: 找不到镜像包 $F"; exit 1; }
    echo "[load] 从 $F 导入 ..."
    gunzip -c "$F" | docker load
    docker image inspect "$IMG" >/dev/null \
        && echo "[load] OK：$IMG 已可用，直接 bash flow/docker_run.sh" \
        || { echo "WARN: 导入的镜像名与 env.config 的 DOCKER_IMAGE=$IMG 不一致，"
               echo "      请 docker images 查看实际 tag 并修改 env.config"; }
    ;;
  *)
    echo "用法: $0 save | load [tar.gz 路径]"
    exit 1
    ;;
esac
