read_db $::env(HW2_DRT_ODB)
set_thread_count 2
set result $::env(HW2_DRT_OUTPUT)
set start [clock microseconds]
detailed_route -output_drc $result/route.drc.rpt -verbose 1
puts "HW2_DETAILED_ROUTE_US=[expr {[clock microseconds] - $start}]"
puts "HW2_ROUTE_MARKERS=[detailed_route_num_drvs]"
puts "HW2_DESIGN_IS_ROUTED=[design_is_routed -verbose]"
write_db $result/6_route.odb
write_def $result/route.def
