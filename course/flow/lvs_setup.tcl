# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# lvs_setup.tcl —— netgen LVS 设置（netgen 读入两侧电路之后执行本文件）
#   1) source open_pdks 官方 sky130A 的 property/permute/equate 规则
#   2) 读入 sky130_fd_sc_hd 标准单元晶体管级 SPICE（两侧共用，
#      把版图/网表里的 X<cell> 实例展开为器件）
# 参考：open_pdks 历史版本 sky130A_setup.tcl 尾部 readnet spice 的标准做法
# =============================================================================
set pdk $::env(PDK_ROOT)/$::env(PDK)
source $pdk/libs.tech/netgen/$::env(PDK)_setup.tcl
readnet spice $pdk/libs.ref/$::env(SCL)/spice/$::env(SCL).spice
