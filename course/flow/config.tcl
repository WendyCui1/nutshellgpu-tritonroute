# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# config.tcl —— 02~09 各 OpenROAD 阶段共用的路径与冻结物理参数
# 只能被 openroad source（yosys 阶段不能 source，01 脚本自己派生 lib 路径）。
# 所有 PDK 路径的唯一出口都在本文件 —— 对应课程失败点提示①。
# =============================================================================

set TOP      $::env(RTL_TOP)
set PDK_ROOT $::env(PDK_ROOT)
set PDK      $::env(PDK)
set SCL      $::env(SCL)
set LIB_VIEW $::env(LIB_VIEW)

# ---- PDK 文件派生路径（M0 若报错，先在这里对照实际安装位置）----
set SCL_REF $PDK_ROOT/$PDK/libs.ref/$SCL
set SCL_TECH $PDK_ROOT/$PDK/libs.tech

# 新版 open_pdks(volare) 技术 LEF 叫 <scl>__nom.tlef，老版叫 <scl>.tlef，自动挑
foreach cand [list $SCL_REF/techlef/${SCL}__nom.tlef $SCL_REF/techlef/$SCL.tlef] {
    if {[file exists $cand]} { set TECH_LEF $cand; break }
}
# open_pdks 版本不同，合并 lef 文件名可能是 .lef 或 _merged.lef，自动挑
foreach cand [list $SCL_REF/lef/$SCL.lef $SCL_REF/lef/${SCL}_merged.lef] {
    if {[file exists $cand]} { set CELL_LEF $cand; break }
}
set LIB_FILE    $SCL_REF/lib/$LIB_VIEW.lib
set GDS_CELL    $SCL_REF/gds/$SCL.gds
# OpenRCX 规则三种可能布局：新 volare(openlane/rules.openrcx.*.spef_extractor)、
# 经典 open_pdks(openroad/<scl>/rcx_patterns.rules)、仓库自带 ORFS 参考副本
set RCX_RULES ""
foreach cand [list \
    $SCL_TECH/openlane/rules.openrcx.${PDK}.nom.spef_extractor \
    $SCL_TECH/openroad/$SCL/rcx_patterns.rules \
    $::env(CONT_REPO)/reference/orfs/flow/platforms/sky130hd/rcx_patterns.rules] {
    if {[file exists $cand]} { set RCX_RULES $cand; break }
}
# magic/netgen 文件以 env.config 为准（run_all 的 bash 侧也要用），缺失再派生
if {[info exists ::env(MAGIC_RC)] && $::env(MAGIC_RC) ne ""} {
    set MAGIC_RC $::env(MAGIC_RC)
} else {
    set MAGIC_RC $PDK_ROOT/$PDK/libs.tech/magic/${PDK}.magicrc
}
if {[info exists ::env(NETGEN_SETUP)] && $::env(NETGEN_SETUP) ne ""} {
    set NETGEN_SETUP $::env(NETGEN_SETUP)
} else {
    set NETGEN_SETUP $PDK_ROOT/$PDK/libs.tech/netgen/${PDK}_setup.tcl
}

proc need_file {f} {
    if {$f eq "" || ![file exists $f]} {
        puts "ERROR: 找不到工艺文件: $f\n检查 env.config 的 PDK_ROOT 或容器内安装位置"
        exit 1
    }
}
need_file $TECH_LEF
need_file $CELL_LEF
need_file $LIB_FILE

# ---- 产物目录 ----
set O $::env(BASELINE_DIR)
set D_LOG   $O/logs
set D_RPT   $O/rpt
set D_NET   $O/netlist
set D_DEF   $O/def
set D_GUIDE $O/guide
set D_SPEF  $O/spef
set D_GDS   $O/gds
set D_MET   $O/metrics
set D_WORK  $::env(WORK_DIR)
foreach d [list $D_LOG $D_RPT $D_NET $D_DEF $D_GUIDE $D_SPEF $D_GDS $D_MET $D_WORK] {
    file mkdir $d
}

set NETLIST_V $D_NET/synth.v
set NETLIST_SP $D_NET/synth.spice

# ---- 冻结物理参数（数值对照 ORFS platforms/sky130hd/config.mk）----
set PLACE_SITE    $::env(PLACE_SITE)
set CORE_UTIL     $::env(CORE_UTIL)
set CORE_ASPECT   $::env(CORE_ASPECT)
set CORE_MARGIN   $::env(CORE_MARGIN)
set PLACE_DENSITY $::env(PLACE_DENSITY)
set ROUTE_ADJ     $::env(ROUTE_ADJ)

set TAP_CELL   ${SCL}__tapvpwrvgnd_1
set FILL_CELLS [list ${SCL}__fill_8 ${SCL}__fill_4 ${SCL}__fill_2 ${SCL}__fill_1]
set CTS_BUF_ROOT ${SCL}__clkbuf_4
set CTS_BUF_LIST [list ${SCL}__clkbuf_1 ${SCL}__clkbuf_2 ${SCL}__clkbuf_4 \
                       ${SCL}__clkbuf_8 ${SCL}__clkbuf_16]

set_thread_count $::env(FLOW_THREADS)

# ---- 公共过程 ----

# 02 阶段：读库 + 门级网表 + SDC，link 出设计
proc or_load_netlist {} {
    read_liberty $::LIB_FILE
    or_dont_use
    read_lef $::TECH_LEF
    read_lef $::CELL_LEF
    read_verilog $::NETLIST_V
    link_design $::TOP
    read_sdc $::env(FLOW_DIR)/constraints.sdc
}

# 03 起：odb 已含 LEF/网表，但 STA 的 liberty 关联在跨进程后不会自动恢复
# （否则 CTS 报 CTS-0112 Liberty cell could not be found）。
# 对齐 ORFS load.tcl：每个阶段先 read_liberty，再 read_db，再建时钟传播
proc or_load_db {odb} {
    read_liberty $::LIB_FILE
    or_dont_use
    read_db $odb
    read_sdc $::env(FLOW_DIR)/constraints.sdc
    catch {set_propagated_clock [all_clocks]}
}

# dont_use 清单（flow/dont_use.list，每行一个锚定正则）按 liberty 实际单元名
# 展开，逐个 set_dont_use——对齐 ORFS DONT_USE_CELLS，防止 resizer/CTS 选
# lpflow 多电源域单元和 probe 探针单元
proc or_dont_use {} {
    set fh [open $::env(FLOW_DIR)/dont_use.list r]
    set pats {}
    while {[gets $fh ln] >= 0} {
        set ln [string trim $ln]
        if {$ln eq "" || [string index "$ln" 0] eq "#"} continue
        lappend pats $ln
    }
    close $fh

    set cells {}
    set lh [open $::LIB_FILE r]
    while {[gets $lh line] >= 0} {
        if {[regexp {^\s*cell\s*\(\s*"?([A-Za-z0-9_]+)"?\s*\)} $line -> c]} {
            lappend cells $c
        }
    }
    close $lh

    set n 0
    foreach c $cells {
        foreach p $pats {
            if {[regexp "^($p)\$" $c]} { catch {set_dont_use $c}; incr n; break }
        }
    }
    puts "or_dont_use: $n liberty cells disabled"
}

# 布线轨道（逐字对照 ORFS make_tracks.tcl）
proc or_make_tracks {} {
    make_tracks li1  -x_offset 0.23 -x_pitch 0.46 -y_offset 0.17 -y_pitch 0.34
    make_tracks met1 -x_offset 0.17 -x_pitch 0.34 -y_offset 0.17 -y_pitch 0.34
    make_tracks met2 -x_offset 0.23 -x_pitch 0.46 -y_offset 0.23 -y_pitch 0.46
    make_tracks met3 -x_offset 0.34 -x_pitch 0.68 -y_offset 0.34 -y_pitch 0.68
    make_tracks met4 -x_offset 0.46 -x_pitch 0.92 -y_offset 0.46 -y_pitch 0.92
    make_tracks met5 -x_offset 1.70 -x_pitch 3.40 -y_offset 1.70 -y_pitch 3.40
}

# 布线层（对照 ORFS fastroute.tcl：信号 met1-met5，时钟 met3-met5，资源折减 0.2）
proc or_route_layers {} {
    set_global_routing_layer_adjustment met1-met5 $::ROUTE_ADJ
    set_routing_layers -clock met3-met5 -signal met1-met5
}

# 每层 R/C（数值逐字对照 ORFS platforms/sky130hd/setRC.tcl）
proc or_layer_rc {} {
    set_layer_rc -layer li1  -capacitance 1.499e-04  -resistance 7.176e-02
    set_layer_rc -layer met1 -capacitance 1.72375E-04 -resistance 1.20565E-03
    set_layer_rc -layer met2 -capacitance 1.36233E-04 -resistance 1.22132E-03
    set_layer_rc -layer met3 -capacitance 2.14962E-04 -resistance 1.66281E-04
    set_layer_rc -layer met4 -capacitance 1.48128E-04 -resistance 1.68093E-04
    set_layer_rc -layer met5 -capacitance 1.54087E-04 -resistance 1.83558E-05
    set_layer_rc -via mcon -resistance 9.249146E-3
    set_layer_rc -via via  -resistance 4.5E-3
    set_layer_rc -via via2 -resistance 3.368786E-3
    set_layer_rc -via via3 -resistance 0.376635E-3
    set_layer_rc -via via4 -resistance 0.00580E-3
    set_wire_rc -signal -layer met1
    set_wire_rc -clock  -layer met3
}

source $::env(FLOW_DIR)/lib/metrics.tcl
