# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# 10_drc_lvs.tcl —— Magic DRC + 版图网表提取（LVS 的 netgen 比对由 run_all 调）
# 执行：magic -dnull -noconsole -rcfile $MAGIC_RC 10_drc_lvs.tcl
#   （需在 work 目录下执行，.ext 中间文件落在那里）
# 产物：rpt/drc.rpt、netlist/layout.spice
# =============================================================================

crashbackups stop
drc off

set TOP $::env(RTL_TOP)
set RPT $::env(BASELINE_DIR)/rpt
set NET $::env(BASELINE_DIR)/netlist

gds read $::env(BASELINE_DIR)/gds/$TOP.gds
load $TOP
select top cell

puts "==== magic DRC catchup start（全芯片 DRC，耐心等）===="
drc catchup
set cnt [drc count]
puts "DRC_COUNT=$cnt"

set f [open $RPT/drc.rpt w]
puts $f "DRC_COUNT $cnt"
foreach why [drc listall why] {
    puts $f $why
}
close $f

puts "==== magic extract -> spice (LVS mode) ===="
extract all
ext2spice lvs
ext2spice -o $NET/layout.spice

puts "==== magic DRC/extract done ===="
quit -noprompt
