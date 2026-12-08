// SPDX-License-Identifier: BSD-3-Clause
#pragma once

// All arrays except host_total are on the device. Offsets and pin_ids describe
// the same validated CSR topology used by OpenROAD DeviceState. The caller owns
// memory and supplies the stream used to update coordinates. Bboxes remain on
// device; only the total returns to the host. This call synchronizes that
// stream. pin_ids/x/y may be null for validated CSR with no pins; in that case
// every net still receives sentinel bounds and contributes zero HPWL.
extern "C" int hw2_hpwl_device(int nets,
                               const int* offsets,
                               const int* pin_ids,
                               const int* x,
                               const int* y,
                               int* lx,
                               int* ly,
                               int* ux,
                               int* uy,
                               unsigned long long* device_total,
                               long long* host_total,
                               int subgroup_width,
                               void* stream);

// Benchmark baseline with the same interface and subgroup bbox computation.
// A second kernel reads the resident bboxes and computes the scalar total.
int hw2_hpwl_device_split(int nets,
                          const int* offsets,
                          const int* pin_ids,
                          const int* x,
                          const int* y,
                          int* lx,
                          int* ly,
                          int* ux,
                          int* uy,
                          unsigned long long* device_total,
                          long long* host_total,
                          int subgroup_width,
                          void* stream);
