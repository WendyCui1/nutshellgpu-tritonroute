"""H20-only exact integer HPWL checks, using the same bbox contract as GNet."""
import ctypes as C
import os
from pathlib import Path
import random
import unittest

MAX = 2**31 - 1
MIN = -2**31


@unittest.skipUnless(os.environ.get('HW2_TEST_CUDA'), 'requires H20 CUDA build')
class HpwlCudaTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        p = Path(__file__).resolve().parents[1] / 'build/libhw2_hpwl.so'
        if not p.exists():
            raise AssertionError('CUDA HPWL library has not been implemented/built')
        cls.lib = C.CDLL(str(p))
        cls.lib.hw2_hpwl_create.argtypes = [C.c_int, C.c_int, C.POINTER(C.c_int)]
        cls.lib.hw2_hpwl_create.restype = C.c_void_p
        cls.lib.hw2_hpwl_run.argtypes = [C.c_void_p, C.POINTER(C.c_int),
                                       C.POINTER(C.c_int), C.POINTER(C.c_longlong), C.c_int]
        cls.lib.hw2_hpwl_run.restype = C.c_int
        cls.lib.hw2_hpwl_destroy.argtypes = [C.c_void_p]
        cls.lib.hw2_hpwl_error.restype = C.c_char_p

    def verify(self, nets):
        offsets = [0]
        points = []
        expected = []
        total = 0
        for net in nets:
            points.extend(v for xy in net for v in xy)
            offsets.append(offsets[-1] + len(net))
            if net:
                x, y = zip(*net)
                box = [min(x), min(y), max(x), max(y)]
                total += box[2] - box[0] + box[3] - box[1]
            else:
                box = [MAX, MAX, MIN, MIN]
            expected.extend(box)
        off = (C.c_int * len(offsets))(*offsets)
        xy = (C.c_int * len(points))(*points)
        boxes = (C.c_int * (4 * len(nets)))()
        ctx = self.lib.hw2_hpwl_create(len(nets), offsets[-1], off)
        self.assertTrue(ctx, self.lib.hw2_hpwl_error())
        try:
            for mode in range(6):
                for _ in range(2):
                    score = C.c_longlong(-1)
                    rc = self.lib.hw2_hpwl_run(ctx, xy, boxes, C.byref(score), mode)
                    self.assertEqual(rc, 0, self.lib.hw2_hpwl_error())
                    self.assertEqual(list(boxes), expected)
                    self.assertEqual(score.value, total)
        finally:
            self.lib.hw2_hpwl_destroy(ctx)

    def test_empty_and_degenerate(self):
        self.verify([])
        self.verify([[], [(7, -3)], [(5, 5), (5, 5)]])

    def test_extreme_coordinates_use_int64(self):
        self.verify([[(MIN, MIN), (MAX, MAX)]])

    def test_irregular_fanout_and_partial_blocks(self):
        rng = random.Random(42)
        self.verify([[(rng.randrange(-100000, 100000), rng.randrange(-100000, 100000))
                      for _ in range(n)] for n in [0, 1, 2, 31, 32, 33, 256, 257, 1025, 15000]])

    def test_invalid_csr_rejected(self):
        for offsets in [[1, 2], [0, 3], [0, -1], [0, 2, 1]]:
            off = (C.c_int * len(offsets))(*offsets)
            ctx = self.lib.hw2_hpwl_create(len(offsets) - 1, 2, off)
            self.assertFalse(ctx)

    def test_coordinate_updates_and_invalid_mode(self):
        offsets = (C.c_int * 2)(0, 2)
        ctx = self.lib.hw2_hpwl_create(1, 2, offsets)
        self.assertTrue(ctx)
        boxes = (C.c_int * 4)()
        score = C.c_longlong()
        try:
            for mode in range(6):
                for x in [9, -100, 42]:
                    xy = (C.c_int * 4)(0, 0, x, 4)
                    self.assertEqual(self.lib.hw2_hpwl_run(ctx, xy, boxes, C.byref(score), mode), 0)
                    self.assertEqual(score.value, abs(x) + 4)
                    self.assertEqual(list(boxes), [min(0, x), 0, max(0, x), 4])
            self.assertEqual(self.lib.hw2_hpwl_run(ctx, xy, boxes, C.byref(score), 99), -1)
        finally:
            self.lib.hw2_hpwl_destroy(ctx)


if __name__ == '__main__':
    unittest.main()
