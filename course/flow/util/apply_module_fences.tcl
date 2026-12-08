# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# apply_module_fences.tcl —— FENCE=1 时给三个架构模块加硬分区约束
# 由 02_floorplan.tcl 在 floorplan 初始化后 source（需要 core/site/行信息）。
# 原理：odb dbRegion+dbGroup，gpl/dpl 把组内实例压进各自矩形（Report261005 §12.2）
# 布局：竖切三条带 nsm 左 | scoreboard 中 | simt_stack 右，top_glue 不约束自由放置
# 区域密度取全设计实测利用率 rho=A_all/A_core：region 不超卖，glue 均摊也挤不爆
# =============================================================================
set blk [ord::get_db_block]
set dbu [$blk getDbUnitsPerMicron]
set core [$blk getCoreArea]
set cx0 [$core xMin]
set cy0 [$core yMin]
set cx1 [$core xMax]
set cy1 [$core yMax]
set W [expr {$cx1 - $cx0}]
set H [expr {$cy1 - $cy0}]
set site_w [[[lindex [$blk getRows] 0] getSite] getWidth]

# 沿用 dump_module_bbox.tcl 的遍历口径：直接实例归本模块，子模块不下钻不双算
proc find_child {mod name} {
    foreach ch [$mod getModInsts] {
        if {[$ch getName] eq $name} { return [$ch getMaster] }
    }
    return ""
}
proc mod_area {mod} {
    set a 0
    set mw 0
    foreach inst [$mod getInsts] {
        set m [$inst getMaster]
        set w [$m getWidth]
        set a [expr {$a + $w * [$m getHeight]}]
        if {$w > $mw} { set mw $w }
    }
    return [list $a $mw]
}

set top [$blk getTopModule]
set m_nsm [find_child $top u_nsm]
if {$m_nsm eq ""} {
    puts "ERROR: dbModule 树找不到 u_nsm（KEEP_HIER=1 才有层次）"
    exit 1
}
set m_simt [find_child $m_nsm u_simt_stack]
set m_sb [find_child $m_nsm u_scoreboard]
if {$m_simt eq "" || $m_sb eq ""} {
    puts "ERROR: u_nsm 下找不到 u_simt_stack/u_scoreboard"
    exit 1
}

lassign [mod_area $m_nsm] A_nsm mw_nsm
lassign [mod_area $m_simt] A_simt mw_simt
lassign [mod_area $m_sb] A_sb mw_sb
# A_all 用 block 扁平实例列表：tapcell/glue 不挂 dbModule，走模块树会漏算、rho 虚小
set A_all 0
foreach inst [$blk getInsts] {
    set m [$inst getMaster]
    set A_all [expr {$A_all + [$m getWidth] * [$m getHeight]}]
}
set rho [expr {double($A_all) / (double($W) * double($H))}]
puts [format "FENCE areas um2: nsm=%.1f simt=%.1f sb=%.1f all=%.1f rho=%.4f" \
    [expr {$A_nsm/$dbu/$dbu}] [expr {$A_simt/$dbu/$dbu}] \
    [expr {$A_sb/$dbu/$dbu}] [expr {$A_all/$dbu/$dbu}] $rho]

# 竖切条带宽（site 对齐）：面积/rho/H 换算宽；scoreboard 还要容下自身最宽单元
proc width_sites {a} {
    global rho H site_w
    return [expr {int(ceil($a / $rho / double($H) / double($site_w)))}]
}
set s_nsm [width_sites $A_nsm]
set s_simt [width_sites $A_simt]
set s_sb [width_sites $A_sb]
set s_sb_min [expr {int(ceil(double($mw_sb) / $site_w)) + 2}]
if {$s_sb < $s_sb_min} { set s_sb $s_sb_min }
set s_core [expr {int($W / $site_w)}]
set s_total [expr {$s_nsm + $s_sb + $s_simt}]
if {$s_total > $s_core} {
    puts "ERROR: fence 条带 $s_total site 超过 core $s_core site"
    exit 1
}
# 余量全部留在 core 右端作 glue 走廊，不给条带压密度：
# 2024.09 placerBase 的 initInstsForUnusableSites 会把 power domain region 在
# 主求解集 site 网格上标 Empty（当 dummy 面积从白空间扣除），条带一旦铺满 core，
# 主集白空间归零，fence_ph 挤不下就报 GPL-0302（suggested=-0.00）
set s_free [expr {$s_core - $s_total}]
if {$s_free < 40} {
    puts "ERROR: glue 走廊只剩 $s_free site（需≥40），条带按 rho 全额划走了"
    exit 1
}
puts [format "FENCE glue corridor: %.2f um (%d sites) 右端不约束" \
    [expr {double($s_free * $site_w)/$dbu}] $s_free]

# 建 region+group+power domain：nsm 左 | scoreboard 中 | simt_stack 右
# 2024.09 gpl 只为 power domain 的 group 建子求解器（replace.cpp 的 getPowerDomains
# 循环），裸 region group 的成员会被主求解集排除导致 GPL-0136，必须挂 dbPowerDomain
set x $cx0
foreach spec [list [list fence_nsm grp_nsm pd_nsm $m_nsm $s_nsm $A_nsm] \
                    [list fence_scoreboard grp_scoreboard pd_scoreboard $m_sb $s_sb $A_sb] \
                    [list fence_simt_stack grp_simt_stack pd_simt_stack $m_simt $s_simt $A_simt]] {
    lassign $spec rname gname pdname mod s a
    set x2 [expr {$x + $s * $site_w}]
    set region [odb::dbRegion_create $blk $rname]
    odb::dbBox_create $region $x $cy0 $x2 $cy1
    set grp [odb::dbGroup_create $region $gname]
    set pd [odb::dbPowerDomain_create $blk $pdname]
    $pd setGroup $grp
    # 组 type 设 POWER_DOMAIN：initialPlace 的 placeInstsCenter 只对
    # POWER_DOMAIN 组把实例初始化到 region 中心，默认 PHYSICAL_CLUSTER
    # 全体堆 core 中心起解（枚举字符串若不被 Tcl 接受就保持默认，不影响约束）
    if {[catch {$grp setType POWER_DOMAIN} emsg]} {
        puts "WARN: setType POWER_DOMAIN 失败（$emsg），保持默认 type"
    }
    set n 0
    foreach inst [$mod getInsts] {
        $grp addInst $inst
        incr n
    }
    puts [format "FENCE %s: %.2f..%.2f um  %d insts  density=%.3f  pd=$pdname" \
        $rname [expr {double($x)/$dbu}] [expr {double($x2)/$dbu}] $n \
        [expr {double($a) / (double($x2 - $x) * $H)}]]
    set x $x2
}

# 主求解集必须非空，否则 gpl BinGrid::initBins 段错误（CTS 前顶层无 glue 实例）。
# 占位实例必须是真实逻辑 master：tap/fill 类被 nesterov 当 spacer 算不进密度面积，
# 会触发 GPL-0302。取 nsm 组内第一个实例的 master，新实例不挂 dbModule，
# 不进 mmod 足迹统计，dpl 会合法化它
set ph_master ""
foreach inst [$m_nsm getInsts] {
    set ph_master [$inst getMaster]
    break
}
if {$ph_master eq ""} {
    puts "ERROR: u_nsm 无实例，取不到占位 master"
    exit 1
}
odb::dbInst_create $blk $ph_master fence_ph
puts "FENCE placeholder: fence_ph ([$ph_master getName]) 留在主求解集"
puts "==== apply_module_fences done ===="
