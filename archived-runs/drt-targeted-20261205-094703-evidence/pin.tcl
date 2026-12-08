read_db $::env(HW2_DRT_INPUT)
set_thread_count 2
set start [clock microseconds]
pin_access -verbose 1
puts "HW2_PIN_ACCESS_US=[expr {[clock microseconds] - $start}]"
write_db $::env(HW2_DRT_DIR)/pin_access.odb
