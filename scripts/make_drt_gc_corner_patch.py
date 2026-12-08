#!/usr/bin/env python3
"""Generate an opt-in exact fixed-corner index for FlexGC geometry setup."""
import argparse
import difflib
from pathlib import Path

from make_drt_tail_patch import replace_once


COLLECT = '''
std::vector<odb::Point> collectFixedCorners(
    const gtl::polygon_90_set_data<frCoord>& poly_set)
{
  std::vector<gtl::polygon_90_with_holes_data<frCoord>> polygons;
  poly_set.get(polygons);
  std::vector<odb::Point> corners;
  for (const auto& polygon : polygons) {
    for (const auto& point : polygon) {
      corners.emplace_back(point.x(), point.y());
    }
    for (auto hole = polygon.begin_holes(); hole != polygon.end_holes(); ++hole) {
      for (const auto& point : *hole) {
        corners.emplace_back(point.x(), point.y());
      }
    }
  }
  std::sort(corners.begin(), corners.end());
  return corners;
}
'''


def diff(source, relative, transform):
    before = (source / relative).read_text()
    after = transform(before)
    return ''.join(difflib.unified_diff(before.splitlines(keepends=True),
                                        after.splitlines(keepends=True),
                                        f'a/{relative}', f'b/{relative}'))


def update_header(text):
    return replace_once(text, 'void initNet_pins_polygonCorners_helper(gcNet* net, gcPin* pin);',
                        '''void initNet_pins_polygonCorners_helper(
      gcNet* net, gcPin* pin, const std::vector<odb::Point>* fixed_corners);''')


def update_source(text):
    text = replace_once(text, '#include <cstdlib>\n', '#include <algorithm>\n#include <cstdlib>\n')
    helper = '''}  // namespace
void FlexGCWorker::Impl::initNet_pins_polygonCorners_helper(gcNet* net,
                                                            gcPin* pin)
'''
    text = replace_once(text, helper, COLLECT + '''}  // namespace
void FlexGCWorker::Impl::initNet_pins_polygonCorners_helper(
    gcNet* net, gcPin* pin, const std::vector<odb::Point>* fixed_corners)
''')
    text = replace_once(text, '''        currCorner->setFixed(isPolygonCorner(currCorner->x(),
                                             currCorner->y(),
                                             net->getPolygons(true)[layerNum]));''', '''        const bool fixed = fixed_corners
                               ? std::binary_search(fixed_corners->begin(),
                                                    fixed_corners->end(),
                                                    odb::Point(currCorner->x(), currCorner->y()))
                               : isPolygonCorner(currCorner->x(), currCorner->y(),
                                                 net->getPolygons(true)[layerNum]);
        currCorner->setFixed(fixed);''')
    return replace_once(text, '''  int numLayers = getTech()->getLayers().size();
  for (int i = 0; i < numLayers; i++) {
    for (auto& pin : net->getPins(i)) {
      initNet_pins_polygonCorners_helper(net, pin.get());
    }
  }''', '''  static const bool index_fixed_corners = [] {
    const char* value = std::getenv("HW2_DRT_FIXED_CORNER_INDEX");
    return value && value[0] == '1' && value[1] == '\\0';
  }();
  const int num_layers = getTech()->getLayers().size();
  for (int layer = 0; layer < num_layers; ++layer) {
    const auto& pins = net->getPins(layer);
    if (pins.empty()) {
      continue;
    }
    const bool use_index = index_fixed_corners
                           && getTech()->getLayer(layer)->getType() != odb::dbTechLayerType::CUT;
    const auto fixed_corners = use_index
                                   ? collectFixedCorners(net->getPolygons(true)[layer])
                                   : std::vector<odb::Point>{};
    for (const auto& pin : pins) {
      initNet_pins_polygonCorners_helper(net, pin.get(), use_index ? &fixed_corners : nullptr);
    }
  }''')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('patch', type=Path)
    args = parser.parse_args()
    args.patch.write_text(diff(args.source, 'src/drt/src/gc/FlexGC_init.cpp', update_source)
                          + diff(args.source, 'src/drt/src/gc/FlexGC_impl.h', update_header))
