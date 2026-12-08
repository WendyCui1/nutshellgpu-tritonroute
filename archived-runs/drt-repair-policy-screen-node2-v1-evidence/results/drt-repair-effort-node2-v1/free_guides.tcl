set_thread_count 2
set_debug_level DRT autotuner 1
detailed_route_worker_debug -ripup_mode 0 -marker_cost 32 -maze_end_iter 8 -follow_guide 0
detailed_route_run_worker -dump_dir $::env(HW2_WORKER_DUMP) -worker_dir $::env(HW2_WORKER_NAME) -drc_rpt $::env(HW2_WORKER_DRC)
