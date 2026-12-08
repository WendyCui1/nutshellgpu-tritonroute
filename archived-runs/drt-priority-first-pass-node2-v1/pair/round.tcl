read_db $::env(HW2_DRT_ODB)
set_thread_count 2
detailed_route -single_step_dr -no_pin_access -verbose 1 -output_drc $::env(HW2_DRT_OUTPUT)/route.drc.rpt
set guide [expr {$::env(HW2_PHASE) eq "initial" && $::env(HW2_POLICY) eq "candidate" ? "false" : "true"}]
set initial_start [clock microseconds]
drt::step_dr 7 0 3 8 0 8 0.95 1 $guide
puts "INITIAL_US=[expr {[clock microseconds]-$initial_start}]"
set initial [detailed_route_num_drvs]
puts "INITIAL_END_DRV=$initial"
if {$guide && $initial != 47083} {error "initial routing differs from archived baseline"}
if {$::env(HW2_PHASE) eq "repair"} {
  puts "REPAIR_START_DRV=$initial"
  set start [clock microseconds]
  if {$::env(HW2_POLICY) eq "reference"} {
    drt::step_dr 7 -2 3 8 8 8 0.95 1 true
  } else {
    drt::step_dr 7 -2 8 8 32 8 0.95 0 false
  }
  puts "REPAIR_US=[expr {[clock microseconds]-$start}]"
  puts "REPAIR_END_DRV=[detailed_route_num_drvs]"
}
drt::step_end
puts "PHASE_ROUTED=[design_is_routed -verbose]"
write_def $::env(HW2_DRT_OUTPUT)/route.def
