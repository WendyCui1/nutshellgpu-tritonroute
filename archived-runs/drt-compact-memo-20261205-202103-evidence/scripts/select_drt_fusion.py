#!/usr/bin/env python3
"""Select an exact, faster variant from matched worker replay timings."""
import argparse
import json
import math
import statistics
from pathlib import Path

from summarize_drt_worker import summarize


def validated_ratios(folder):
    if (folder / 'run.exit').read_text().strip() != '0':
        raise ValueError(f'failed worker replay {folder}')
    result = summarize(folder)
    flags = {}
    for line in (folder / 'variant_config.tsv').read_text().splitlines():
        name, *settings = line.split('\t')
        flags[name] = [argument for argument in settings if not argument.endswith('=0')]
    primary_scope = 'route_queue_s'
    baseline = statistics.mean(run[primary_scope] for run in result['baseline'])
    if baseline <= 0:
        raise ValueError(f'invalid reference timing in {folder}')
    choices = {}
    for name, candidate in result['trials'].items():
        if candidate['same_paths'] and candidate['same_markers']:
            timing = statistics.mean(run[primary_scope] for run in candidate['runs'])
            if timing <= 0 or not flags[name]:
                raise ValueError(f'invalid candidate {name} in {folder}')
            choices[name] = {'flags': flags[name], 'ratio': baseline / timing}
    return choices


def select(folders):
    results = [validated_ratios(folder) for folder in folders]
    common = set.intersection(*(set(data) for data in results))
    candidates = {}
    for name in sorted(common):
        variant = results[0][name]
        if any(data[name]['flags'] != variant['flags'] for data in results[1:]):
            raise ValueError(f'inconsistent flags for {name}')
        ratios = [data[name]['ratio'] for data in results]
        candidates[name] = {'flags': variant['flags'], 'worker_ratios': ratios,
                            'mean_ratio': math.exp(statistics.mean(map(math.log, ratios)))}
    if not candidates:
        raise ValueError('no common validated variants in the worker evidence')
    selected = max(candidates, key=lambda name: candidates[name]['mean_ratio'])
    return {'selected': selected, 'flags': candidates[selected]['flags'],
            'selection_scope': 'geometric mean of matched worker routing-loop speed ratios',
            'workers': [folder.name for folder in folders], 'comparisons': candidates}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folders', type=Path, nargs='+')
    args = parser.parse_args()
    print(json.dumps(select(args.folders), indent=2, allow_nan=False))
