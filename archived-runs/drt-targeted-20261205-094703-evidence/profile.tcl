read_db $::env(HW2_DRT_DIR)/pin_access.odb
set_thread_count 2
detailed_route -no_pin_access -droute_end_iter 1 -verbose 1 -output_drc $::env(HW2_DRT_DIR)/diagnostic-route.drc.rpt
