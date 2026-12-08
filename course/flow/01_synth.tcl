# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ict.ac.cn), Trae CN
# 01_synth.tcl —— Yosys 逻辑综合（执行：yosys -p "tcl 01_synth.tcl"）
# 读 RTL -> chparam 覆盖裁剪参数 -> synth -> 映射 sky130_fd_sc_hd
# 产物：netlist/synth.v（门级网表）、netlist/synth.spice（LVS 黄金网表）
# 注意：yosys -c 是原生命令批处理；Tcl 脚本必须走 yosys 的 tcl pass 并 yosys -import
# =============================================================================

yosys -import

set TOP      $::env(RTL_TOP)
set RTL_DIR  $::env(RTL_DIR)
set LIB "$::env(PDK_ROOT)/$::env(PDK)/libs.ref/$::env(SCL)/lib/$::env(LIB_VIEW).lib"
set OUT $::env(BASELINE_DIR)/netlist
file mkdir $OUT

if {![file exists $LIB]} {
    puts "ERROR: liberty 不存在: $LIB"
    exit 1
}

if {[info exists ::env(SMOKE)] && $::env(SMOKE) eq "1"} {
    # 冒烟设计：ORFS 自带 gcd，单文件、不做 chparam
    read_verilog $::env(ORFS_DIR)/flow/designs/src/gcd/gcd.v
} else {
    cd $RTL_DIR
    # 不依赖 read_verilog -f（版本差异），在 Tcl 里展开 rtl.f（跳过空行/#注释）
    set fl {}
    set fh [open rtl.f r]
    while {[gets $fh ln] >= 0} {
        set ln [string trim $ln]
        if {$ln eq "" || [string index "$ln" 0] eq "#"} continue
        lappend fl $ln
    }
    close $fh
    # yosys 0.38 原生前端不支持 package/import 语法（2024.09.22 镜像无 slang/surelog）。
    # 对策：生成综合专用副本——pkg 去掉 package/endpackage 外壳（内容落到全局 $unit，
    # 已验证 yosys 跨文件共享全局 typedef/parameter/function），各模块删 import 行。
    # 原始 RTL 文件保持不动，不影响仿真流程。
    set prepdir $::env(WORK_DIR)/synth_rtl
    file mkdir $prepdir
    set fl2 {}
    foreach f $fl {
        set src [file join $RTL_DIR $f]
        set dst [file join $prepdir $f]
        set in  [open $src r]
        set out [open $dst w]
        while {[gets $in ln] >= 0} {
            if {[regexp {^\s*package\s+NutShellGPU_pkg\s*;} $ln]} continue
            if {[regexp {^\s*endpackage} $ln]} continue
            if {[regexp {^\s*import\s+NutShellGPU_pkg::\*\s*;} $ln]} continue
            puts $out $ln
        }
        close $in
        close $out
        lappend fl2 $dst
    }
    eval read_verilog -sv -I . $fl2
    # 在综合前覆盖顶层容量参数，无需改动任何 .v 文件
    # NUM_LANES 是可选项：env.config 不设它（基线固定 32），教师机演示可
    # RTL_NUM_LANES=4 再砍 8 倍 SIMT 宽度（以前学生机这么跑过）
    set cp [list -set NUM_WARPS $::env(RTL_NUM_WARPS) \
                 -set RF_REGS   $::env(RTL_RF_REGS) \
                 -set IMEM_SIZE $::env(RTL_IMEM_SIZE)]
    if {[info exists ::env(RTL_NUM_LANES)] && $::env(RTL_NUM_LANES) ne ""} {
        lappend cp -set NUM_LANES $::env(RTL_NUM_LANES)
    }
    if {[info exists ::env(RTL_SIMT_STACK_DEPTH)] && $::env(RTL_SIMT_STACK_DEPTH) ne ""} {
        # 顶层参数名是 STACK_DEPTH（避开 pkg 全局常量 SIMT_STACK_DEPTH 撞名）
        lappend cp -set STACK_DEPTH $::env(RTL_SIMT_STACK_DEPTH)
    }
    chparam {*}$cp $TOP
}

# KEEP_HIER=1（demo 标注版）：不 flatten，保留 u_nsm/u_simt_stack/... 层次实例名，
# 供 annotate_modules.py 按模块聚合分区；QoR 与冻结基线（flatten）不同，仅演示用
if {[info exists ::env(KEEP_HIER)] && $::env(KEEP_HIER) eq "1"} {
    puts "==== KEEP_HIER=1: 保留层次综合（demo 标注版，非冻结基线） ===="
    synth -top $TOP
} else {
    synth -top $TOP -flatten
}

# 常量 0/1 走 conb_1（对照 ORFS TIEHI/TIELO 配置）
hilomap -hicell sky130_fd_sc_hd__conb_1 HI -locell sky130_fd_sc_hd__conb_1 LO

# 触发器映射 + ABC 组合逻辑映射，只用 hd 单库 tt_025C_1v80 单角
# 注意：yosys abc 的 -dont_use 只吃【确切单元名】（可重复传），不支持正则。
# dont_use.list 每行是锚定正则，先从 liberty 枚举全部 cell 名展开成确切名单
# （对齐 ORFS sky130hd DONT_USE_CELLS：禁 lpflow 多电源域 + probe 探针单元）
set pats {}
set dfh [open $::env(FLOW_DIR)/dont_use.list r]
while {[gets $dfh ln] >= 0} {
    set ln [string trim $ln]
    if {$ln eq "" || [string index "$ln" 0] eq "#"} continue
    lappend pats $ln
}
close $dfh

set libcells {}
set lfh [open $LIB r]
while {[gets $lfh line] >= 0} {
    if {[regexp {^\s*cell\s*\(\s*"?([A-Za-z0-9_]+)"?\s*\)} $line -> c]} {
        lappend libcells $c
    }
}
close $lfh

set abc_args [list -liberty $LIB]
set ndu 0
foreach c $libcells {
    foreach p $pats {
        if {[regexp "^($p)\$" $c]} {
            lappend abc_args -dont_use $c
            incr ndu
            break
        }
    }
}
puts "abc -dont_use expanded to $ndu exact cells"

dfflibmap -liberty $LIB
abc {*}$abc_args
clean

# flatten 后顶层可能残留总线切片直连 alias（assign a = req_msg[31:16]），
# netgen 不能解析 part-select 表达式、会把顶层打成 black-box。
# 把顶层端口拆成单 bit，再清掉因此失效的 alias 网线
splitnets -ports
opt_clean -purge

stat -liberty $LIB

write_verilog -noexpr -noattr $OUT/synth.v
# LVS 黄金网表就是门级 Verilog：netgen 直接读 synth.v（yosys write_spice 不会
# 给顶层包 .SUBCKT 外壳，netgen 无法以其为顶层比对，故不产出 synth.spice）

puts "==== synth done: $OUT/synth.v ===="
