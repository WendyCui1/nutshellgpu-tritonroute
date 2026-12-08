"""Measure a layer-preserving additive lower bound on a captured routing graph."""
import argparse
import heapq
from pathlib import Path
import struct
import time

import numpy as np


ABSENT = 2**32 - 1
INF = 2**64 - 1
# Coordinates are (layer, plane-axis coordinate) in each projection.
STEPS = ((0, 1), (0, -1), (1, 0), (-1, 0))


def read_capture(path):
    with path.open('rb') as f:
        magic, x, y, z, count = struct.unpack('<5I', f.read(20))
        size = x * y * z
        if magic != 0x47525431 or not 1 <= count <= size <= 20_000_000:
            raise ValueError('invalid capture header')
        seeds = np.frombuffer(f.read(4 * count), dtype='<u4')
        if seeds.size != count or np.any(seeds >= size):
            raise ValueError('invalid seeds')
        route_cost, = struct.unpack('<I', f.read(4))
        offset = f.tell()
    if path.stat().st_size != offset + size * 28:
        raise ValueError('unexpected capture length')
    records = np.memmap(path, mode='r', offset=offset, dtype='<u4', shape=(z, y, x, 7))
    goals = records[..., 0]
    if goals.max() != 1:
        raise ValueError('invalid goal bits')
    return goals, records[..., 1:], seeds, route_cost


def topology(edges, collapse, directions):
    # The least cost among all fine edges joining these projected vertices.
    return np.stack([edges[..., d].min(axis=collapse) for d in directions], axis=-1)


def distances(edges, goals, half_share, complement):
    depth, span = goals.shape
    queue = [(0, int(z), int(i)) for z, i in np.argwhere(goals)]
    heapq.heapify(queue)
    dist = [[INF] * span for _ in range(depth)]
    for _, z, i in queue:
        dist[z][i] = 0
    while queue:
        g, z, i = heapq.heappop(queue)
        if g != dist[z][i]:
            continue
        for direction, (dz, di) in enumerate(STEPS):
            nz, ni = z + dz, i + di
            if not (0 <= nz < depth and 0 <= ni < span):
                continue
            cost = int(edges[nz, ni, direction ^ 1])
            if cost == ABSENT:
                continue
            if dz:
                share = (cost * half_share) // 2
                cost = cost - share if complement else share
            cand = g + cost
            if cand < dist[nz][ni]:
                dist[nz][ni] = cand
                heapq.heappush(queue, (cand, nz, ni))
    return np.array(dist, dtype='<u8')


def projected(goals, edges):
    start = time.perf_counter()
    x_edges = topology(edges, 1, (0, 1, 4, 5))
    y_edges = topology(edges, 2, (2, 3, 4, 5))
    x_goals, y_goals = goals.any(axis=1), goals.any(axis=2)
    built = time.perf_counter()
    # All X travel belongs to XZ and all Y travel to YZ. Vertical cost is
    # partitioned between the planes. Each sum is a lower bound, as is the max.
    fields = [(distances(x_edges, x_goals, share, False),
               distances(y_edges, y_goals, share, True)) for share in (0, 1, 2)]
    solved = time.perf_counter()
    return fields, (built - start) * 1000, (solved - built) * 1000


def layer_bound(fields, z):
    result = None
    for x_dist, y_dist in fields:
        x, y = x_dist[z][None, :], y_dist[z][:, None]
        # Both reachable finite distances are far below 2^63 for captures.
        bound = np.where((x == INF) | (y == INF), np.uint64(INF), x + y)
        result = bound if result is None else np.maximum(result, bound)
    return result


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('capture', type=Path)
    cli.add_argument('output', type=Path, help='uint64 bound per fine vertex for independent checking')
    args = cli.parse_args()
    goals, edges, seeds, route_cost = read_capture(args.capture)
    fields, build_ms, solve_ms = projected(goals, edges)
    best = INF
    stride = goals.shape[1] * goals.shape[2]
    with args.output.open('xb') as f:
        for z in range(goals.shape[0]):
            layer = layer_bound(fields, z)
            layer.astype('<u8', copy=False).tofile(f)
            local = seeds[seeds // stride == z] % stride
            if local.size:
                best = min(best, int(layer.ravel()[local].min()))
    print(f'nodes={goals.size} projected_vertices={sum(fields[0][k].size for k in (0,1))} '
          f'contraction_ms={build_ms:.3f} projected_solves_ms={solve_ms:.3f} '
          f'min_bound={best} reference_route_cost={route_cost}')


if __name__ == '__main__':
    main()
