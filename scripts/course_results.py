#!/usr/bin/env python3
"""Read completed course flows without converting failed checks into passes."""
import argparse
import csv
import importlib.util
import json
from pathlib import Path

_spec = importlib.util.spec_from_file_location(
    'hw2_comparison', Path(__file__).with_name('compare_results.py'))
_comparison = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_comparison)


def read_result(case_dir, timing_file):
    with (Path(case_dir) / 'baseline_result.csv').open(newline='') as source:
        rows = list(csv.DictReader(source))
    if len(rows) != 1:
        raise ValueError('expected exactly one course result row')
    timing = {}
    for line in Path(timing_file).read_text().splitlines():
        key, sep, value = line.partition('=')
        if not sep or key in timing:
            raise ValueError('invalid or duplicate timing entry')
        timing[key] = value
    if timing.get('exit_code') != '0':
        raise ValueError('full flow did not exit successfully')
    record = dict(rows[0])
    record['elapsed_s'] = timing.get('elapsed_s', '')
    for key in _comparison.NUMERIC:
        try:
            record[key] = float(record[key])
        except (KeyError, TypeError, ValueError) as error:
            raise ValueError(f'invalid metric: {key}') from error
    record['timing_scope'] = 'cold_full_flow'
    _comparison.validate(record)
    return record


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('cpu_case', type=Path)
    parser.add_argument('cpu_timing', type=Path)
    parser.add_argument('gpu_case', type=Path)
    parser.add_argument('gpu_timing', type=Path)
    args = parser.parse_args()
    cpu = read_result(args.cpu_case, args.cpu_timing)
    gpu = read_result(args.gpu_case, args.gpu_timing)
    comparison = _comparison.compare(cpu, gpu)
    print(json.dumps(dict(cpu=cpu, gpu=gpu, comparison=comparison), indent=2,
                     allow_nan=False))
    raise SystemExit(0 if comparison['quality_pass'] else 1)


if __name__ == '__main__':
    main()
