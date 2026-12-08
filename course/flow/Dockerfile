# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# Dockerfile —— 固定全流程工具链版本（yosys/openroad/magic/netgen + sky130 PDK）
# 构建（仓库根目录）：docker build -f flow/Dockerfile -t nutshellgpu-flow:local .
# 运行方式见 flow/docker_run.sh。脚本与 RTL 通过 volume 挂载，不烘焙进镜像。
# =============================================================================
ARG OPENLANE_TAG=2024.09.22
FROM efabless/openlane:${OPENLANE_TAG}

# /usr/bin/time 用于交叉验证 run_all 的 /proc RSS 采样（缺失也不影响主流程）
USER root
RUN apt-get update && apt-get install -y --no-install-recommends time \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /work
