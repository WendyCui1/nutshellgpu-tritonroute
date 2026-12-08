set ::env(STAGE) 06_detail_route
source $::env(FLOW_DIR)/config.tcl
or_load_db $D_WORK/5_grt.odb
set args [list -verbose 1]
if {$::env(HW2_PIN_MIN) ne "default"} {
    lappend args -min_access_points $::env(HW2_PIN_MIN)
}
set start [clock microseconds]
pin_access {*}$args
puts "HW2_PIN_ACCESS_US=[expr {[clock microseconds] - $start}]"
if {[info exists ::env(HW2_WRITE_PIN_DB)]} {
    write_db $D_WORK/pin_access.odb
}
