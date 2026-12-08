read_db $::env(HW2_PIN_INPUT)
set_thread_count 2
set start [clock microseconds]
pin_access -min_access_points $::env(HW2_PIN_NUMBER) -verbose 1
puts "HW2_PIN_US=[expr {[clock microseconds] - $start}]"
