# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# 02_floorplan.tcl —— Floorplan 布局规划（openroad）
# Die/Core 边界、利用率 30%、IO 引脚（H met3 / V met2）、tapcell
# 产物：work/2_floorplan.odb、def/floorplan.def
# =============================================================================
set ::env(STAGE) 02_floorplan
source $::env(FLOW_DIR)/config.tcl

or_load_netlist

initialize_floorplan -utilization $CORE_UTIL \
                     -aspect_ratio $CORE_ASPECT \
                     -core_space $CORE_MARGIN \
                     -site $PLACE_SITE

or_make_tracks
or_route_layers

# well tap/衬底接触，间距 14um，对照 ORFS tapcell.tcl
tapcell -distance 14 -tapcell_master $TAP_CELL

# 无固定 pad 约束，引脚自动沿四边摆放
place_pins -hor_layers met3 -ver_layers met2

# FENCE=1（demo）：nsm/simt_stack/scoreboard 硬分区，产出界线分明的架构版图
if {[info exists ::env(FENCE)] && $::env(FENCE) eq "1"} {
    source $::env(FLOW_DIR)/util/apply_module_fences.tcl
}

m_chip_area
m_cell_count
report_design_area

write_db  $D_WORK/2_floorplan.odb
write_def $D_DEF/floorplan.def
puts "==== floorplan done ===="
