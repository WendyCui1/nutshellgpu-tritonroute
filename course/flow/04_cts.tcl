# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# 04_cts.tcl —— TritonCTS 时钟树综合
# 插 clkbuf 平衡时钟树，降低 skew；CTS 后重新合法化并传播时钟延迟
# 产物：work/4_cts.odb、def/cts.def
# =============================================================================
set ::env(STAGE) 04_cts
source $::env(FLOW_DIR)/config.tcl

or_load_db $D_WORK/3_place.odb
# 层 RC / 布线层设置不随 odb 持久化，每个 openroad 进程都要重设
or_layer_rc
or_route_layers

clock_tree_synthesis -root_buf $CTS_BUF_ROOT \
                     -buf_list $CTS_BUF_LIST \
                     -wire_unit 20

set_propagated_clock [all_clocks]

# FENCE=1：CTS 新插入的 clkbuf/clkload 无 group 归属，三条 fence 条带的
# site 已被 DPL 标记为各 group 专属，无 group 实例只能在右端走廊找位，
# 780 个实例放不下报 DPL-0036。按初始 x 坐标分配到对应 fence group。
if {[info exists ::env(FENCE)] && $::env(FENCE) eq "1"} {
    set fblk [ord::get_db_block]
    set fspecs {fence_nsm grp_nsm fence_scoreboard grp_scoreboard fence_simt_stack grp_simt_stack}
    set fbnds {}
    set fok 1
    foreach {rn gn} $fspecs {
        set fr [$fblk findRegion $rn]
        set fg [$fblk findGroup $gn]
        if {$fr eq "NULL" || $fg eq "NULL"} {
            puts "WARN: FENCE CTS 找不到 $rn/$gn，跳过 group 分配"
            set fok 0
            break
        }
        set fb [lindex [$fr getBoundaries] 0]
        lappend fbnds [list [$fb xMin] [$fb xMax] $fg]
    }
    if {$fok} {
        set na 0
        foreach fi [$fblk getInsts] {
            set fn [$fi getName]
            if {[string match "clkbuf*" $fn] || [string match "clkload*" $fn]} {
                set fx [lindex [$fi getOrigin] 0]
                foreach fb $fbnds {
                    if {$fx >= [lindex $fb 0] && $fx < [lindex $fb 1]} {
                        [lindex $fb 2] addInst $fi
                        incr na
                        break
                    }
                }
            }
        }
        puts "FENCE CTS: assigned $na clock instances to fence groups"
    }
}

detailed_placement
check_placement -verbose

# skew 落阶段日志（collect_metrics 从 logs/04_cts.log 解析）
catch {report_clock_skew -setup}
catch {report_clock_skew -hold}

write_db  $D_WORK/4_cts.odb
write_def $D_DEF/cts.def
puts "==== cts done ===="
