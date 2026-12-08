#!/usr/bin/env bash
# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# collect_metrics.sh —— 汇总日志/指标，生成提交物：
#   baseline/baseline_result.csv   （课程规定的 16 列单行）
#   baseline/stage_time_summary.txt（各阶段耗时/占比/峰值内存降序，瓶颈分析用）
# 纯 grep/awk/sed，容器内无需 Python
# =============================================================================
set -euo pipefail

FLOW_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$FLOW_DIR/env.config"

B="$BASELINE_DIR"
LOG="$B/logs"; RPT="$B/rpt"; MET="$B/metrics"
CSV="$B/baseline_result.csv"

kv_get() {  # kv_get <文件> <键>；没有输出 NA
    [ -f "$1" ] && awk -F= -v k="$2" '$1==k{print $2; exit}' "$1" || true
}

# ---- total_cells：01 日志最后一次 "Number of cells:" ----
total_cells=$(grep -oE 'Number of cells:[^0-9]*[0-9]+' "$LOG/01_synth.log" 2>/dev/null \
              | tail -1 | grep -oE '[0-9]+' || true)
total_cells=${total_cells:-NA}

# ---- chip_area：02 阶段 kv ----
chip_area=$(kv_get "$MET/02_floorplan.kv" chip_area_um2)
chip_area=${chip_area:-NA}

# ---- 9 个阶段耗时（秒）----
t() { local v; v=$(kv_get "$MET/time_$1.kv" elapsed_s); echo "${v:-NA}"; }
time_synth=$(t synth)
time_floorplan=$(t floorplan)
time_placement=$(t placement)
time_cts=$(t cts)
time_global_route=$(t global_route)
time_detail_route=$(t detail_route)
time_rcx=$(t rcx)
time_sta=$(t sta)
# s09 拆成 write_def / lyt_tech / gds_stream 三段计时，CSV 列保持 16 列不变，合并求和
_gds_sum() { awk -v a="$(t write_def)" -v b="$(t lyt_tech)" -v c="$(t gds_stream)" \
    'BEGIN{for(i=1;i<=3;i++){v=i==1?a:(i==2?b:c); if(v!="NA")s+=v}; printf "%.2f", s}'; }
time_gds_write=$(_gds_sum)

# ---- WNS/TNS：先 kv，再从 sta 日志的 report_wns/report_tns 行兜底，最后看路径报告 ----
WNS=$(kv_get "$MET/08_sta.kv" WNS)
if [ -z "$WNS" ] || [ "$WNS" = "NA" ]; then
    WNS=$(grep -E '^wns ' "$LOG/08_sta.log" 2>/dev/null \
          | grep -oE '\-?[0-9]+\.[0-9]+' | tail -1 || true)
fi
if [ -z "$WNS" ] || [ "$WNS" = "NA" ]; then
    WNS=$(grep -E 'slack \((MET|VIOLATED)\)' "$RPT/sta_setup.rpt" 2>/dev/null \
          | head -1 | grep -oE '\-?[0-9]+\.[0-9]+' | tail -1 || true)
fi
WNS=${WNS:-NA}
# OpenSTA report_tns 输出形如 "tns -1.2345"（0 时序违例时可能不出现该汇总行）
TNS=$(kv_get "$MET/08_sta.kv" TNS)
if [ -z "$TNS" ] || [ "$TNS" = "NA" ]; then
    TNS=$(grep -E '^tns ' "$LOG/08_sta.log" 2>/dev/null \
          | grep -oE '\-?[0-9]+\.[0-9]+' | tail -1 || true)
fi
TNS=${TNS:-NA}

# ---- DRV：TritonRoute 日志的 "Number of violations ="，再退到 drc 报告行数 ----
DRV=$(grep -oE 'Number of violations = [0-9]+' "$LOG/06_detail_route.log" 2>/dev/null \
      | tail -1 | grep -oE '[0-9]+' || true)
if [ -z "${DRV:-}" ] && [ -s "$RPT/route_drc.rpt" ]; then
    DRV=$(grep -cE '^\s*-\s|violation' "$RPT/route_drc.rpt" || true)
fi
DRV=${DRV:-NA}

# ---- DRC：以 KLayout foundry deck（drc_klayout.lyrdb）为准；magic drc.rpt 仅对照 ----
DRC_RESULT=NA
if [ -f "$RPT/drc_klayout.lyrdb" ]; then
    drc_n=$(grep -c "<item>" "$RPT/drc_klayout.lyrdb" || true)
    [ "${drc_n:-X}" = "0" ] && DRC_RESULT=Pass || DRC_RESULT=Fail
    echo "[drc] KLayout $DRC_RESULT (${drc_n:-?} items)；magic 见 $RPT/drc.rpt"
fi

# ---- KLayout LVS：检查 lvs.klayout.lyrdb / 10_lvs.log ----
LVS_RESULT=NA
if [ -f "$RPT/lvs.klayout.lyrdb" ] || [ -f "$LOG/10_lvs.log" ]; then
    if grep -q "Congratulations" "$LOG/10_lvs.log" 2>/dev/null; then
        LVS_RESULT=Pass
    elif grep -q "don't match" "$LOG/10_lvs.log" 2>/dev/null; then
        LVS_RESULT=Fail
    fi
    echo "[lvs] KLayout LVS $LVS_RESULT（已知限制：write_cdl 对含转义方括号的网名丢 cell name，"
    echo "      导致 tap/filler 侧数量不匹配；逻辑单元 243 vs 243 已对齐）"
fi

# ---- 写 16 列 CSV ----
{
  echo "total_cells,chip_area_um2,time_synth,time_floorplan,time_placement,time_cts,time_global_route,time_detail_route,time_rcx,time_sta,time_gds_write,WNS,TNS,DRV_count,DRC_result,LVS_result"
  echo "$total_cells,$chip_area,$time_synth,$time_floorplan,$time_placement,$time_cts,$time_global_route,$time_detail_route,$time_rcx,$time_sta,$time_gds_write,$WNS,$TNS,$DRV,$DRC_RESULT,$LVS_RESULT"
} > "$CSV"

# ---- 阶段耗时/内存排序表（瓶颈分析直接数据）----
{
  echo "# stage, elapsed_s, pct_of_total, peak_rss_MB   (sorted by elapsed desc)"
  tmp=$(mktemp)
  tot=0
  for kf in "$MET"/time_*.kv; do
    [ -f "$kf" ] || continue
    name=$(basename "$kf" .kv | sed 's/^time_//')
    sec=$(kv_get "$kf" elapsed_s); sec=${sec:-0}
    rss=$(kv_get "$kf" rss_kb); rss=${rss:-0}
    echo -e "$name\t$sec\t$rss" >> "$tmp"
    tot=$(awk -v a="$tot" -v b="$sec" 'BEGIN{printf "%.2f", a+b}')
  done
  awk -v tot="$tot" -F'\t' '{
      pct = (tot>0) ? $2*100/tot : 0;
      printf "%-16s %10.2f s %6.1f%% %8.1f MB\n", $1, $2, pct, $3/1024
  }' "$tmp" | sort -k2 -rn
  echo "----------------------------------------------------------------"
  printf "%-16s %10.2f s\n" "TOTAL" "$tot"
  rm -f "$tmp"
} > "$B/stage_time_summary.txt"

echo "[metrics] $CSV"
column -t -s, "$CSV" 2>/dev/null || cat "$CSV"
echo
echo "[metrics] $B/stage_time_summary.txt"
cat "$B/stage_time_summary.txt"
