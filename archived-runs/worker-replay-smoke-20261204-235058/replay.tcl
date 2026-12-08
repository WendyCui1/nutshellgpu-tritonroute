set out $::env(HW2_WORKER_CASE)
set mode $::env(HW2_ALLOCATOR_MODE)
set_thread_count 2
set_debug_level DRT autotuner 1
detailed_route_debug -dr
detailed_route_worker_debug -maze_end_iter 1 -drc_cost 8 -marker_cost 8 -follow_guide 1 -ripup_mode 1
detailed_route_run_worker -dump_dir $out/dump -worker_dir $::env(HW2_WORKER_DIR) -drc_rpt $out/$mode.drc.rpt
