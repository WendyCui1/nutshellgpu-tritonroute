# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# 09_write_gds.tcl —— 最终 DEF / 门级网表导出
# GDSII 本体不在 openroad 内生成（openroad write_gds 只含 LEF 金属几何、
# 没有标准单元内部器件层）；run_all.sh s09 随后调用 KLayout def2stream.py，
# 按 ORFS 官方做法把 final.def 与标准单元 GDS 合并成完整 GDS（含 viarule 切孔）
# 产物：def/final.def、netlist/final.v
# =============================================================================
set ::env(STAGE) 09_gds
source $::env(FLOW_DIR)/config.tcl

or_load_db $D_WORK/6_route.odb

write_def $D_DEF/final.def
write_verilog $D_NET/final.v

# 门级 CDL（供 s10 KLayout LVS 用，对齐 ORFS cdl.tcl）
set orfs_cdl "$::env(FLOW_DIR)/lvs/sky130hd.cdl"
if {![file exists $orfs_cdl]} {
    set orfs_cdl "$::env(ORFS_DIR)/../../flow/platforms/sky130hd/cdl/sky130hd.cdl"
}
write_cdl -masters $orfs_cdl $D_NET/final.cdl
puts "==== final.def / final.v / final.cdl exported ===="
