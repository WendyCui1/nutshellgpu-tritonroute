# NutShellGPUbackend 基线综合文件列表（由 flow/01_synth.tcl 解析后喂给 read_verilog -sv）
# 顺序：pkg 必须最先；被例化模块在例化者之前。
# noc.sv / l2.sv / dram_ctrl.sv 不属于 nsm 层次，不参与基线综合；
# tb_nsm.sv 是测试平台（含 initial），同样排除。
NutShellGPU_pkg.sv
simt_stack.sv
scoreboard.sv
operand_collector.sv
l1d.sv
nsm.sv
NutShellGPUbackend.v
