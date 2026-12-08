#!/usr/bin/env python3
"""Generate an opt-in patch; keep the teacher Kokkos path as the default."""
import argparse
import difflib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f'Expected exactly one upstream anchor: {old[:80]}')
    return text.replace(old, new, 1)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('source', type=Path)
    parser.add_argument('--build-file', type=Path)
    args = parser.parse_args()
    source = args.source
    changes = {}
    cpp = 'src/gpl/src/gpu/gpuHpwlBackend.cpp'
    s = (source / cpp).read_text()
    s = replace_once(s, '#include <cstdint>', '#include <cstdint>\n#include <cstdlib>\n#include <stdexcept>\n#include <string>')
    s = replace_once(s, '#include "nesterovBase.h"', '#include "nesterovBase.h"\n#ifdef KOKKOS_ENABLE_CUDA\n#include "hw2HpwlKernel.h"\n#endif')
    s = replace_once(s, 'namespace gpl {', '''namespace gpl {

namespace {
int hw2SubgroupWidth()
{
  static const int width = [] {
    const char* setting = std::getenv("HW2_HPWL_SUBGROUP");
    if (setting == nullptr || std::string(setting).empty()) return 0;
    const std::string value(setting);
    for (int candidate : {4, 8, 16, 32}) {
      if (value == std::to_string(candidate)) return candidate;
    }
    throw std::runtime_error("HW2_HPWL_SUBGROUP must be 4, 8, 16, or 32");
  }();
  return width;
}
}  // namespace

const char* GpuHpwlBackend::name() const
{
  return hw2SubgroupWidth() ? "GPU (HW2 fused CUDA HPWL)" : "GPU (Kokkos)";
}
''')
    s = replace_once(s, '  PinnedIntView h_uy;', '  PinnedIntView h_uy;\n  Kokkos::View<unsigned long long*> d_fused_total;')
    anchor = '  // Compute per-net bbox in parallel; serial inner over pins.'
    added = '''  // Opt-in course extension. Reuse upstream device coordinates and bbox
  // buffers; retain the original lazy host mirror. No per-call allocation or
  // pin upload. Use the same execution-space stream as upstream producers.
  if (const int width = hw2SubgroupWidth()) {
#ifdef KOKKOS_ENABLE_CUDA
    if (s.d_fused_total.extent(0) == 0) {
      s.d_fused_total = Kokkos::View<unsigned long long*>("hw2_hpwl_sum", 1);
    }
    long long total = 0;
    const int rc = hw2HpwlDevice(n_nets, d_net_pin_off.data(),
                                d_net_pin_idx.data(), d_pin_cx.data(),
                                d_pin_cy.data(), d_lx.data(), d_ly.data(),
                                d_ux.data(), d_uy.data(), s.d_fused_total.data(),
                                &total, width, ExecSpace().cuda_stream());
    if (rc != 0) {
      throw std::runtime_error(std::string("HW2 CUDA HPWL failed: ")
                               + cudaGetErrorString(static_cast<cudaError_t>(rc)));
    }
    return static_cast<int64_t>(total);
#else
    throw std::runtime_error("HW2 HPWL requires the CUDA Kokkos backend");
#endif
  }

'''
    s = replace_once(s, anchor, added + anchor)
    changes[cpp] = s
    header = 'src/gpl/src/gpu/gpuHpwlBackend.h'
    changes[header] = replace_once((source / header).read_text(),
                                  '  const char* name() const override { return "GPU (Kokkos)"; }',
                                  '  const char* name() const override;')
    kernel = (ROOT / 'src/hpwl_device.cu').read_text()
    kernel = kernel.replace('#include "hpwl_device.h"\n', '#pragma once\n')
    kernel = kernel.replace('extern "C" int hw2_hpwl_device(', 'static int hw2HpwlDevice(')
    changes['src/gpl/src/gpu/hw2HpwlKernel.h'] = kernel
    build = 'src/gpl/BUILD'
    build_source = args.build_file or source / build
    original_build = build_source.read_text()
    changes[build] = replace_once(original_build,
                                  '        "src/gpu/gpuHpwlBackend.cpp",',
                                  '        "src/gpu/gpuHpwlBackend.cpp",\n        "src/gpu/hw2HpwlKernel.h",')
    patches = []
    for name, text in changes.items():
        old = original_build if name == build else ((source / name).read_text() if (source / name).exists() else '')
        patches.extend(difflib.unified_diff(old.splitlines(keepends=True), text.splitlines(keepends=True),
                                          fromfile='a/' + name, tofile='b/' + name))
    out = ROOT / 'patches/custom-hpwl.patch'
    out.parent.mkdir(exist_ok=True)
    out.write_text(''.join(patches))
    print(out)


if __name__ == '__main__':
    main()
