# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# 06_detail_route.tcl —— TritonRoute 详细布线（全流程最耗时、最吃内存）
# 按 guide 做真实金属走线并修复 DRV；布线完成后插 filler 填满空隙
# 产物：work/6_route.odb、def/route.def、rpt/route_drc.rpt
# =============================================================================
set ::env(STAGE) 06_detail_route
source $::env(FLOW_DIR)/config.tcl

or_load_db $D_WORK/5_grt.odb

# 不传 via_in_pin：sky130_fd_sc_hd__clkinv_16 的 A 引脚在 met1 上（140nm 细条），
# via_in_pin met1/met1 会让 TritonRoute 的 AP 生成对其失效（DRT-0073 No access point）。
# ORFS sky130hd 本就不开 via_in_pin（对齐上游）。
# DRT_END_ITER：demo 裁剪口。大设计违例收敛要十几轮（2 核 20h+），demo 只看 GDS
# 架构分区时显式给 1（跑完第 0 轮主布线 + 1 轮修复就收尾）；学生基线不传，用默认上限
set drt_args [list -output_drc $D_RPT/route_drc.rpt -verbose 1]
if {[info exists ::env(DRT_END_ITER)] && $::env(DRT_END_ITER) ne ""} {
    lappend drt_args -droute_end_iter $::env(DRT_END_ITER)
}
# Whole-stage candidate for the course pre-pin-access design. The table uses the
# upstream strategy and its nominal clip widths (7, 5 or 3); step_dr accepts an
# explicit width. Each repair still runs the router's connectivity and rule checks.
set schedule {
    {7 0 3 8 0 8 0.950 1 true}
    {7 -2 3 8 8 8 0.950 1 true}
    {7 -5 3 8 8 8 0.950 1 true}
    {7 0 8 8 32 16 0.950 0 false}
    {7 -1 8 8 32 16 0.950 0 false}
    {7 -2 8 8 32 16 0.950 0 false}
    {7 -3 8 8 32 16 0.950 0 false}
    {7 -4 8 8 32 16 0.950 0 false}
    {7 -5 8 8 32 16 0.950 0 false}
    {7 -6 8 8 32 16 0.950 0 false}
    {7 0 8 16 32 24 0.950 0 false}
    {7 -1 8 16 32 24 0.950 0 false}
    {7 -2 8 16 32 24 0.950 0 false}
    {7 -3 8 16 32 24 0.950 0 false}
    {7 -4 8 16 32 24 0.950 0 false}
    {7 -5 8 16 32 32 0.950 0 false}
    {7 -6 8 16 32 32 0.950 0 false}
    {7 -3 8 8 32 32 0.950 1 false}
    {7 0 8 32 32 32 0.950 0 false}
    {7 -1 8 32 32 32 0.950 0 false}
    {7 -2 8 32 32 80 0.950 0 false}
    {7 -3 8 32 32 80 0.950 0 false}
    {7 -4 8 32 32 80 0.950 0 false}
    {7 -5 8 8 32 80 0.950 2 false}
    {7 -6 8 32 32 80 0.950 0 false}
    {5 -2 8 8 32 80 0.950 1 false}
    {7 0 8 64 64 80 0.950 0 false}
    {7 -1 8 64 64 80 0.950 0 false}
    {7 -2 8 64 64 80 0.950 0 false}
    {7 -3 8 64 64 80 0.950 0 false}
    {7 -4 8 8 32 400 0.950 2 false}
    {7 -5 8 64 64 400 0.950 0 false}
    {7 -6 8 64 64 400 0.950 0 false}
    {3 -1 8 8 32 400 0.950 1 false}
    {7 0 8 128 128 400 0.950 0 false}
    {7 -1 8 128 128 400 0.950 0 false}
    {7 -2 8 128 128 400 0.950 0 false}
    {7 -3 8 8 32 400 0.950 2 false}
    {7 -4 8 128 128 400 0.950 0 false}
    {7 -5 8 128 128 400 0.950 0 false}
    {7 -6 8 128 128 800 0.990 0 false}
    {3 -2 8 8 32 800 0.990 1 false}
    {7 0 16 128 128 800 0.990 0 false}
    {7 -1 16 128 128 800 0.990 0 false}
    {7 -2 16 8 32 800 0.990 2 false}
    {7 -3 16 128 128 800 0.990 0 false}
    {7 -4 16 128 128 800 0.990 0 false}
    {7 -5 16 128 128 800 0.990 0 false}
    {7 -6 16 128 128 800 0.990 0 false}
    {3 -0 8 8 32 800 0.990 1 false}
    {7 0 32 256 256 800 0.999 0 false}
    {7 -1 32 8 32 800 0.999 2 false}
    {7 -2 32 256 256 800 0.999 0 false}
    {7 -3 32 256 256 800 0.999 0 false}
    {7 -4 32 256 256 800 0.999 0 false}
    {7 -5 32 256 256 800 0.999 0 false}
    {7 -6 32 256 256 800 0.999 0 false}
    {3 -1 8 8 32 800 0.999 1 false}
    {7 0 64 8 32 800 0.999 2 false}
    {7 -1 64 512 512 800 0.999 0 false}
    {7 -2 64 512 512 800 0.999 0 false}
    {7 -3 64 512 512 800 0.999 0 false}
    {7 -4 64 512 512 800 0.999 0 false}
    {7 -5 64 512 512 800 0.999 0 false}
    {7 -6 64 512 512 800 0.999 0 false}
}
set_thread_count 2
set guide $::env(HW2_INITIAL_GUIDE)
if {$guide ni {true false}} {error "invalid initial guide policy"}
lset schedule 0 2 1
lset schedule 0 0 5
lset schedule 0 8 $guide
# Repair violations selectively at two different offsets before the ordinary
# sequence of repair passes. Preserve the first pass's fixed-shape cost.
foreach pass {1 2} {
    set args [lindex $schedule $pass]
    lset args 2 8
    lset args 4 32
    lset args 7 0
    lset args 8 false
    lset schedule $pass $args
}
lset schedule 1 2 3
lset schedule 2 2 4
set begin [clock microseconds]
detailed_route -single_step_dr {*}$drt_args -min_access_points 2
namespace eval drt_budget {}
proc drt_budget::observe {remaining state_var} {
    upvar 1 $state_var state
    dict set state previous [dict get $state latest]
    dict set state latest $remaining
}
proc drt_budget::repair_args {args_in state_var} {
    upvar 1 $state_var state
    set n [dict get $state latest]
    set i [dict get $state attempts]
    if {$n <= 0 || $n > 32 || $n != [dict get $state previous] || $i >= 3} {
        return $args_in
    }
    # Try two different costs in small guide boxes. If neither changes the
    # marker count, repeating the last arguments allows native stubborn-tile repair.
    if {$i == 2} {
        set args_in [dict get $state last_args]
    } else {
        lset args_in 4 [lindex {64 16} $i]
    }
    dict set state last_args $args_in
    dict incr state attempts
    return $args_in
}

set policy [dict create attempts 0 previous -1 latest -1]
set pass 0
foreach args $schedule {
    set args [drt_budget::repair_args $args policy]
    puts "HW2_ARGS=$pass $args"
    set t [clock microseconds]
    drt::step_dr {*}$args
    set markers [detailed_route_num_drvs]
    puts "HW2_PASS=$pass MARKERS=$markers US=[expr {[clock microseconds]-$t}]"
    drt_budget::observe $markers policy
    if {$markers == 0} {break}
    incr pass
}
drt::step_end
set elapsed [expr {[clock microseconds]-$begin}]
set markers [detailed_route_num_drvs]
set connected [design_is_routed -verbose]
puts "HW2_DETAILED_ROUTE_US=$elapsed"
puts "HW2_ROUTE_MARKERS=$markers"
puts "HW2_DESIGN_IS_ROUTED=$connected"
if {!$connected || $markers != 0} {error "incomplete routing"}


# filler_placement 只接受一个 list 参数（勿用 {*} 展开），对齐 ORFS fillcell.tcl
filler_placement $FILL_CELLS
global_connect
check_placement -verbose
report_design_area

write_db  $D_WORK/6_route.odb
write_def $D_DEF/route.def
puts "==== detail route done ===="
