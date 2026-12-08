# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# 07_rcx_parasitics.tcl —— OpenRCX 寄生参数提取
# 按 sky130 rcx_patterns 规则从真实走线几何提取 R/C，输出 SPEF
# 产物：spef/<top>.spef
# =============================================================================
set ::env(STAGE) 07_rcx
source $::env(FLOW_DIR)/config.tcl

or_load_db $D_WORK/6_route.odb
need_file $RCX_RULES

# OpenRCX 三个历史版本接口，按镜像实际命令自动选：
#   新版(2024+)：extract_parasitics -ext_model_file <rules>
#   ORFS 旧版  ：set_extraction_rules_file <rules>; extract_parasitics
#   更老版本   ：extract_rc -rcx_rules
define_process_corner -ext_model_index 0 X
if {[llength [info commands set_extraction_rules_file]]} {
    set_extraction_rules_file $RCX_RULES
    extract_parasitics
} elseif {![catch {extract_parasitics -ext_model_file $RCX_RULES}]} {
    # 新版：规则文件直接作为参数，无返回错误即成功
} elseif {[llength [info commands extract_rc]]} {
    extract_rc -rcx_rules $RCX_RULES -rcx_corner typical
} else {
    puts "ERROR: 当前 openroad 的 extract_parasitics 无法使用 $RCX_RULES"
    exit 1
}

write_spef $D_SPEF/$TOP.spef
puts "==== rcx done: $D_SPEF/$TOP.spef ===="
