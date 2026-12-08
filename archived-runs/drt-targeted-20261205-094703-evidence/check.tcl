read_db $::env(HW2_DRT_ROUTED)
set_thread_count 2
set start [clock microseconds]
drt::check_drc -box {420000 420000 520000 520000} -output_file $::env(HW2_DRT_DIR)/central.drc.rpt
puts "HW2_CENTRAL_DRC_US=[expr {[clock microseconds] - $start}]"
