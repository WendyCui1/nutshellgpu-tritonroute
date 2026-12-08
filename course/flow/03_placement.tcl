# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# 03_placement.tcl —— 全局布局 + PDN 电源网络 + 详细布局合法化
# 顺序对齐 ORFS：PDN 必须在 global_placement 之前生成，让布局器看到电源条障碍
# 产物：work/3_place.odb、def/place.def
# =============================================================================
set ::env(STAGE) 03_placement
source $::env(FLOW_DIR)/config.tcl

or_load_db $D_WORK/2_floorplan.odb

source $::env(FLOW_DIR)/pdn_sky130hd.tcl
pdngen

or_layer_rc

# -pad 给单元留半轨间距，缓解 sky130 met1 拥塞；密度 0.60 为冻结基线
global_placement -density $PLACE_DENSITY -pad_left 1 -pad_right 1
detailed_placement
check_placement -verbose

report_design_area
m_cell_count

write_db  $D_WORK/3_place.odb
write_def $D_DEF/place.def
puts "==== placement done ===="
