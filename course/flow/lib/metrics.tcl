# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# lib/metrics.tcl —— 各阶段指标采集公共过程
# m_kv 把键值追加到 baseline/metrics/<STAGE>.kv，供 collect_metrics.sh 汇总
# =============================================================================

proc m_kv {key val} {
    set f [open "$::env(BASELINE_DIR)/metrics/$::env(STAGE).kv" a]
    puts $f "$key=$val"
    close $f
}

# die 面积（dbu -> um^2），sky130 每微米 1000 dbu，面积除 1e6
proc m_chip_area {} {
    set block [ord::get_db_block]
    set tech  [ord::get_db_tech]
    set u     [$tech getDbUnitsPerMicron]
    set die   [$block getDieArea]
    set area  [expr {[$die dx] * [$die dy] / double($u * $u)}]
    m_kv chip_area_um2 [format "%.2f" $area]
    return $area
}

proc m_cell_count {} {
    set n [llength [get_cells -hier *]]
    m_kv cell_count $n
    return $n
}

# 从某条命令输出文本里抓第一行 slack，返回带符号数值；抓不到返回 NA
proc m_slack_from {txt} {
    foreach line [split $txt "\n"] {
        if {[regexp {slack\s+\((?:MET|VIOLATED)\)\s+(-?[0-9.]+)} $line -> s]} {
            return $s
        }
    }
    return "NA"
}

# 报告同时落盘：把命令输出 tee 到 rpt 文件（openroad tcl 支持重定向到文件）
proc m_tee {rpt args} {
    set rc [catch {uplevel 1 $args > $rpt} out]
    if {$rc} { puts $out; error $out }
}
