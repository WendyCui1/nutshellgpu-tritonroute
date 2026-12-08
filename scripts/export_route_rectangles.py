"""KLayout batch macro: export top-cell drawing rectangles on one metal layer."""
import os

import pya


layout = pya.Layout()
layout.read(os.environ["HW2_GDS"])
top = layout.top_cell()
if top is None:
    raise ValueError("expected one top cell")
layer_number = int(os.environ["HW2_METAL_LAYER"])
layer = layout.find_layer(layer_number, 20)
if layer is None or layer < 0:
    raise ValueError(f"missing GDS drawing layer {layer_number}/20")

rectangles = []
nonrectangles = 0
for shape in top.shapes(layer).each():
    if shape.is_box():
        box = shape.box
    else:
        polygon = shape.polygon
        if polygon is None or not polygon.is_box():
            nonrectangles += 1
            continue
        box = polygon.bbox()
    if box.width() > 0 and box.height() > 0:
        rectangles.append((box.left, box.bottom, box.right, box.top))
if not rectangles:
    raise ValueError("input contains no top-level rectangles")

with open(os.environ["HW2_RECTANGLES"], "w") as output:
    output.write(f"# layer={layer_number}/20 dbu_um={layout.dbu} "
                 f"top={top.name} rectangles={len(rectangles)} "
                 f"nonrectangle_shapes={nonrectangles}\n")
    for rect in rectangles:
        output.write(" ".join(map(str, rect)) + "\n")
print(f"Exported {len(rectangles)} top-level rectangles on {layer_number}/20; "
      f"left out {nonrectangles} nonrectangle shapes")
