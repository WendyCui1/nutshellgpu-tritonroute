#!/usr/bin/env python3
"""Check that a point-set A* potential tightens the bounding-box lower bound."""
from heapq import heappop, heappush
from itertools import product


DIRS = ((1, 0, 0), (-1, 0, 0), (0, 1, 0), (0, -1, 0), (0, 0, 1), (0, 0, -1))


def heuristic(point, goals, previous_dir):
    best = None
    for goal in goals:
        gaps = tuple(abs(a - b) for a, b in zip(point, goal))
        active_axes = sum(gap != 0 for gap in gaps)
        if previous_dir is None:
            bends = 0  # Match FlexGridGraph's UNKNOWN-direction estimate.
        else:
            bends = active_axes - int(gaps[previous_dir // 2] != 0)
        value = sum(gaps) + bends
        best = value if best is None else min(best, value)
    return best


def bbox_heuristic(point, goals, previous_dir):
    lower = tuple(min(goal[i] for goal in goals) for i in range(3))
    upper = tuple(max(goal[i] for goal in goals) for i in range(3))
    gaps = tuple(max(lower[i] - point[i], point[i] - upper[i], 0) for i in range(3))
    active_axes = sum(gap != 0 for gap in gaps)
    if previous_dir is None:
        bends = 0
    else:
        bends = active_axes - int(gaps[previous_dir // 2] != 0)
    return sum(gaps) + bends


def shortest(point, goals, extent, previous_dir):
    start = (*point, 6 if previous_dir is None else previous_dir)
    queue = [(0, start)]
    distance = {start: 0}
    while queue:
        cost, state = heappop(queue)
        x, y, z, previous = state
        if cost != distance[state]:
            continue
        if (x, y, z) in goals:
            return cost
        for direction, (dx, dy, dz) in enumerate(DIRS):
            node = (x + dx, y + dy, z + dz)
            if any(coord < 0 or coord >= extent for coord in node):
                continue
            next_state = (*node, direction)
            candidate = cost + 1 + (previous != 6 and previous // 2 != direction // 2)
            if candidate < distance.get(next_state, 1 << 60):
                distance[next_state] = candidate
                heappush(queue, (candidate, next_state))


def main():
    extent = 4
    universe = list(product(range(extent), repeat=3))
    goal_sets = [
        [(3, 0, 0), (0, 3, 0)],
        [(3, 3, 0), (3, 3, 3), (0, 0, 3)],
        [(1, 3, 2), (3, 1, 0), (0, 0, 3)],
    ]
    checked = 0
    for goals in goal_sets:
        for point in universe:
            for previous in (None, 0, 2, 4):
                optimum = shortest(point, goals, extent, previous)
                h = heuristic(point, goals, previous)
                bbox_h = bbox_heuristic(point, goals, previous)
                assert h >= bbox_h, (point, goals, previous, h, bbox_h)
                assert h <= optimum, (point, goals, previous, h, optimum)
                checked += 1
    print(f"PASS admissibility and tightening checks={checked}")


if __name__ == "__main__":
    main()
