# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# constraints.sdc —— 时序约束，02 起每个阶段 read_sdc 加载
# 时钟周期/uncertainty/IO delay 全部来自 env.config，降频只改那一个文件
# 写法对齐 ORFS gcd constraint.sdc：真实时钟管内部，虚拟时钟管 IO；
# 不使用 set_driving_cell（read_db 后的阶段 STA 查库会报 STA-0453）
# =============================================================================

current_design $::env(RTL_TOP)

set clk_port   $::env(CLOCK_PORT)
set clk_period $::env(CLOCK_PERIOD_NS)
set io_delay   $::env(IO_DELAY_NS)

# 真实时钟：内部时序
create_clock -name core_clk -period $clk_period [get_ports $clk_port]
set_clock_uncertainty $::env(CLOCK_UNCERTAINTY_NS) [get_clocks core_clk]

# 虚拟时钟：IO 延迟的参考，避免约束到时钟口自身
create_clock -name vclk_core_clk -period $clk_period

set_input_delay  $io_delay -clock vclk_core_clk [all_inputs]
set_output_delay $io_delay -clock vclk_core_clk [all_outputs]
