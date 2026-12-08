#!/usr/bin/env bash
# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# docker_run.sh —— 宿主机入口：在 H20 服务器上以 2 核 / 9GB 限制启动全流程
# 用法（在仓库根目录）：
#   bash flow/docker_run.sh                 # 正式设计
#   SMOKE=1 bash flow/docker_run.sh         # gcd 冒烟
#   RESUME=0 bash flow/docker_run.sh        # 不续跑，从头重跑
#   ONLY=detail_route bash flow/docker_run.sh
# =============================================================================
set -euo pipefail

FLOW_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HOST_REPO="$(cd "$FLOW_DIR/.." && pwd)"

# demo 覆盖钩子：source env.config 前先捕获外部 export 的值（env.config 本身冻结不动）。
# 用法（仓库根目录）：
#   CORE_UTIL=30 KEEP_HIER=1 BASELINE_DIR=/work/baseline_demo SKIP_VALIDATE=1 \
#     bash flow/docker_run.sh
CORE_UTIL_EXT="${CORE_UTIL:-}"
RTL_RF_REGS_EXT="${RTL_RF_REGS:-}"
RTL_IMEM_SIZE_EXT="${RTL_IMEM_SIZE:-}"
RTL_NUM_LANES_EXT="${RTL_NUM_LANES:-}"
RTL_SIMT_STACK_DEPTH_EXT="${RTL_SIMT_STACK_DEPTH:-}"
BASELINE_DIR_EXT="${BASELINE_DIR:-}"
WORK_DIR_EXT="${WORK_DIR:-}"
KEEP_HIER_EXT="${KEEP_HIER:-}"
SKIP_VALIDATE_EXT="${SKIP_VALIDATE:-}"
FENCE_EXT="${FENCE:-}"
DRT_END_ITER_EXT="${DRT_END_ITER:-}"

# shellcheck source=/dev/null
source "$FLOW_DIR/env.config"

IMG="$DOCKER_IMAGE"
if ! docker image inspect "$IMG" >/dev/null 2>&1; then
    echo "[docker] 本地没有 $IMG，尝试拉取（离线服务器会失败）..."
    if ! docker pull "$IMG"; then
        echo "=============================================================="
        echo "ERROR: 拉取失败。若服务器不能上网，请走离线导入："
        echo "  1) 在能上网的机器执行:  bash flow/docker_image_offline.sh save"
        echo "  2) 把生成的 openlane_*.tar.gz 拷到本服务器（U盘/内网 scp）"
        echo "  3) 在本服务器执行:      bash flow/docker_image_offline.sh load openlane_*.tar.gz"
        echo "若管理员已预装其他 tag 的镜像，改 flow/env.config 的 DOCKER_IMAGE 即可。"
        exit 1
    fi
fi

# 镜像 digest 软校验（从 tar 导入的镜像可能无 RepoDigests，跳过即可）
if [ -n "${DOCKER_DIGEST:-}" ]; then
    digests=$(docker image inspect "$IMG" --format '{{range .RepoDigests}}{{.}} {{end}}' 2>/dev/null || true)
    if [ -n "$digests" ] && ! grep -q "$DOCKER_DIGEST" <<<"$digests"; then
        echo "WARN: 本地镜像 digest 与 env.config 不一致（$digests）——若从 tar 导入可忽略"
    fi
fi

# docker --env-file：过滤注释/空行；env.config 内值都是字面量（禁止 $VAR 展开）
ENVF=$(mktemp)
grep -vE '^[[:space:]]*(#|$)' "$FLOW_DIR/env.config" > "$ENVF"
trap 'rm -f "$ENVF"' EXIT

echo "[docker] $IMG  cpus=$FLOW_THREADS mem=${MEM_LIMIT_GB}g  repo=/work"
docker run --rm \
    --cpus "$FLOW_THREADS" --memory "${MEM_LIMIT_GB}g" --memory-swap "${MEM_LIMIT_GB}g" \
    --env-file "$ENVF" \
    -e SMOKE="${SMOKE:-0}" -e RESUME="${RESUME:-1}" -e ONLY="${ONLY:-}" \
    -e CORE_UTIL_EXT="$CORE_UTIL_EXT" -e RTL_RF_REGS_EXT="$RTL_RF_REGS_EXT" \
    -e RTL_IMEM_SIZE_EXT="$RTL_IMEM_SIZE_EXT" -e RTL_NUM_LANES_EXT="$RTL_NUM_LANES_EXT" \
    -e RTL_SIMT_STACK_DEPTH_EXT="$RTL_SIMT_STACK_DEPTH_EXT" \
    -e BASELINE_DIR_EXT="$BASELINE_DIR_EXT" \
    -e WORK_DIR_EXT="$WORK_DIR_EXT" -e KEEP_HIER_EXT="$KEEP_HIER_EXT" \
    -e SKIP_VALIDATE_EXT="$SKIP_VALIDATE_EXT" -e FENCE_EXT="$FENCE_EXT" \
    -e DRT_END_ITER_EXT="$DRT_END_ITER_EXT" \
    -v "$HOST_REPO":/work \
    -w /work/flow \
    "$IMG" bash ./run_all.sh "$@"
