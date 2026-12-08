source [file join [file dirname [info script]] .. scripts drt_stall_policy.tcl]
set original {7 -5 8 8 32 16 0.950 0 false}
set policy [dict create attempts 0 previous -1 latest -1]
proc step {marks} {
    global policy original
    set args [drt_budget::repair_args $original policy]
    drt_budget::observe $marks policy
    return [lindex $args 4]
}
foreach {count expect} {56646 32 4000 32 10 32 10 32 10 64 10 16 10 16 10 32} {
    if {[set value [step $count]] != $expect} {error "expected $expect, got $value"}
}
# The expensive fallback must remain reachable. A fresh schedule argument
# after the repeated-cost fallback is passed unchanged.
if {[dict get $policy attempts] != 3} {error "invalid retry count"}
puts PASS
