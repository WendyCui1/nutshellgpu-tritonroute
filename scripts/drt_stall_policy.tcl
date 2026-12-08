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
