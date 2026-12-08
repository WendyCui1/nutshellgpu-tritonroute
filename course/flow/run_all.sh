#!/usr/bin/env bash
# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ict.ac.cn), Trae CN
# run_all.sh —— NutShellGPUbackend RTL->GDS->DRC/LVS 全流程入口（容器内执行）
# 用法：
#   ./run_all.sh                 # 从第一个缺失产物的阶段续跑（默认 RESUME=1）
#   RESUME=0 ./run_all.sh        # 强制全部重跑
#   SMOKE=1 ./run_all.sh         # 用 ORFS 自带 gcd 小设计冒烟（约几分钟）
#   ONLY=detail_route ./run_all.sh   # 只重跑某阶段（计时标签名，产物依赖需已存在）
# 每阶段：wall-clock 耗时 + 峰值 RSS 写入 baseline/metrics/time_<tag>.kv
# =============================================================================
set -euo pipefail

FLOW_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# set -a：source 进来的变量全部 export，yosys/openroad/magic 才能用 $::env(...) 读到
set -a
# shellcheck source=/dev/null
source "$FLOW_DIR/env.config"
set +a

# demo 覆盖钩子：docker_run.sh 经 -e 传入的 *_EXT 非空时覆盖 env.config（env.config 冻结不动）
for _v in CORE_UTIL RTL_RF_REGS RTL_IMEM_SIZE RTL_NUM_LANES RTL_SIMT_STACK_DEPTH BASELINE_DIR WORK_DIR KEEP_HIER SKIP_VALIDATE FENCE DRT_END_ITER; do
    eval "_ext=\${${_v}_EXT:-}"
    if [ -n "$_ext" ]; then eval "$_v=\"\$_ext\""; export "$_v"; fi
done
# demo 用独立 BASELINE_DIR 时，WORK_DIR 默认跟随隔离，避免写坏学生 baseline 的 work/
if [ -n "${BASELINE_DIR_EXT:-}" ] && [ -z "${WORK_DIR_EXT:-}" ]; then
    WORK_DIR="$BASELINE_DIR/work"; export WORK_DIR
fi

# 冒烟模式：换成 ORFS gcd，时钟 1.1ns，不走裁剪闸门
SMOKE="${SMOKE:-0}"
if [ "$SMOKE" = "1" ]; then
    export RTL_TOP=gcd
    export CLOCK_PERIOD_NS=1.1
    export SMOKE
fi
export RTL_TOP CLOCK_PERIOD_NS

RESUME="${RESUME:-1}"
ONLY="${ONLY:-}"

LOGS="$BASELINE_DIR/logs"; RPT="$BASELINE_DIR/rpt"; NET="$BASELINE_DIR/netlist"
DEF="$BASELINE_DIR/def"; GDS="$BASELINE_DIR/gds"; MET="$BASELINE_DIR/metrics"
WORK="$WORK_DIR"
mkdir -p "$LOGS" "$RPT" "$NET" "$DEF" "$BASELINE_DIR/guide" "$BASELINE_DIR/spef" \
         "$GDS" "$MET" "$WORK"

# 设计切换保护：synth.v 的顶层模块名必须与当前 RTL_TOP 一致。
# 不一致（如先冒烟 gcd 再跑正式设计）说明 baseline 是旧设计留下的，自动清空重跑，
# 否则 RESUME=1 会错用旧网表/旧 odb 直接"跳过"到错误结果
if [ -s "$NET/synth.v" ] && ! grep -q "module $RTL_TOP\b" "$NET/synth.v" 2>/dev/null; then
    echo "[info] baseline/netlist/synth.v 不属于 $RTL_TOP（旧设计产物），清空 baseline 从头跑"
    rm -rf "$BASELINE_DIR"
    mkdir -p "$LOGS" "$RPT" "$NET" "$DEF" "$BASELINE_DIR/guide" "$BASELINE_DIR/spef" \
             "$GDS" "$MET" "$WORK"
fi

for t in yosys openroad magic netgen klayout; do
    command -v "$t" >/dev/null || { echo "ERROR: 容器内找不到 $t"; exit 1; }
done
[ -f "$RTL_DIR/rtl.f" ] || [ "$SMOKE" = "1" ] || { echo "ERROR: 找不到 $RTL_DIR/rtl.f"; exit 1; }

# ---- 计时 + 峰值 RSS（5 秒采样 /proc/pid/status VmHWM）----
run_timed() {
    local tag="$1"; local log="$2"; shift 2
    local kv="$MET/time_$tag.kv"
    if [ -n "$ONLY" ] && [ "$ONLY" != "$tag" ]; then
        echo "[skip] $tag (ONLY=$ONLY)"
        return 0
    fi
    echo "=============================================================="
    echo "[run] $tag  -> $log"
    local start end sec pid maxrss v
    start=$(date +%s.%N)
    "$@" >"$log" 2>&1 &
    pid=$!
    maxrss=0
    while kill -0 "$pid" 2>/dev/null; do
        v=$(awk '/VmHWM/{print $2}' /proc/$pid/status 2>/dev/null || echo 0)
        [ "${v:-0}" -gt "$maxrss" ] && maxrss=$v
        sleep 5
    done
    if ! wait "$pid"; then
        echo "ERROR: 阶段 $tag 失败，末尾日志："
        tail -n 40 "$log"
        echo "修正后直接重跑本脚本即可从断点续跑（RESUME=1 默认开启）"
        exit 1
    fi
    end=$(date +%s.%N)
    sec=$(awk -v a="$start" -v b="$end" 'BEGIN{printf "%.2f", b-a}')
    echo "elapsed_s=$sec" >"$kv"
    echo "rss_kb=$maxrss" >>"$kv"
    echo "[ok ] $tag  ${sec}s  peak ${maxrss} kB"
}

skip_done() {  # skip_done <产物> ；存在且 RESUME=1 则跳过；ONLY 模式强制重跑目标阶段
    [ -n "$ONLY" ] && return 1
    [ "$RESUME" = "1" ] && [ -s "$1" ] && { echo "[skip] $1 已存在（RESUME=1）"; return 0; }
    return 1
}

# ---- 01 逻辑综合 ----
s01() {
    skip_done "$NET/synth.v" && return 0
    STAGE=01_synth run_timed synth "$LOGS/01_synth.log" yosys -p "tcl $FLOW_DIR/01_synth.tcl"
    if [ "$SMOKE" != "1" ]; then
        local cells
        cells=$(grep -oE 'Number of cells:[^0-9]*[0-9]+' "$LOGS/01_synth.log" | tail -1 | grep -oE '[0-9]+' || true)
        echo "total_cells=${cells:-NA}" >"$MET/01_synth.kv"
        if [ -n "${cells:-}" ] && [ "$cells" -gt "$SYNTH_CELL_GATE" ]; then
            echo "=============================================================="
            echo "ERROR: 综合实例数 $cells > 闸门 $SYNTH_CELL_GATE，10GB 内存大概率跑不通 P&R"
            echo "请把 env.config 的 RTL_RF_REGS/RTL_IMEM_SIZE 调小（如 8/32）后重跑"
            exit 1
        fi
    fi
}

# ---- 02..09 OpenROAD 阶段（odb 链条）----
oa() {  # oa <阶段名> <脚本名> <关键产物>；计时标签去掉 NN_ 前缀与 CSV 列对齐
    local tag="$1" script="$2" out="$3"
    skip_done "$out" && return 0
    local mtag="${tag#??_}"
    STAGE="$tag" run_timed "$mtag" "$LOGS/$tag.log" \
        openroad -exit -no_init "$FLOW_DIR/$script"
}

s02() { oa 02_floorplan     02_floorplan.tcl      "$WORK/2_floorplan.odb"; }
s03() { oa 03_placement     03_placement.tcl      "$WORK/3_place.odb"; }
s04() { oa 04_cts           04_cts.tcl            "$WORK/4_cts.odb"; }
s05() { oa 05_global_route  05_global_route.tcl   "$WORK/5_grt.odb"; }
s06() { oa 06_detail_route  06_detail_route.tcl   "$WORK/6_route.odb"; }
s07() { oa 07_rcx           07_rcx_parasitics.tcl "$BASELINE_DIR/spef/$RTL_TOP.spef"; }
s08() { oa 08_sta           08_sta.tcl            "$RPT/sta_setup.rpt"; }

s09() {
    skip_done "$GDS/$RTL_TOP.gds" && return 0
    # 1) openroad 导出 final.def / final.v
    STAGE=09_gds run_timed write_def "$LOGS/09_write_gds.log" \
        openroad -exit -no_init "$FLOW_DIR/09_write_gds.tcl"
    # 2) 生成 KLayout 工艺描述（tech LEF + 单元 LEF 绝对路径）
    local scl_ref="$PDK_ROOT/$PDK/libs.ref/$SCL" tech_lef cell_lef lyt
    tech_lef="$scl_ref/techlef/${SCL}__nom.tlef"
    [ -f "$tech_lef" ] || tech_lef="$scl_ref/techlef/$SCL.tlef"
    cell_lef="$scl_ref/lef/$SCL.lef"
    [ -f "$cell_lef" ] || cell_lef="$scl_ref/lef/${SCL}_merged.lef"
    lyt="$WORK/klayout.lyt"
    run_timed lyt_tech "$LOGS/09_lyt_tech.log" \
        python3 "$FLOW_DIR/util/generate_klayout_tech.py" \
        --template "$FLOW_DIR/klayout/$PDK.lyt" --output "$lyt" \
        --lef-files "$tech_lef" "$cell_lef"
    # 3) KLayout def2stream：DEF 金属/孔（含 viarule 生成孔的切层）+ 单元 GDS 合并
    #    （ORFS 官方 sky130 流片路径；magic def read 不画 viarule 内联孔的切层）
    run_timed gds_stream "$LOGS/09_gds_stream.log" \
        klayout -b -rd design_name="$RTL_TOP" \
                -rd in_def="$DEF/final.def" \
                -rd in_files="$scl_ref/gds/$SCL.gds" \
                -rd seal_file="" \
                -rd out_file="$GDS/$RTL_TOP.gds" \
                -rd tech_file="$lyt" -rd layer_map="" \
                -r "$FLOW_DIR/util/def2stream.py"
    [ -s "$GDS/$RTL_TOP.gds" ] || { echo "ERROR: GDS 生成失败，见 $LOGS/09_gds_stream.log"; exit 1; }
    # 4) concat CDL（final.cdl 已由 09_write_gds.tcl 生成）
    local orfs_cdl="$FLOW_DIR/lvs/sky130hd.cdl"
    [ -f "$orfs_cdl" ] || orfs_cdl="$ORFS_DIR/../../flow/platforms/sky130hd/cdl/sky130hd.cdl"
    cat "$NET/final.cdl" "$orfs_cdl" > "$NET/final_concat.cdl"
    # 5) demo（KEEP_HIER=1）：按保留的 RTL 层次给 GDS 叠加模块分区标注
    #    两步：openroad 从路由后 odb 遍历 dbModule 树聚合各模块 bbox -> mmod 文件；
    #    KLayout 读 mmod 在 GDS 上叠加 999/i 异色分区层 + 998/0 名字文本
    if [ "${KEEP_HIER:-0}" = "1" ]; then
        run_timed mmod_dump "$LOGS/09_mmod_dump.log" \
            env ODB_IN="$WORK/6_route.odb" JSON_OUT="$WORK/module_bbox.mmod" \
            openroad -exit -no_init "$FLOW_DIR/util/dump_module_bbox.tcl"
        run_timed annotate "$LOGS/09_annotate.log" \
            klayout -b -rd in_gds="$GDS/$RTL_TOP.gds" \
                    -rd mmod="$WORK/module_bbox.mmod" \
                    -rd top="$RTL_TOP" \
                    -rd out_gds="$GDS/${RTL_TOP}_annotated.gds" \
                    -r "$FLOW_DIR/util/annotate_modules.py" || true
    fi
}

# ---- 10 Magic DRC + KLayout DRC + KLayout LVS ----
s10() {
    if ! skip_done "$RPT/drc_klayout.lyrdb"; then
        # magic 全片 DRC（参考用）
        (cd "$WORK" && STAGE=10_drc run_timed 10_drc "$LOGS/10_drc.log" \
            magic -dnull -noconsole -rcfile "$MAGIC_RC" "$FLOW_DIR/10_drc_lvs.tcl")
        # 权威 DRC：KLayout foundry deck
        local deck="$FLOW_DIR/drc/$PDK.lydrc"
        run_timed 10_klayout_drc "$LOGS/10_klayout_drc.log" \
            klayout -b -rd input="$GDS/$RTL_TOP.gds" \
                    -rd report="$RPT/drc_klayout.lyrdb" -r "$deck"
        # KLayout LVS（ORFS 官方 deck）
        local ORFS_SCL="$ORFS_DIR/../../flow/platforms/sky130hd"
        run_timed 10_lvs "$LOGS/10_lvs.log" \
            klayout -b -rd in_gds="$GDS/$RTL_TOP.gds" \
                    -rd cdl_file="$NET/final_concat.cdl" \
                    -rd top_cell="$RTL_TOP" \
                    -rd report_file="$RPT/lvs.klayout.lyrdb" \
                    -rd target_netlist="$NET/extracted.cir" \
                    -r "$FLOW_DIR/lvs/sky130hd.lylvs" || true
    fi
}

echo "######## NutShellGPUbackend flow start  (SMOKE=$SMOKE TOP=$RTL_TOP) ########"
s01; s02; s03; s04; s05; s06; s07; s08; s09
# demo：只要 GDS 时跳过 DRC/LVS（SKIP_VALIDATE=1）
if [ "${SKIP_VALIDATE:-0}" != "1" ]; then s10; fi

echo "######## 物理阶段完成，采集指标 ########"
bash "$FLOW_DIR/collect_metrics.sh"
echo "######## ALL DONE：$BASELINE_DIR/baseline_result.csv ########"
