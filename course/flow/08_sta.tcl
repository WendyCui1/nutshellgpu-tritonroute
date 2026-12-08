# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# 08_sta.tcl —— OpenSTA 静态时序分析（post-route，带真实 SPEF）
# 产物：rpt/sta.rpt（最差路径）；WNS/TNS 同时打印到日志供 collect 解析
# =============================================================================
set ::env(STAGE) 08_sta
source $::env(FLOW_DIR)/config.tcl

or_load_db $D_WORK/6_route.odb
need_file $D_SPEF/$TOP.spef
read_spef $D_SPEF/$TOP.spef
set_propagated_clock [all_clocks]

# STA 命令支持 > 文件重定向；setup 最差 10 条路径
# 字段名/计数 flag 依本版 OpenSTA：-group_count、capacitance/input_pin/net
report_checks -path_delay max -group_count 10 -format full \
              -fields {slew capacitance input_pin net} > $D_RPT/sta_setup.rpt
catch {report_checks -path_delay min -group_count 5 > $D_RPT/sta_hold.rpt}

# OpenSTA 内置汇总：日志里形如 "wns -1.234" / "tns -5.678"
catch {report_wns}
catch {report_tns}

# 取 report_wns/report_tns 数值写指标；本版 OpenROAD 的 redirect -variable
# 语法不可用（会写出名为 @wtxt 的字面垃圾文件），只试 redirect -variable，
# 都失败就不写 kv，collect_metrics.sh 会从本日志的 "wns/tns" 行兜底解析
set wns "NA"; set tns "NA"
set wtxt ""; set ttxt ""
catch {redirect -variable wtxt {report_wns}}
catch {redirect -variable ttxt {report_tns}}
if {[regexp {(-?[0-9]+\.[0-9]+)} $wtxt -> w]} { set wns $w; m_kv WNS $w }
if {[regexp {(-?[0-9]+\.[0-9]+)} $ttxt -> t]} { set tns $t; m_kv TNS $t }
puts "==== sta done, WNS=$wns TNS=$tns ===="
