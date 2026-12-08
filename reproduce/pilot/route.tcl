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
set result $::env(HW2_DRT_OUTPUT)
read_db $::env(HW2_DRT_ODB)
set_thread_count 2
set guide $::env(HW2_INITIAL_GUIDE)
if {$guide ni {true false}} {error "invalid initial guide policy"}
lset schedule 0 2 1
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
set begin [clock microseconds]
detailed_route -single_step_dr -output_drc $result/route.drc.rpt -verbose 1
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
write_db $result/6_route.odb
write_def $result/route.def
if {!$connected || $markers != 0} {error "incomplete routing"}
