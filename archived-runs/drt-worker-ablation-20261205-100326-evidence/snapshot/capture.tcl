read_db $::env(HW2_WORKER_ODB)
set_thread_count 2
detailed_route_debug -dump_dr -dump_dir $::env(HW2_WORKER_DUMP) -iter 0 -box $::env(HW2_WORKER_BOX)
detailed_route -no_pin_access -droute_end_iter 0 -verbose 1
