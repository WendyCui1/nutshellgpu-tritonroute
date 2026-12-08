#!/usr/bin/env python3
"""Compare matching CPU/GPU flow measurements; missing validation fails closed."""
import argparse
import json
import math
from pathlib import Path

NUMERIC = ('total_cells', 'chip_area_um2', 'WNS', 'TNS', 'DRV_count', 'elapsed_s')
REQUIRED = NUMERIC + ('DRC_result', 'LVS_result', 'timing_scope')


def validate(record):
    for key in REQUIRED:
        if key not in record or record[key] in ('', None):
            raise ValueError(f'missing metric: {key}')
    for key in NUMERIC:
        value = record[key]
        if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
            raise ValueError(f'non-finite or non-numeric metric: {key}')
    for key in ('elapsed_s', 'total_cells', 'chip_area_um2'):
        if record[key] <= 0:
            raise ValueError(f'non-positive metric: {key}')
    for key in ('total_cells', 'DRV_count'):
        if record[key] < 0 or int(record[key]) != record[key]:
            raise ValueError(f'invalid integer metric: {key}')
    if record['timing_scope'] not in ('cold_full_flow', 'cold_module', 'steady_module'):
        raise ValueError('unknown timing_scope')
    for key in ('DRC_result', 'LVS_result'):
        if record[key] not in ('Pass', 'Fail', 'NA'):
            raise ValueError(f'unknown validation status: {key}')


def compare(cpu, gpu):
    validate(cpu)
    validate(gpu)
    if cpu['timing_scope'] != gpu['timing_scope']:
        raise ValueError('timing scopes must match')
    failures = []
    if cpu['total_cells'] != gpu['total_cells']:
        failures.append('cell count changed')
    if abs(cpu['chip_area_um2'] - gpu['chip_area_um2']) > 0.01:
        failures.append('chip area changed')
    for key in ('WNS', 'TNS'):
        if gpu[key] < cpu[key]:
            failures.append(f'{key} worsened')
    if gpu['DRV_count'] > cpu['DRV_count']:
        failures.append('DRV_count increased')
    for label, record in (('cpu', cpu), ('gpu', gpu)):
        for key in ('DRC_result', 'LVS_result'):
            if record[key] != 'Pass':
                failures.append(f'{label} {key} is {record[key]}')
    return dict(quality_pass=not failures, failures=failures,
                timing_scope=cpu['timing_scope'], cpu_elapsed_s=cpu['elapsed_s'],
                gpu_elapsed_s=gpu['elapsed_s'],
                measured_time_ratio=cpu['elapsed_s'] / gpu['elapsed_s'],
                speedup=None if failures else cpu['elapsed_s'] / gpu['elapsed_s'])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('cpu_json', type=Path)
    parser.add_argument('gpu_json', type=Path)
    args = parser.parse_args()
    result = compare(json.loads(args.cpu_json.read_text()),
                     json.loads(args.gpu_json.read_text()))
    print(json.dumps(result, indent=2, allow_nan=False))
    raise SystemExit(0 if result['quality_pass'] else 1)


if __name__ == '__main__':
    main()
