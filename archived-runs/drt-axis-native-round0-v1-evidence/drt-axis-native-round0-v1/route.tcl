read_db $::env(HW2_DRT_ODB)
set_thread_count 2
set output $::env(HW2_DRT_OUTPUT)
set start [clock microseconds]
detailed_route -no_pin_access -droute_end_iter 0 -output_drc $output/route.drc.rpt -verbose 1
puts "HW2_ROUND0_US=[expr {[clock microseconds] - $start}]"
puts "HW2_ROUND0_DRVS=[detailed_route_num_drvs]"
write_def $output/route.def
