#!/usr/bin/env python3
"""Summarize paired worker replay timings and bounded-search retries."""
import argparse
import json
import math
import re
from pathlib import Path


FRONTIER = re.compile(r'^HW2_DRT_FRONTIER_BOUNDED found=([01]) expanded=(\d+)$', re.M)
MEMO = re.compile(r'^HW2_DRT_WAVEFRONT_MEMO hits=(\d+)$', re.M)
BUCKETS = re.compile(r'^HW2_DRT_BUCKET_QUEUE buffered=(\d+) batches=(\d+)$', re.M)
EDGE_MEMO = re.compile(r'^HW2_DRT_EDGE_MEMO requests=(\d+) hits=(\d+)$', re.M)
STALE = re.compile(r'^HW2_DRT_BUCKET_STALE removed=(\d+)$', re.M)
DOMINANCE = re.compile(r'^HW2_DRT_DOMINANCE pruned=(\d+) strict=(\d+) abandoned=([01])$', re.M)
DIRECT = re.compile(r'^HW2_DRT_DIRECT_FRONTIER popped=(\d+)$', re.M)
COMPACT = re.compile(r'^HW2_DRT_COMPACT_WAVEFRONT entry_bytes=(\d+)$', re.M)
COMPACT_MEMO = re.compile(r'^HW2_DRT_COMPACT_MEMO entry_bytes=(\d+)$', re.M)
EXPANSIONS = re.compile(rb' expanded=(\d+)')


def metrics(path):
    return dict(pair.split('=', 1) for pair in path.read_text().splitlines() if pair)


def read_case(folder, case):
    data = metrics(folder / f'{case}.kv')
    elapsed = float(data['elapsed_s'])
    if data['exit_code'] != '0' or not math.isfinite(elapsed) or elapsed <= 0:
        raise ValueError(f'invalid measurement in {case}')
    profile = folder / f'{case}.profile'
    rows = [dict(field.split('=', 1) for field in line.split()[1:])
            for line in profile.read_text().splitlines()] if profile.exists() else []
    return {
        'process_s': elapsed,
        'rss_kb': int(data['rss_kb']),
        'marker_status': (folder / f'{case}.markers').read_text().strip(),
        'route_queue_s': sum(int(row['total_ns']) for row in rows) / 1e9 if rows else None,
        'astar_s': sum(int(row['maze_ns']) for row in rows) / 1e9 if rows else None,
        'gc_main_s': sum(int(row['gc_ns']) for row in rows) / 1e9 if rows else None,
    }


def summarize(folder):
    baseline = [read_case(folder, 'reference_a'), read_case(folder, 'reference_b')]
    report = {'scope': 'one saved TritonRoute worker', 'baseline': baseline, 'trials': {}}
    reference_trace = (folder / 'reference_trace.paths').read_bytes()
    for record in sorted(folder.glob('*.kv')):
        case = record.stem
        if not case.endswith('_a') or case == 'reference_a':
            continue
        variant = case[:-2]
        records = [read_case(folder, case), read_case(folder, f'{variant}_b')]
        trace = (folder / f'{variant}_trace.paths').read_bytes()
        status_equal = all(old['marker_status'] == new['marker_status']
                           for old, new in zip(baseline, records))
        pairs = {key: [old[key] / new[key] if old[key] is not None and new[key] else None
                       for old, new in zip(baseline, records)]
                 for key in ('process_s', 'route_queue_s', 'astar_s', 'gc_main_s')}
        trace_log = (folder / f'{variant}_trace.log').read_text()
        bounded = [(int(ok), int(count)) for ok, count in FRONTIER.findall(trace_log)]
        report['trials'][variant] = {'runs': records, 'speedup_pairs': pairs,
                                      'same_paths': EXPANSIONS.sub(b'', trace)
                                      == EXPANSIONS.sub(b'', reference_trace),
                                      'same_path_trace': trace == reference_trace,
                                      'expanded_states': sum(int(count) for count in EXPANSIONS.findall(trace)),
                                      'same_markers': status_equal}
        if bounded:
            report['trials'][variant]['bounded_search'] = {
                'attempts': len(bounded),
                'successes': sum(ok for ok, _ in bounded),
                'retry_expansions_in_bounded_attempts': sum(count for ok, count in bounded if not ok),
            }
        memo_hits = MEMO.findall(trace_log)
        if memo_hits:
            report['trials'][variant]['memo_hits'] = sum(map(int, memo_hits))
        buffered = [(int(count), int(batches)) for count, batches in BUCKETS.findall(trace_log)]
        if buffered:
            report['trials'][variant]['bucket_queue'] = {
                'buffered_states': sum(count for count, _ in buffered),
                'batches': sum(batches for _, batches in buffered),
                'stale_before_heapify': sum(map(int, STALE.findall(trace_log))),
            }
        edge_memo = [(int(requests), int(hits)) for requests, hits in EDGE_MEMO.findall(trace_log)]
        if edge_memo:
            report['trials'][variant]['edge_memo'] = {
                'requests': sum(requests for requests, _ in edge_memo),
                'hits': sum(hits for _, hits in edge_memo),
            }
        dominated = DOMINANCE.findall(trace_log)
        if dominated:
            pruned, strict, abandoned = (sum(map(int, counts)) for counts in zip(*dominated))
            report['trials'][variant]['dominance'] = {
                'pruned_states': pruned,
                'strictly_worse_states': strict,
                'restarted_searches': abandoned,
            }
        direct = DIRECT.findall(trace_log)
        if direct:
            report['trials'][variant]['direct_pops'] = sum(map(int, direct))
        packed = COMPACT.findall(trace_log)
        if packed:
            report['trials'][variant]['compact_queue_searches'] = len(packed)
        packed_memo = COMPACT_MEMO.findall(trace_log)
        if packed_memo:
            report['trials'][variant]['compact_memo_searches'] = len(packed_memo)
    weighted = sorted(folder.glob('weighted_*.kv'))
    if weighted:
        report['weighted_trials'] = {path.stem: read_case(folder, path.stem) for path in weighted}
    return report


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path, help='completed ablation result folder')
    args = parser.parse_args()
    print(json.dumps(summarize(args.folder), indent=2, allow_nan=False))
