set_thread_count 2
set_debug_level DRT autotuner 1
if {$::env(HW2_RIPUP) >= 0} {detailed_route_worker_debug -ripup_mode $::env(HW2_RIPUP)}
detailed_route_run_worker -dump_dir $::env(HW2_WORKER_DUMP) -worker_dir $::env(HW2_WORKER_NAME) -drc_rpt $::env(HW2_WORKER_DRC)
