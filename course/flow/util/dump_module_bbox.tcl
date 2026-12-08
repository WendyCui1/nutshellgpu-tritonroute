# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# dump_module_bbox.tcl —— 遍历 odb dbModule 树，按模块聚合已放置实例 bbox
# 两种输入模式（env 选择）：
#   ODB_IN=<odb>              直接 read_db（正式流程：$WORK/6_route.odb）
#   VERILOG_IN=<v>            现场链接层次网表（快速验证用，需 PDK_LIB/TECH_LEF/CELL_LEF）
# 输出：JSON_OUT=<文件>，每行一个 dbModule：
#   M<TAB>层次路径<TAB>直接实例数<TAB>xmin<ymin<xmax<ymax（微米，直接实例 bbox 并集）
# =============================================================================
if {[info exists ::env(ODB_IN)] && $::env(ODB_IN) ne ""} {
    read_db $::env(ODB_IN)
} else {
    read_liberty $::env(PDK_LIB)
    read_lef $::env(TECH_LEF)
    read_lef $::env(CELL_LEF)
    read_verilog $::env(VERILOG_IN)
    link_design [expr {[info exists ::env(DESIGN_TOP)] && $::env(DESIGN_TOP) ne "" ? $::env(DESIGN_TOP) : "NutShellGPUbackend"}]
}

set blk [ord::get_db_block]
set dbu [$blk getDbUnitsPerMicron]
set fh [open $::env(JSON_OUT) w]

# 递归：直接实例 bbox 并集写一行，再下钻 dbModInst
proc walk {mod path fh dbu} {
    set n 0
    set bb {}
    foreach inst [$mod getInsts] {
        incr n
        set b [$inst getBBox]
        if {[llength $bb] == 0} {
            set bb [list [$b xMin] [$b yMin] [$b xMax] [$b yMax]]
        } else {
            lset bb 0 [expr {min([lindex $bb 0], [$b xMin])}]
            lset bb 1 [expr {min([lindex $bb 1], [$b yMin])}]
            lset bb 2 [expr {max([lindex $bb 2], [$b xMax])}]
            lset bb 3 [expr {max([lindex $bb 3], [$b yMax])}]
        }
    }
    if {$n > 0} {
        puts $fh "M\t$path\t$n\t[expr [lindex $bb 0]/$dbu]\t[expr [lindex $bb 1]/$dbu]\t[expr [lindex $bb 2]/$dbu]\t[expr [lindex $bb 3]/$dbu]"
    }
    foreach ch [$mod getModInsts] {
        walk [$ch getMaster] "${path}[$ch getName]/" $fh $dbu
    }
}

walk [$blk getTopModule] "" $fh $dbu
close $fh
puts "==== dump_module_bbox done: $::env(JSON_OUT) ===="
