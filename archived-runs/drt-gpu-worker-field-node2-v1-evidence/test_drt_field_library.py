"""Check the host/router ABI, including asymmetric edges and unreachable nodes."""
import ctypes as c
from array import array
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

U32 = c.c_uint32
U64 = c.c_uint64
ABSENT = (1 << 32) - 1
INF = (1 << 64) - 1


def check(field, forward, backward, goals, expected):
    n = len(expected)
    rows = []
    for i in range(n):
        rows.extend([int(i in goals), forward[i], backward[i], *([ABSENT] * 4)])
    edges = (U32 * (7*n))(*rows)
    destinations = (c.c_int * len(goals))(*goals)
    answer = (U64 * n)()
    status = field(n, 1, 1, edges, destinations, len(goals), answer)
    if status != 0 or list(answer) != expected:
        raise AssertionError((status, list(answer), expected))


def check_capture(field, graph, oracle):
    """Verify reachable distances and the entire unreachable-node mask."""
    data = bytearray(graph.read_bytes())
    magic, nx, ny, nz, seeds = struct.unpack_from('<5I', data)
    n = nx*ny*nz
    offset = 4*(6+seeds)
    if magic != 0x47525431 or len(data) != offset + 28*n:
        raise ValueError(f'Invalid graph capture {graph}')
    bits = memoryview(data)[offset:].cast('I')[::7]
    goals = [i for i, bit in enumerate(bits) if bit]
    goal_ids = (c.c_int * len(goals))(*goals)
    answer = array('Q', [0])*n
    result = (U64*n).from_buffer(answer)
    graph_start = c.byref(c.c_char.from_buffer(data, offset))
    if field(nx, ny, nz, graph_start, goal_ids, len(goals), result) != 0:
        raise RuntimeError('CUDA field failed')
    with tempfile.TemporaryDirectory() as tmp:
        distances = Path(tmp)/'distances.bin'
        with distances.open('wb') as f:
            answer.tofile(f)
        log = subprocess.check_output([oracle, graph, '--verify-bound', distances], text=True)
    row = next(line for line in log.splitlines() if line.startswith('checked_nodes='))
    values = dict(item.split('=') for item in row.split())
    reachable = int(values['reachable'])
    if (int(values['checked_nodes']) != n or int(values['exact_reachable']) != reachable
            or n-answer.count(INF) != reachable):
        raise AssertionError(f'Distance mismatch in {graph}: {row}')
    print(graph.name, row, 'unreachable_exact=', n-reachable)


if __name__ == '__main__':
    field = c.CDLL(sys.argv[1]).hw2_drt_field_v1
    field.argtypes = [c.c_int, c.c_int, c.c_int, c.c_void_p,
                      c.POINTER(c.c_int), c.c_int, c.c_void_p]
    field.restype = c.c_int
    check(field, [4, 7, ABSENT, ABSENT], [ABSENT, 30, 90, ABSENT],
          [2], [11, 7, 0, INF])
    check(field, [4, 7, ABSENT, ABSENT], [ABSENT, 30, 90, ABSENT],
          [0, 3], [0, 30, 120, 0])
    check(field, [ABSENT], [ABSENT], [0], [0])
    print('passed host ABI checks for exact directed distances, multiple goals and isolated nodes')
    if len(sys.argv)>2:
        for path in sys.argv[3:]:
            check_capture(field, Path(path), sys.argv[2])
