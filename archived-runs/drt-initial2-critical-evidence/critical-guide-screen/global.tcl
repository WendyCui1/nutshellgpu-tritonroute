# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# 05_global_route.tcl —— FastRoute 全局布线
# 只规划走线、分配布线资源、评估拥塞，不产生真实金属；输出 guide 给详细布线
# 产物：work/5_grt.odb、guide/route.guide、rpt/congestion.rpt
# =============================================================================
set ::env(STAGE) 05_global_route
source $::env(FLOW_DIR)/config.tcl

or_load_db $D_WORK/4_cts.odb
# 层 RC / 布线层设置不随 odb 持久化，每个 openroad 进程都要重设
or_layer_rc
or_route_layers

# 基线不做 repair_design/repair_timing 迭代，保持"不修改核心参数"的纯净基线
global_route -critical_nets_percentage $::env(HW2_CRITICAL_PERCENT) -congestion_report_file $D_RPT/congestion.rpt -verbose

set_propagated_clock [all_clocks]
estimate_parasitics -global_routing
report_wns
report_tns
write_guides $D_GUIDE/route.guide

write_db $D_WORK/5_grt.odb
puts "==== global route done ===="
