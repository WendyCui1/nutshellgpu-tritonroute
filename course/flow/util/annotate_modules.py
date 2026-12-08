# -*- coding: utf-8 -*-
# =============================================================================
# NutShellGPUbackend
# Version：1.0
# Authors：Di Zhao  (zhaodi@ucas.ac.cn), Trae CN
# annotate_modules.py —— KLayout 批处理：把 dump_module_bbox.tcl 聚合出的模块 bbox
# 以彩色分区框 + 名字文本叠加到最终 GDS（层 999/<i> 每模块一层，名字在 998/0）
# 前提：01_synth.tcl 以 KEEP_HIER=1 综合（网表保留 dbModule 层次）
# 用法（run_all.sh s09 调用）：
#   klayout -b -rd in_gds=final.gds -rd mmod=module_bbox.mmod \
#           -rd top=<TOP> -rd out_gds=<TOP>_annotated.gds -r annotate_modules.py
# 产出：<out_gds> 与同目录 <top>_modules.txt
# =============================================================================
import os
import pya

in_gds  = globals().get("in_gds", "")
mmod    = globals().get("mmod", "")
top     = globals().get("top", "")
out_gds = globals().get("out_gds", "")
assert in_gds and mmod and out_gds and top, "缺 -rd 参数"

# ---- 1) 聚合：dbModule 直接实例 bbox（M 行）按层次前缀归组 ----
# 路径 "u_nsm/u_simt_stack/" -> 组 u_nsm/simt_stack（更深层级并入第 2 级）
groups = {}  # key -> [n, xmin, ymin, xmax, ymax]
with open(mmod, "r") as fh:
    for line in fh:
        if not line.startswith("M\t"):
            continue
        _, path, n, x1, y1, x2, y2 = line.rstrip("\n").split("\t")
        segs = [s for s in path.split("/") if s]
        if len(segs) == 0:
            key = "top_glue"
        elif len(segs) == 1:
            key = segs[0].replace("u_", "", 1) + " (core)"
        else:
            key = segs[0].replace("u_", "", 1) + "/" + segs[1].replace("u_", "", 1)
        n = int(n)
        x1, y1, x2, y2 = (float(v) for v in (x1, y1, x2, y2))
        if key not in groups:
            groups[key] = [n, x1, y1, x2, y2]
        else:
            g = groups[key]
            g[0] += n
            g[1], g[2] = min(g[1], x1), min(g[2], y1)
            g[3], g[4] = max(g[3], x2), max(g[4], y2)

if not groups:
    raise RuntimeError("mmod 里没有可用的模块 bbox: " + mmod)

# ---- 2) 读 GDS，叠加标注 ----
ly = pya.Layout()
ly.read(in_gds)
tcell = ly.cell(top)
if tcell is None:
    raise RuntimeError("GDS 里找不到顶层 cell: " + top)
kdbu = ly.dbu
lbox = ly.layer(pya.LayerInfo(999, 0))
ltxt = ly.layer(pya.LayerInfo(998, 0))

summary = []
for i, key in enumerate(sorted(groups)):
    n, x1, y1, x2, y2 = groups[key]
    x1 -= 1.0; y1 -= 1.0; x2 += 1.0; y2 += 1.0  # 留 1um 边距
    b = pya.DBox(x1, y1, x2, y2)
    tcell.shapes(ly.layer(pya.LayerInfo(999, i + 1))).insert(b)  # 每模块独立层，KLayout 自动异色
    tcell.shapes(lbox).insert(b)
    tcell.shapes(ltxt).insert(pya.DText("%s (%d)" % (key, n), x1, y2))
    summary.append((key, n, x1, y1, x2 - x1, y2 - y1))

ly.write(out_gds)

# ---- 3) 人读汇总 ----
txt = os.path.join(os.path.dirname(os.path.abspath(out_gds)), top + "_modules.txt")
with open(txt, "w") as fh:
    fh.write("# module, instances, x_um, y_um, w_um, h_um\n")
    for row in sorted(summary, key=lambda r: -r[1]):
        fh.write("%s, %d, %.2f, %.2f, %.2f, %.2f\n" % row)

print("==== annotate done: %s ====" % out_gds)
for row in sorted(summary, key=lambda r: -r[1]):
    print("%-24s n=%-6d bbox=(%.1f, %.1f) %.1fx%.1f um" % row)
