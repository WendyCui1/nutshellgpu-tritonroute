set src $::env(HW2_FIXTURE_SRC)
set out $::env(HW2_WORKER_CASE)
read_lef $src/../../../test/Nangate45/Nangate45_tech.lef
read_lef $src/../../../test/Nangate45/Nangate45_stdcell.lef
read_def $src/gcd_nangate45_preroute.def
read_guides $src/gcd_nangate45.route_guide
set_thread_count 2
detailed_route_debug -dump_dr -dump_dir $out/dump -iter 1
detailed_route -output_drc $out/dump.drc.rpt -droute_end_iter 1 -verbose 1
